# xe TL_XE=3: the pipeline's hot segment on the kernel

Status: built, Nov 29 2026. Code: src-tl/xe/xe_x3.tl (prefix x3_), its seams
in src-tl/xe/xe_pipe.tl (xpp_exec_once's switch point, xe_exec_run,
xg_propose), node/import.tl (xe_block_begin's result, the import's first
receipt index, and xe_hot_base; src-tl/xe/xe_none.tl's stubs elsewhere), src-tl/xe/xe_nst.tl (the journal: xn_jn, xn_jmark,
xn_jent) and src-tl/xe/xe_fe.tl (xfe_okft: a 0x76 naming no fee token
walked as hot). Test: tests/node/xe_x3/run.sh (scripts/test.sh, groups xe
and val_full).

## What runs

TL_XE=3 in a STATE_FILES=xe build (the validator through xe_glue.tl, the
offline builder with XE_PIPE=1) changes only xe's pipeline (docs/engine/
xe_intake.md section 3.1). TL_XE unset is unchanged; TL_XE=1 is X-M1's hook
inside the import (docs/engine/xe_m1.md), unchanged; in TL_XE=3 X-M1's hook
is off (xe_nb.tl xe_block_begin).

A block is [hot segment][general segment] (docs/engine/xe_parallel.md). Per
proposal, on the leader, after selection:

