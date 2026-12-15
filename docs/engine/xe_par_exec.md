# Parallel execution of a block's transfers: exec workers by position and sender, the leader merges

Status: 2026-12-12, design; step 1 built behind TL_X3_KW=1 (section 5), on by default with 2 workers since 2026-12-15 (xe_x4.tl X4K_DEF; TL_X3_KW=0 turns it off). Companion to
docs/engine/xe_shard_exec.md (the stage pipeline, option A, the stage interface, who owns store/state.tl) and
docs/engine/xe_parallel.md (why the parallel segment equals sequential execution, xe_par_block). Every
number here is measured on the bench box below unless marked (est.).

Box: c7i.metal-48xl (Xeon 8488C, 2 x 48 cores), eu-central-1; scripts/bench/ab.sh's recipe (520k offered,
TXGEN_PIPES=12, BENCH_RPC_BATCH=16, TL_XE=4 TL_XE_SRC=1 TL_FULL_R3=1, the node on CPUs 0-23); main 440e7537.
Landed 448-456k tx/s (71-72 ms a full block of 32,260 transfers). L's profile: perf record -F 2999 -g on the
leader's thread for 6 s inside the steady window (no RPC block reads in it), 17,499 samples; the XP lines'
per-phase counters over 259 full blocks agree with it.

## 1. Where L's 72 ms a block go

L is on its CPU 98.6% of the time (perf sched timehist, 5 s: 4,928 ms run, ~1 ms of poll a block), so a
block costs what L's thread costs. Per block (32,260 transfers, 32,180 of them hot):

| item | % of L | ms a block | what it is |
|---|---|---|---|
| **emit: x3_put_nonce_at** | **22.8** | **16.4** | the expiring nonce's writes into store/state.tl: the ring slot, the new seen entry and the evicted one, ~3 records a transaction (97k a block) |
| - of it, state.tl's sstores (bk_state_sstore, _hv, st_jslot) | 9.1 | 6.6 | record allocation, journal, dirty marks |
| - of it, the slot table probes ahead (x3_spf_new, x3_spf_tok) | 5.9 | 4.2 | |
| - of it, the r3 stream (sr3_early: sr3_stream1, r3_slot_w) | 5.8 | 4.1 | each written record to its r3 worker |
| emit: x3_put_bal | 3.4 | 2.4 | the dirty balance cells into state.tl (~16k a block) |
| keys: x3_keys_at | 7.0 | 5.0 | ring slot keys, evicted hashes' seen keys, new seen trie keys: mostly cache misses on the 384 MB key cells (x3_ksc), not keccak |
| **kernel: xe_tx** | **5.2** | **3.7** | the transfers themselves |
| prep: x3_prep | 4.5 | 3.2 | the records' index columns |
| x3_hot's own loop, x3_dirty, x3_acc, x3_bal, x3_order, x4_hot | 8.4 | 6.0 | per-candidate bookkeeping |
| x3_ring_need | 2.2 | 1.6 | ring and seen probes |
| general segment (hd_exec_tx: 80 self-transfers a block) | 1.1 | 0.8 | |
| x3_after, assembly, the rest of execution | ~3.6 | ~2.6 | |
| **execution (xe_exec_run)** | **60.2** | **43.3** | |
| seal (xe_seal_block: sf_walk 9.2, vt_keep_slot 2.8, keep_pre 1.5) | 13.6 | 9.8 | the overlay's seal walk over state.tl |
| consensus (cct_drain, vd_flush) | 9.0 | 6.5 | |
| intake (node_intake, xin_drain) | ~5 | ~3.6 | |
| finalize, selection, other | ~12 | ~8.6 | |

The kernel is 3.7 of execution's 43.3 ms. The rest is moving values into and out of the kernel's columns and
writing them into store/state.tl, the r3 stream included.

## 2. What sharding the kernel alone buys

xe_par_block (src-tl/xe/xe_par.tl) already runs the hot segment on P shards by sender with
xe_parallel.md's conservative rule, property-tested against the serial kernel. Measured there: 2.0-2.1x at P=6
within one CCD, 1.35x at P=8 across two (barrier waits ~350 us a block). On today's block that is 3.7 ms to
~1.8 ms: -1.9 ms of 72, 2.6%. Partitioning the transfers by sender and token is necessary for the target, not
sufficient: the order-of-magnitude has to come from the 39.6 ms around the kernel.

## 3. Design

