# Execution and the store: the interface W5 proposes (draft)

Status: draft for the lead and W1 (disk3), 2026-11-26. Workstream W5 (execution, ENGINE.md section 3 item 4).

## What exec does today (every STATE_FILES mode)

- exec/state.tl keeps per-block tables (sx_*): a dense account index, an open-addressing slot table of 192-byte entries (account, key, current, original, warm flag, ...) and a journal. sx_reset empties them before every block.
- A first touch of a slot in a block misses: sx_sfind_s -> tempo.tl tp_miss_slot -> tp_if_sload -> state_sload -> the backend (store/state.tl st_sget / st_probe for full; disk2 v2_slot behind it). A slot touched in every block (the fee manager's balance, ring_ptr, a hot sender) is looked up twice per block, in two tables.
- Writes go to the sx entry (journaled per tx); at the batch's end (tp_bat_flush, once a block in build mode) every dirty entry is written again into store/state.tl (px_sstore -> bk_state_sstore -> st_smk: a second lookup, a new store entry for a new slot, keccak of the slot for its trie key), which the root then reads a third time.
- Measured on main (in-memory builder bench, txgen tip20 shape, Hand perf, ratios): the write-back flush is 14.6% of execution, the miss loads ~20% of the nonce and transfer lanes' lookups (st_probe, DRAM misses), page faults of new store entries 4% of all samples.

## What exec needs from the resident record table

One table, shared, not two copies:

1. rt_find(owner20, key32) -> record id (u32), or RT_ABSENT with the slot's home already reserved, no device read on the serial path (admission prefetched it; a miss there is the bug-level event ENGINE.md 3.2 counts). The record holds the committed value (the parent block's post-state: EIP-2200's original value) and a per-block current value.
2. Exec's sx entries keep the record id. sx_reset stays per block (warm marks, journal), but a miss becomes one probe of the record table instead of state.tl + backend, and the entry's original value comes from the record.
3. The trie key keccak(slot) and keccak(owner) are computed once per record (at load or admission) and kept in it, so neither exec's write-back nor the root hashes a key again.
4. At each transaction's end (or the block's), exec emits its write set as (record id, new value) pairs into the write-set ring (ENGINE.md section 3), not as state.tl writes: the root workers and the persister consume the ring; nothing re-looks-up a key.
5. Block N+1 executes on N's post-state while N roots: the record's current value is N's; N+1's writes go to its own block-level delta (by record id) until N seals.

Contract for W1, in calls exec makes per transaction (tip20 transfer, fee, expiring nonce: ~8 distinct records, ~6 written):

| call | when | cost target |
|---|---|---|
| rt_find(owner, key) | first touch in a block (sx miss) | one cache-resident probe, ~50 ns |
| rt_committed(id) -> word | with rt_find | in the record |
| rt_ws_put(id, word) | write set emission | append to a ring, ~10 ns |
| rt_prefetch(owner, key) | admission / one tx ahead | issues the probe's line loads |

## What W5 does on its side

- The fast lanes (node/handler_ft.tl) already resolve each slot once per transaction; with record ids they resolve once per block.
- tp_bat_flush's per-entry write-back becomes the write-set emission above, behind the backend seam (STATE_FILES=disk3 only); full and replay keep today's path byte-identical.


## Expiring nonce under disk3: the block's slots answered ahead (W5 r4, 2026-11-27)

Profile (Hand, bloat1gf, buildbench NONCE=expiring, wip/w5-r3 at f672a374; origin/main does not build STATE_FILES=disk3 at 3767d6c1: tl0c error 61 at mpt_block, since 37645e2e made v2f_init / v2f_merge_start reachable from a @run path):

- hd_ftn_mark is 54% of hd_aa (834 of 1,555 samples), ~11.1 us/tx on the Hand. Of it, 349 samples are kernel: page faults in v3t_sfind on the record table's index (shmem: a read fault allocates and clears the page, clear_page_erms); d3h_answer1 is 95 (v2q_get 36, st_keccak256 25, d3h_rslot/d3h_sslot 20); v3t_sfill 44; exec's own path (sx_slookup, tp_miss_slot, the iface) ~80.
- No store read (v2_slot) is on the nonce path; the v2_slot samples in the profile are the builder's selection (pr_try).

