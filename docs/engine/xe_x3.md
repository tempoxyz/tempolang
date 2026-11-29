# xe TL_XE=3: the pipeline's hot segment on the kernel

Status: built, Nov 29 2026. Code: src-tl/xe/xe_x3.tl (prefix x3_), its seams
in src-tl/xe/xe_pipe.tl (xpp_exec_once's switch point, xe_exec_run,
xg_propose), node/import.tl (xe_block_begin's result, the import's first
receipt index, and xe_hot_base; src-tl/xe/xe_none.tl's stubs elsewhere), src-tl/xe/xe_nst.tl (the journal: xn_jn, xn_jmark,
xn_jent, xn_jval, xn_jacct; the prefetch seam: xn_pf_on, xn_pf, xn_pf_acct,
xn_pf_flush; xe_nst_d3.tl's over disk3) and src-tl/xe/xe_fe.tl (xfe_okft: a 0x76 naming no fee token
walked as hot). Test: tests/node/xe_x3/run.sh (scripts/test.sh, groups xe
and val_full).

## What runs

TL_XE=3 in a STATE_FILES=xe build (the validator through xe_glue.tl, the
offline builder with XE_PIPE=1) changes only xe's pipeline (docs/engine/
xe_intake.md section 3.1). TL_XE unset is unchanged; TL_XE=1 is X-M1's hook
inside the import (docs/engine/xe_m1.md), unchanged; in TL_XE=3 X-M1's hook
is off (xe_nb.tl xe_block_begin).

A block is [hot segment][general segment] (docs/engine/xe_parallel.md). The
builder orders it so: every transaction the kernel runs goes first, in
selection order, then the rest in selection order (x3_order). That is a
valid order for any block the builder makes: a hot transaction is an
expiring-nonce one whose fee payer is its sender, so no per-sender nonce
sequence ties it to the others, and the general transactions keep their
relative order. TL_XE3_ARRIVAL=1 keeps the selection's order instead: the
hot segment is then its leading run (the differential against TL_XE unset).
Per proposal, on the leader, after selection:

1. **Records** (x3_prep, x3_walk, XE_KB at a time). The pipeline's records
   (xe_src.tl's slab; the v0 feed fills only the hash, length, gas limit and
   a sender when the node already has one) are completed once per hardfork
   as admission would: one walk of the raw bytes (xe_fe.tl xfe_t76: the hot
   shape, transfer or transferWithMemo, the fee token pathUSD or none, in
   which case the call's token pays, as X-M1's), the senders missing
   (keccak256_many of the signing payloads, one batched recovery), the replay
   hashes and seen keys (keccak256_many), account indexes and token columns
   (xe_idx.tl). The mark (the record's last u32, XR_SEEN_KID, unused by v0)
   says done, hot or not, and why not. Every position of the selection is
   prepared; the candidates are those whose records are hot and whose
   tokens' configs and fee side read this block (xe_nb.tl xe_tcfg, xe_fee:
   every block).