1. **Records** (x3_prep, x3_walk, XE_KB at a time). The pipeline's records
   (xe_src.tl's slab; the v0 feed fills only the hash, length, gas limit and
   a sender when the node already has one) are completed once per hardfork
   as admission would: one walk of the raw bytes (xe_fe.tl xfe_t76: the hot
   shape, transfer or transferWithMemo, the fee token pathUSD or none, in
   which case the call's token pays, as X-M1's), the senders missing
   (keccak256_many of the signing payloads, one batched recovery), the replay
   hashes and seen keys (keccak256_many), account indexes and token columns
   (xe_idx.tl). The mark (the record's last u32, XR_SEEN_KID, unused by v0)
   says done, hot or not. The candidates are the selection's leading run
   whose records are hot and whose tokens' configs and fee side read this
   block (xe_nb.tl xe_tcfg, xe_fee: every block).
2. **Fill** (x3_acc, x3_bal, x3_utok). The kernel's arenas (xe_nb.tl xe_mm)
   are a cache of the node state: an account's facts (its flags byte),
   balance per token column and, for a transaction naming no fee token, its
   user_tokens entry being zero, are read from the node state on first touch
   and tagged with the fill epoch x3_ep (x3_ar: 128 bytes an account).
   Warm accounts cost nothing. The ring and seen table are filled once, at
   the first proposal and after a drop (x3_ring_fill: the node's ring from
   its pointer, oldest first, each hash's seen value), then kept by the
   kernel and x3_ring_sync.
3. **Kernel**: xe_tx over the candidates in block order (xe_batch's
   prefetches, on xe_mm) until the first that is not a plain success
   (XE_SLOW or an invalid one: nothing written; a revert, XE_REVERT, is taken
   back out of the arenas by x3_undo: the kernel's revert rows have not been
   compared with the generic path) or whose gas limit no longer fits the
   block's non-shared gas (imp_execute1's gas cut: the block ends there, the
   rest back to the queue's head). That transaction and everything after it
   are the general segment. xe_ser_block is not used: it runs a whole block
   on xe_par.tl's own state without stopping at the first failure. Then the
   segment's keys, keccak256_many: each position's ring slot key, the evicted
   hashes' seen keys, the trie keys of the records the writes make.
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
   cell gone, the new one's seen value), and every account the block's
   journal shows written after the hot segment's writes (an account record,
   its balance in a token xe knows, its receive policy, its user_tokens
   entry) loses its cells (x3_kill; x3_rm_find maps a slot key to its
   account). The cache then reflects the block once it is sealed
   (x3_sealed: x3_tag).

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
(accounts invalidated), x3_ring= (ring slots caught up from general
transactions), x3_drop= (cache drops, total), x3_rev= (reverts undone),
x3_cut= (blocks cut in the hot segment), and L's ns a transaction:
x3_fill_ns (records and cold cells, a hot transaction; x3_prep_ns is the
records' part: walk, recovery, hashes), x3_k_ns (kernel and the segment's
keys), x3_emit_ns (the writes and receipts; x3_rcpt_ns the receipts),
x3_gen_ns (a general transaction: the import less emit, with the cache's
catch-up); RESULT adds x3_blk= (blocks with a hot segment).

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

tests/node/xe_x3/run.sh, inputs on the offline builder, each chain with
TL_XE unset and TL_XE=3 byte for byte the same (the B and R lines: a block
hash covers its state, receipts and transactions roots, bloom and gas) and
the TL_XE=3 chain imported by the full validator ("RESULT check all_ok=1"):

| input | what | x3_hot / x3_gen | also |
|---|---|---|---|
| txg | TXG=1 | 1,600 / 0 | |
| mix | MIX "1 1 1 1 30 1" (EIP-1559, protocol and 2D nonces, fresh accounts, expiring with the fee token left to the call's, fee-token payers), failed ones retried | 280 / 1,496 | x3_inv 400, x3_ring 1,276 |
| memo | TXG=1, every call transferWithMemo | 1,600 / 0 | |
| decoy | TXG=1, NB_DECOY=3 | 2,050 / 0 | x3_drop 3 |
| cut | TXG=1, block gas limit 2,000,000 | 1,600 / 0 | x3_cut 45 |
| t15 | TXG=1, 55% transferWithMemo, T14 and T15 from genesis | 1,600 / 0 | chains only (*) |
| t15mix | mix on that genesis | 280 / 1,496 | chains only (*) |
| evt, evf | TXG=1 on a ring that has come round (TL_NB_RING=7000; evf with a live slot) | 1,800 / 0 | a wrapped ring filled |
| evm | the mix on such a ring | 26 / 4,312 | |

(*) The full validator refuses the builder's block 1 on the T15 genesis
with TL_XE unset too (tests/node/xe_m1 says the same), so there the chains
are the check. Canaries on mix: TL_XE3_CANARY=1 skips the invalidation,
TL_XE_CANARY=1 adds 1 to a balance the kernel writes; each changes the
chain. Not covered: a revert in the hot segment (no input reverts; x3_rev
counts them), a drop on a full ring (evt fills one once, about 0.4 s on the
Hand). On mix only the blocks that start with a hot transaction have a hot
segment: an account that never sent a nonce-bearing transaction (nonce 0) is
the generic path's (xe_nb.tl xe_acc's rule), so most of its expiring
transfers are general.

The mix found the journal epoch (step 4): without the new epoch, exec's
batched write-back of a balance the hot segment had written in the same
epoch left no journal entry, the stale cell went into a later block, and
the validator refused it (E_STATE_ROOT).

## Measurements

Shared 5-vCPU Hand (direction only for time), the offline builder over
48,000 TXG transfers (ACCOUNTS=1000 PER=48 FEED=4000 VALID=25 SIGNERS=2
TXG=1, blocks of 4,000 to 8,000), interleaved runs, chains identical, the
validator's import all_ok=1:

| run | exec tx/s (builder's exec_tx_s) |
|---|---|
| TL_XE unset (the v0 seam, imp_execute of every transaction) | 18,725 - 18,776 |
| TL_XE=3 | 52,278 - 71,663 |

TL_XE=3's phases (ns a hot transaction, two runs): records 9,761 - 11,342
(walk, sender recovery, hashes: this bench's v0 feed has no senders, which
the node's sender cache gives), cold cells about 200 (2,500 fills for 48,000
transactions), kernel with the keys 555 - 773, emit 3,181 - 6,849 (the
receipts 323 - 370 of it; the rest is the node state's writes, five a
transaction, as X-M1's write-back).