What W5 added (node/state_disk3_nx.tl, called from node/state_disk3_pftx.tl d3pf_block at bk_state_begin_block; the handler's hd_ftk_seen_k hands over the seen slots hd_ftk_block already hashed):

- At block begin, with the ring and seen set resident (d3h_st 1, the owner process), the block's expiring-nonce keys are filled into the record table in one pass: seen[new hash] for every expiring 0x76 transaction (the seen table's value, else zero), ring[ptr .. ptr + m) (the ring's values by index, no keccak compare), and seen[h] of every nonzero ring value it evicts. Keys hashed 256 at a time (keccak256_many), seen-table cells prefetched 8 ahead. A key the table holds is left alone. Every lookup the transactions then make is a resident hit: no d3h_answer on the serial path.
- TL_D3X=0 turns it off (same bundle A/B), 2 prints counts; TL_D3H_CHECK=1 compares each filled value with v2_slot (exit 75 on a difference: 22 full blocks, ~30k fills, no difference).
- Same bundle, TL_D3X=0 vs 1, 10 s perf windows (~37k transactions each): nonce mark plus batch 11.1 -> 7.8 us/tx (-30%); its non-fault part 6.5 -> 4.3 us/tx (-34%); hd_aa plus batch 20.8 -> 17.1 us/tx (-18%). The faults move into the batch (v3t_sfind probes of absent keys, 4.7 -> 3.5 us/tx) and stay until the index is populated.

For W1 (store side, not done here):

1. The faults are the record-table index's first touch, not the records: MAP_POPULATE / MADV_POPULATE_WRITE of v3_rt's index (and slab) at open removes ~45% of hd_aa under disk3 on the Hand. The batch then costs only its hashing and probes.
2. Take d3x_block as yours or fold it into d3pf_txs (which skips the nonce keys when v3k_nres): it uses d3h_q / d3h_svv / d3h_rv / v3t_sfill / d3pf_ring_ptr and nothing private to exec. A v3t_sfind_many-style batched probe of the record index (prefetching the home cells) would cut the remaining ~50 non-fault samples in d3x_fill.
3. The seen-table invariant the batch relies on for a new hash (seen[h] nonzero only while h is in the ring, and the table names every nonzero one) is d3h_answer's; a test that restarts with a ring that has come round (seen-table hits and evictions) through the handler path is still missing: the buildbench datadir starts each round with an empty ring.
4. In-memory (store/state.tl, not W1's but the same shape): the "new-record zero-fill faults" in st_snew are not the slab (st_pop_ahead covers it) but the slot hash table st_stab (256 MiB at the default 16M-slot config): a probe of an absent key read-faults the zero page and the insert write-faults a copy (ptep_clear_flush + clear_page_erms). Populating st_atab/st_stab once at 1/4 of the slot table's pages, plus exec's hd_mc and sx indexes at the first 1,024-transaction block, cut page faults 165k -> 84k and the mean exec-root of blocks 2.. by ~18% (7.7 -> 6.3 us/tx, TXG input), but the whole-run execution time was unchanged on the Hand (8.6 vs 8.8 us/tx over all blocks): the populate pays for pages a short bench never touches. Not landed; a node that loaded its state has touched them anyway.



## Receipts, bloom and roots on disk3's serial thread (W5 r4, for W3; 2026-11-27)

Hand, bloat1gf, buildbench NONCE=expiring, main 901b4b43 + d3x, perf on the validator process for 10 s (22,515 transactions with TL_PIPE off, 27,620 with PIPE_PROPOSE=1 / TL_PIPE=1); us/tx are Hand numbers (the box is ~3x faster), samples / 2000 Hz / transactions.

| Computation | Where | TL_PIPE off | TL_PIPE=1 |
|---|---|---|---|
| receipts root (trie_root over the receipts trie) | imp_execute1 / imp_rq_roots | 0.84 | 0.91 |
| transactions root (pr_root) | pr_build / pp_xbuild | 0.56 | 0.76 |
| receipt encode and trie put (imp_receipt_put, imp_receipt_tail) | imp_execute1 | 0.42 | 0.25 |
| logs and receipt bloom (hd_logs_build) | hd_aa | 0.78 | 1.01 |
| each pool transaction hashed (imp_seal in vt_decode) at preclassify | pr_preclassify (node_finalized, node_idle) | 2.5 | 2.2 |
| the same transactions hashed again at selection | pr_select -> pr_classify | 1.3 | 1.2 |
| the built block decoded again | pr_seal (+ vt_rewind_to); pp_seal and pr_build with TL_PIPE=1 | 1.24 | 2.2 (three decodes) |
| transactions hashed again at finalize to drop them from the pool (mp_txh) | vt_fin_ovl | 0.11 | 0.20 |
| block header hash | imp_header_alone | below 0.05 | below 0.05 |

What it says: receipts, bloom and both roots are ~2.6-2.9 us/tx on the Hand (~0.9 on the box, matching W2's 0.5 mpt + 0.4 bloom), so taking them off the thread is worth at most ~1 us/tx on the box. The repeated work is larger and is not in the receipt path: every transaction is decoded and hashed at preclassify and again at selection (W4), and the block the builder just encoded is decoded again in pr_seal (once without the pipeline, three times with it: pr_build, pp_seal, pr_seal; W3). On the Hand the finalize stage (vg_commit) is v2's merges (v2m_merge_g, v2_rewrite), not receipts.

The hook proposed for W3 (not implemented: the receipt path's share above is too small to pay for a forked helper before the decodes are gone):

- imp_rq_on already lets the executor queue receipts instead of putting them (imp_rq_put). A sealer that owns the roots calls imp_rq_roots(out_receipts_root, out_bloom) itself, after the executor hands it the queue (the kept tails, one cumulative gas word each), and the executor reads the roots back before the header is written. The serial thread then patches only cumulative gas per receipt.
- pr_root's transactions root is a function of the selected transactions' bytes alone: computed by the same helper from the selection (pr_sel) while the block executes, read at pr_block.
- pr_seal's vt_decode of its own block: the builder knows every field it encoded; a seal that keeps the selection's decoded pool slots (pr_sel) needs no decode of pr_buf. That change is W3's (propose.tl's sealing path).



## The pipelined disk3 build, by stage (W5, Nov 27)

Hand (5 vCPUs, bloat1gf), main 807dccb5, PIPE_PROPOSE=1 STATE_FILES=disk3, buildbench NONCE=expiring with TL_PIPE=1, perf cpu-clock 2 kHz with callchains on the validator's serial thread for 12 s (10,754 samples; the binary checked identical to the one profiled). Shares of the thread's samples:

| Stage | Share | Owner | What it is |
|---|---|---|---|
| Selection (pp_xbegin -> pr_begin) | 20.2% | W4 | keccak 15% of it, store reads (v2lu_slo, v3t_sfind, pf_page_ok, v2q_find) ~25%, hd_mc_get 5% |
| Execution (imp_execute1) | 29.3% | W5 + store | per-tx write-back 29% of it (d3s_sput: r3's stream 31% of that, the store's re-lookup d3_slot 18%, v3t_sput 11%), the expiring-nonce mark 27% (d3_slot misses), TIP-20 lane 14%, fee lanes 12% |
| Receipts and transactions roots in pp_xbuild (imp_rq_roots 2.1, pr_root 0.7) | 2.9% | W2 / W3 | wip/w5-rq cut imp_rq_roots' re-bloom: -1.7% build, not decisive (docs/PERF.md) |
| The built block decoded again (pr_build's vt_decode 0.8, pp_seal 1.2) | ~2.0% | W3 | |
| pp_attach -> d3p_take | 12.3% | W1 / W2 | staging the block's writes into v2 (v2l_scmp, v2_put_slot_h, v2_abort, v2_rsort, v3p_lw_max); kernel 30% |
| Finalize (sx_report -> node_finalized) | 15.7% | W3 / W1 / W2 | vg_commit 84% (v3t_sfind 16%, v2f_*), preclassification 16% |
| pp_post (pr_seal) | 1.5% | W3 | |

On the bench box the build's ~13 us/tx outside execution (b 24.71 - x 11.36, eng-w5-2fcc) is selection (s 11.42) plus ~1.9 us of roots and decode: every piece of it has an owner. Inside execution, W5's own code (lanes, handler, exec's cache and journal) is under a third of execution; the rest is the store (d3_slot misses, the write-back's d3s_sput and r3 stream). The one exec-side item left is the write-back's second store lookup: each written slot is found again by bk_state_sstore -> d3_slot (v3t_sfind) though the read that loaded it already had the entry. Passing that entry from bk_state_sload to the write-back (a hint the backend checks: still in use, same address and slot) saves ~1.5% of the thread, below what a box N=3 A/B resolves (+-1.3%).


## Selection's store reads after the noted seen keys (W5, Nov 27, main 3a7c318e)

The same Hand profile as above, repeated on main 3a7c318e (PIPE_PROPOSE=1 STATE_FILES=disk3, buildbench NONCE=expiring with TL_PIPE=1, bloat1gf, 12 s of the serial thread, 9,149 samples). Selection fell from 24.6 to 13.4 us/tx on the Hand (from 20.2% to 15.8% of the thread). Its store reads (bk_state_sload) fell from 69% of selection to 30.5%. Reads that reach the store itself (v2_slot) fell from 43% of selection to under 1.5%; the seen check (pr_seen) is now 42% of selection and the balance check (pr_covers) 0.8%; selection makes no ring reads.

What's left, as shares of pr_seen: the record table's probe for the new seen slot (v3t_sfind) 34%, the resident set's answer (d3h_answer1: the slot's hashed key, keccak, and the seen-table lookup v2q_get) 20%, the slot key itself (hd_seen_map, a keccak: W4's) 29%, the fill (v3t_sfill) 5%. That is ~4.1 us/tx on the Hand, ~1.9 on the box (selection runs ~0.46x of the Hand there). None of it is repeated: the fill is the entry execution's expiring-nonce mark then hits, which is why taking the read out of selection lost (W4's wip/selseen-filter, about 10% worse). The best case, prefetching the probe and passing the hashed key with the noted key, saves under 1 us/tx on the box, about 1% of the serial thread's 55.9 us/tx: below what a box N=3 A/B resolves. W5 leaves selection's store reads here.