2. **Fill** (x3_acc, x3_bal, x3_utok). The kernel's arenas (xe_nb.tl xe_mm)
   are a cache of the node state: an account's facts (its flags byte),
   balance per token column and, for a transaction naming no fee token, its
   user_tokens entry being zero, are read from the node state on first touch
   and tagged with the fill epoch x3_ep (x3_ar: 128 bytes an account).
   Warm accounts cost nothing. The ring and seen table are filled once, at
   the first proposal and after a drop (x3_ring_fill: the node's ring from
   its pointer, oldest first, each hash's seen value), then kept by the
   kernel and x3_ring_sync. On a backend that batches its cold reads
   (xe_nst.tl's prefetch seam: xn_pf_on() 1), the fills read keys already
   fetched: before the candidates' fills one pass (x3_pf_block) queues every
   key this epoch's fills will read (each account's record and receive
   policy, its balance in each token it is used in, a sender's user_tokens
   entry; each account's once, X3_APF) with xn_pf / xn_pf_acct and issues
   them with one xn_pf_flush; x3_ring_sync does the same 4,096 slots at a
   time (the slots' keys, then the seen keys of the hashes they hold). Over
   the full state xn_pf_on() is 0 and neither pass runs.
3. **Kernel**: xe_tx over the candidates in selection order (xe_batch's
   prefetches, on xe_mm). One that is not a plain success (XE_SLOW or an
   invalid one: nothing written; a revert, XE_REVERT, is taken back out of
   the arenas by x3_undo: the kernel's revert rows have not been compared
   with the generic path) goes to the general segment and the next runs (with
   TL_XE3_ARRIVAL=1 the segment ends there). A gas limit that no longer fits
   the block's non-shared gas ends the block (imp_execute1's gas cut): the hot
   segment so far is the block, the rest back to the queue's head. Then
   x3_order writes the refs as [hot][rest], and the segment's keys,
   keccak256_many: each position's ring slot key, the evicted hashes' seen
   keys, the trie keys of the records the writes make. xe_ser_block is not
   used: it runs a whole block on xe_par.tl's own state without stopping at a
   transaction it refuses.
4. **Emit** (xe_hot_put, from imp_execute1's xe_block_begin after exec_block_begin, before
   the general segment's first transaction): the hot segment's final values
   into the node state through xe_nst.tl, each key once (every balance cell
   the kernel wrote, the fee manager's balance and collected_fees per fee
   token paid in, the evicted seen entries zeroed, each seen entry and ring
   slot with its trie key offered, the ring pointer), then a new journal
   epoch (state_checkpoint: store/state.tl journals a record once an epoch,
   so a slot the segment wrote and the general segment writes again in the
   same epoch, exec's batched write-back at the block's end, would not show),
   then the receipts into the open receipts trie at keys 0..h-1 with
   cumulative gas and bloom (xe_nb.tl xe_take's tails, the lanes, the RPC's
   kept receipts). The import's own receipts start at h and its gas at the
   segment's: roots, receipts root, bloom and the seal stay the node's.
5. **General**: xpp_exec_once assembles and executes the rest as today
   (build-mode imp_execute on just those refs; failed ones struck and the
   block executed again, writing the hot segment again each time).
6. **After** (x3_after, once the execution is final): the cache follows the
   general segment and the block's end: the ring and seen table catch up from
   the kernel's pointer to the node's (each slot's hash, the evicted one's
   cell gone, the new one's seen value), and each cached value whose record
   the block's journal shows written after the hot segment's writes is
   refreshed in place from that record (x3_inv; x3_rm_find maps a slot key
   to its account): a balance in a token xe knows (xn_jval: the slot
   record's value now, no read through the state), a receive policy (the
   flags' XF_POLICY), a user_tokens entry, an account record's facts (code,
   an existing account with nonce 0, from T14 a configuration commitment:
   xn_jacct, x3_facts_sync). Nothing is dropped: the general segment costs
   the next blocks no fills. The fee manager's balances and collected fees,
   and the tokens' configs, are read every block anyway. The cache then
   reflects the block once it is sealed (x3_sealed: x3_tag).

   The reverse map (slot key to account: x3_rm_put, x3_rm_find) has 4-byte
   cells, 8 per account of xe's account cap (xe_idx.tl xi_cap,
   TL_XE_ACCTS; three keys an account, load at most 3/8): mapped at its
   largest (32 MiB at XI_MAX), touched only in its first 8 x cap cells, so
   its resident part follows the cap (32 KiB at 1,024, 4 MiB at 131,072).
   Account lookups go through xi_find, which probes the capped table.

**The selection's estimate.** xe_pipe.tl's selection caps a block at what
fits the time left over the learned ns a transaction (xpp_xns, a moving
average). A ring fill and a cache filled from nothing are not costs of the
block's size: x3 reports them (x3_once_us: the ring fills' us, x3_rfill_us,
and the cold fills past X3_FILL_SS = 200 us a candidate) and xg_propose
learns from the execution less them; the first execution's deadline
(imp_b_deadline) moves by them too. Besides node/propose.tl's rule
(PR_EST_MIN transactions or more, or a capped block that filled its cap)
xe_pipe learns from every block of XPP_EST_N = 32 or more, and a sample is
at most XPP_XNS_MAX = 200 us a transaction. Before this, a bench-box disk3
run's first hot block (809 transactions, 11.4 s, nearly all of it the ring
fill read slot by slot from disk3) set xpp_xns to about 14 ms, the cap to
87 transactions a block, and no 87-transaction block (under PR_EST_MIN)
could lower it: 111.7 tx/s for the rest of the run. The ring is still
filled at the first proposal, not at the node's start: the node has no
hook where the state is known to be at the next proposal's parent (the
idle loop is val_glue.tl's and the state's position is the voter's), so
the first block pays for it, unlearned.

A proposal whose parent is not the block the cache reflects (a decoy, a
nullified view, a rewind, a proposal that failed or never sealed, a cache
whose ring pointer is not the node's) drops it first (x3_drop: a new epoch,
the ring and seen table emptied and filled again): correctness first; the
counter says how often. A ring fill reads every live slot (up to 3,000,000
once the ring has wrapped), so a drop costs about a second on a full ring.

## Counters

The XP line (xe_glue.tl, x3_summary: the last proposal) and the builder's
RESULT line (node_build_xe.tl, x3_result: totals): x3_hot= x3_gen= (hot and
general transactions), x3_fill= (cells read from the node state), x3_inv=
(cached values the general segment changed, refreshed in place), x3_ring=
(ring slots caught up from general transactions), x3_drop= (cache drops,
total), x3_rev= (reverts undone), x3_cut= (blocks cut in the hot segment),
and L's ns a transaction, every phase from xe_exec_run's clock (the XP
line's exe_us = fill + kernel + emit + roots + general): x3_fill_ns (records
and cold cells, a hot transaction; x3_prep_ns is the records' part: walk,
recovery, hashes), x3_k_ns (kernel and the segment's keys), x3_emit_ns (the
writes and receipts; x3_rcpt_ns the receipts), x3_gen_ns (a general
transaction: the execution less the other three and the roots, so with the
cache's catch-up and every round's re-execution of a block that struck a
transaction); then x3_why=<reason>:<count>,... (why each transaction of the
selection did not run hot; "-" when all did). Then x3_rfill_us= (us in ring
fills: the first one and the drops'), x3_once_us= (the one-time us the
selection did not learn: the ring fills and cold fills past X3_FILL_SS a
candidate), x3_pf= (keys queued for prefetch; 0 over the full state) and
xpp_xns= (the selection's learned execution ns a transaction after this
block). RESULT adds x3_blk= (blocks with a hot segment), the totals of the
first three, the final xpp_xns= and xpp_xs_max= (the largest sample
learned, ns a transaction).

x3_why's reasons (xe_x3.tl's list): 1 TL_XE=3 off for the block (the fork,
a zone, TL_PAR workers), 2 no hot segment (no cache, or no candidate); the
record: 60 its raw length, 61 not a 0x76 transaction, 62 the walk refused
it, 63 not the hot shape (a fee token other than pathUSD, a fee payer, an
access or authorization list, a protocol or 2D nonce, a virtual recipient,
...), 64 neither transfer nor transferWithMemo, 65 its signature, 66 no
sender, 67 the account index or token ids full; 70 the fee token's side
unread, 71 a cell the state did not answer, 72 a stored fee token
preference; the kernel (xe_nb.tl xe_kwhy's codes): 51 a revert, 52-57
invalid (price, gas, time, fee, replay, the ring full), 100 + an XE_SLOW
case (106-109 the fee part, 110-115 the call's configs and flags, 116-118
TIP-1060 credits and overflow, 119 gas); 80 after a gas cut (back to the
queue); 90 after the segment ended (TL_XE3_ARRIVAL=1).

## Running it

- Offline: `XE_PIPE=1 XE=3 scripts/node-build/bench.sh` (the builder nb-xe-xepipe with
  TL_XE=3; CHECK=1 imports the chain with the full validator).
- Node: a STATE_FILES=xe validator (scripts/node-devnet/build-validator.sh
  with STATE_FILES=xe, or `STATE_FILES=xe sh scripts/harness/pack.sh`) run with
  TL_XE=3 in its environment; a lone validator (vd_n <= 1) proposes through
  xe's pipeline and prints x3_* on each XP line. TL_PAR set explicitly turns
  it off (its workers would read the state before the hot segment's writes).
- Forks: T12 to T15 outside zones (X-M1's gate in xe_block_begin; from T14
  an account with a configuration commitment is the generic path's, as
  xe_acc); other forks run every transaction through the seam. A fork
  change between proposals drops the cache.

## Checks

tests/node/xe_x3/run.sh builds each input three ways on the offline builder:
TL_XE unset, TL_XE=3 TL_XE3_ARRIVAL=1 (its chain byte for byte TL_XE
unset's: the B and R lines, a block hash covering its state, receipts and
transactions roots, bloom and gas) and TL_XE=3 (hot first: the full
validator imports its chain, "RESULT check all_ok=1", and where every
transaction runs hot it equals TL_XE unset's too):

| input | what | TL_XE=3 x3_hot / x3_gen | arrival order | also |
|---|---|---|---|---|
| txg | TXG=1 | 1,600 / 0 | the same | |
| mix | MIX "1 1 1 1 30 1" (EIP-1559, protocol and 2D nonces, fresh accounts, expiring with the fee token left to the call's, fee-token payers, interleaved in arrival order), failed ones retried | 1,556 / 220 | 280 / 1,496 | x3_fill 1,800 (808 in arrival order), x3_inv 380, why 61:64, 63:228 |
| memo | TXG=1, every call transferWithMemo | 1,600 / 0 | the same | |
| decoy | TXG=1, NB_DECOY=3 | 2,050 / 0 | the same | x3_drop 3 |
| cut | TXG=1, block gas limit 2,000,000 | 1,600 / 0 | the same | x3_cut 45, why 80:3,181 |
| t15 | TXG=1, 55% transferWithMemo, T14 and T15 from genesis | 1,600 / 0 | the same | chains only (*) |
| t15mix | mix on that genesis | 1,556 / 220 | 280 / 1,496 | chains only (*) |
| noacct | TXG=1, holders with no account record | 1,600 / 0 | the same | |
| cap | mix with TL_XE_ACCTS=1024 | 1,556 / 220 | chains identical | |
| evt, evf | TXG=1 on a ring that has come round (TL_NB_RING=7000; evf with a live slot) | 1,800 / 0 | the same | a wrapped ring filled |
| evm | the mix on such a ring | 772 / 3,692 | | |

On every input the selection must not learn the ring fill: where the
fill (x3_rfill_us) over a block of 150 is more than 1 ms a transaction
(evt and evf fill a wrapped ring: about 0.7 s, 4.8 ms a transaction on the
Hand) every learned sample (xpp_xs_max: 59-84 us there) is below it, which
the fill's own block would not be if its time were learned.

(*) The full validator refuses the builder's block 1 on the T15 genesis
with TL_XE unset too (tests/node/xe_m1 says the same), so there the chains
are the check. Canaries on mix, in both orders: TL_XE3_CANARY=1 skips the
refresh, TL_XE_CANARY=1 adds 1 to a balance the kernel writes; each changes
the chain. Not covered: a revert in the hot segment (no input reverts;
x3_rev counts them), a drop on a full ring (evt fills one once, about 0.4 s
on the Hand).

The mix found the journal epoch (step 4): without the new epoch, exec's
batched write-back of a balance the hot segment had written in the same
epoch left no journal entry, the stale cell went into a later block, and
the validator refused it (E_STATE_ROOT).

## Measurements

Shared 5-vCPU Hand (direction only for time), the offline builder (XE_PIPE=1)
over two inputs, two interleaved rounds of the four modes (TL_XE unset,
TL_XE=1, TL_XE=3 TL_XE3_ARRIVAL=1, TL_XE=3), the builder's exec_tx_s:

| input | unset | TL_XE=1 | TL_XE=3 arrival | TL_XE=3 |
|---|---|---|---|---|
| txgen-like: 48,000 TXG transfers, 55% transferWithMemo, 4,000 senders holding only storage (TL_NB_NOACCT), FEED=4000 | 11,792 - 13,137 | 15,978 - 16,495 | 51,419 - 51,464 | 48,546 - 48,562 |
| load-like mix: MIX "1 1 1 1 30 1", 2,000 accounts x 8, FEED=4000 (5 blocks, 15,628 included, 1,116 struck and retried) | 6,688 - 6,702 | 7,343 - 7,546 | 13,994 - 14,845 | 20,118 - 21,722 |

On the mix TL_XE=3 runs 13,708 of 15,628 hot (arrival order: 68) with
6,000 fills (0.44 a hot transaction) and 2,784 values refreshed after the
general segments; x3_why=61:492,63:2544 (the EIP-1559 transfers, and the
0x76 ones on protocol or 2D nonces). Per hot transaction: records 14.6 us
(sender recovery: the bench's v0 records carry no sender, which the node's
sender cache gives), kernel with keys 1.0-2.3 us, emit 6.7-8.6 us. On the
txgen-like input every transaction runs hot either way (x3_why=-), 10,000
fills for 48,000 (one per account and token).

Before the reorder and the refresh, ADMIT's node run (load.sh 150k, the bench
box, main 7994e09) ran 9% hot (x3_hot 172,824 of 1,867,315: the hot
segment ended at a block's first refused transaction) with 15 fills a hot
transaction (each general transaction's writes dropped its accounts' cells).