Exec workers W_1 .. W_P (P = 6 to start), forked once at startup beside the sealer Z (xe_x4.tl x4_warm,
without L's private mappings), pinned near L, sharing xe's arenas, admission's slab, x3's scratch lines and
key caches (mapped shared before the fork). L is party 0. Three passes a block, each ended by a barrier on
done words (the xe_par/xe_rl pattern: futex after a short spin, a dead worker's part run by L):

1. **Per position (no conflicts):** worker w takes positions [w n/P, (w+1) n/P) and runs what reads only its
   position's record and the committed arenas: prep (the index columns), the ring and seen probes
   (x3_ring_need), the keys (ring slot trie key, the evicted hash's seen key, the new seen entry's trie key;
   x3_keys_at), and the candidates' cache checks (x3_acc, x3_bal). Ring positions are ptr + j assuming every
   candidate runs; the rare position that does not (a Slow or invalid kernel status) shifts the ones after
   it, and L recomputes only those. Today on L: 11.0 ms.
2. **By sender, token and hash (xe_par_block):** route each position to its sender's shard; phase A checks
   debits against committed balances less the sender's own earlier debits (credits ignored), the sender's
   zero rule and the nonce against committed seen and ring; M checks each recipient's zero rule and each
   hash's exclusions on its owner shard; B1 and B2 apply balances, evictions, then inserts. A flagged
   transaction (and its sender's later ones) is deferred by the builder; a verifier runs the block serially.
   Today on L: the kernel 3.7 + its bookkeeping 6.0 ms.
3. **By key (the write set):** each worker emits its keys' final values once a block into its write-set slice
   (xe_st.tl XW entries; xe_par_block already writes them), and streams its slice to r3 in r3's own key
   partition (kid & 15, xe_stage.tl xsg_part): the r3 feed comes from the write set, not from state.tl's dirty
   records. Today on L: put_nonce's and put_bal's r3 stream 4.1 ms.

**The leader merges:** it reads the first flag, adds the fee manager's and collected fees' totals, sets the
ring pointer, and posts the block and its write-set ranges (xe_stage.tl xsg_post, xsg_ws, xsg_close): a
handful of words a block, ~0.3-1 ms with the barriers (est., from xe_par_block's).

**state.tl leaves L (stage 4 of xe_shard_exec.md section 8, the prerequisite for the rest).** The 6.6 ms of
sstores, 4.2 ms of slot probes, put_bal's 2.4 ms and the seal walk's 6.6 ms are state.tl's single writer
working in L's process. The state owner S, one process, applies each block's write set to state.tl while L
runs the next block's passes, keeps the overlays (the seal walk moves with it), runs the general segment
after the hot write set, answers the RPC's state reads and finalizes. L then never touches state.tl on the hot
path. xe's arenas are authoritative for the hot keys (balances, ring and seen: stage 2 made ring and seen
exact), so L does not wait for S except where a block's general segment needs the hot writes before it
(S runs it; L waits only for that block's result).

**State root identical to Rust.** Each key appears once a block in the write set with its final value, so r3's
canonical tries give the same root whatever the order the workers stream in; flagged blocks run serially;
every run's chain is replayed by Rust (xe_box.sh verify, VERIFY_LAST=1) and must be all_ok before a step
lands. xe_parallel.md's property tests (xe_prop, xe_pprop, xe_fprop) are what pass 2 must pass for P = 1, 2,
3, 8.

## 4. Expected L per block after each step (est., from section 1)

| step | moves off L | execution ms | L ms a block |
|---|---|---|---|
| today | | 43.3 | 72 |
| 1. pass 1 on P workers | keys, prep, probes, cache checks: 11.0 ms over P+1 parties | ~34 | ~63 |
| 2. pass 2: xe_par_block | kernel and bookkeeping 9.7 ms to ~1/2 at P=6, less merge | ~29 | ~58 |
| 3. pass 3: r3 fed from the write set | 4.1 ms | ~25 | ~54 |
| 4. S owns state.tl | sstores, probes, put_bal 13.2 ms; seal walk 6.6 ms; finalize's commit | **~4** | **~27** |

Step 4 is where the order of magnitude on execution comes from (43 -> ~4 ms); steps 1-3 shrink what S and
the workers must absorb and are each measurable alone. At ~27 ms a block L would carry ~1.2M tx/s; before
that, txgen (~455k offered from 12 pipes on socket 1), the front workers and r3 cap the bench
(xe_shard_exec.md Q6).

## 5. Step 1 built: x3_keys_at split with one key worker (TL_X3_KW=1)

xe_x4.tl x4k_start forks one worker K at startup (x4_warm, after Z) when TL_XE=4 and TL_X3_KW=1, having made
x3's scratch lines (x3_tsm) and key caches (x3_mka: the marks' trie keys, the ring key window, the 384 MB
per-position key cells) shared mappings before their first use. Per block, x3_keys(h) with h >= 4,096 copies
the refs and x3_ring_need's two hint words of positions h/2 .. h - 1 into K's 2 MiB region, posts, runs
x3_keys_at(0, h/2) itself, then waits for K's answer (a spin, then futex sleeps; a dead K's part is run by L
and K stays off). K copies the refs and hints into its own globals and runs the unchanged x3_keys_at(h/2, h).
Every output is per position (the position's scratch line and its ring position's key cell), so the halves
write disjoint bytes and the result is the serial pass's. Off by default.

Measured (this box, main 64dd3ded vs the same plus K, TL_X3_KW=1, ab.sh's recipe, the XP lines over each
run's full blocks): x3_k_ns 328 -> 275 ns a hot transaction, execution (exe_us, median) 40.26 -> 38.57 ms a
block (-1.7 ms), L's wait for K 0.23 ms a block (x4k=1:jobs:wait_us:late on the XP line); block p50 70 -> 68
ms. Landed tps did not follow at 12 txgen pipes: the faster arm drained the ready queue and paced (stalls=3
in ab.sh's line, p99 285 ms), so at ~455k the feed, not L, set the number (see the commit for the run at 20
pipes).

## 6. Note: block reads on L's thread

At 448k a steady-window profile with txgen's block reads running showed 28% of L's samples in
eth_getBlockByNumber (rpc_dispatch -> m_block_by -> rjc_fill: the block decoded again and its JSON written,
rs_decode 17%, rj_hex 9%). Answering those reads from the block store in load_qrpc.py instead moved them off
L and changed neither tps (454.4k vs 455.9k) nor the XP phases: L served them in time it would otherwise
spend in poll. They are not on the block's critical path today; a node serving real RPC load at this rate
would need them off L (written by Z, which has the block's bytes).
