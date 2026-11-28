# xe M1: the serial kernel inside the offline builder

Status: X-M1 landed on a branch (Nov 28 2026). Code: src-tl/xe/xe_nb.tl
(integration), xe_idx.tl (index), xe_nst.tl (the node-state seam),
xe_shadow.tl (TL_XE=2), xe_none.tl (the stub every other build links), over
src-tl/xe/xe_kern.tl unchanged (docs/engine/xe_kernel_shape.md). Test:
tests/node/xe_m1/run.sh. Bench: scripts/engine/xe_m1_bench.sh.

## What runs

A STATE_FILES=xe build of the offline builder (scripts/node-build/build.sh;
bench.sh XE=1) links src-tl/xe/xe.files; with TL_XE=1 node/import.tl's plain
build branch (imp_build, no defer, no TL_PAR, no sub-blocks, no warm
workers, the batched write-back) asks `xe_run_tx(k)` before `exec_tx`:

1. At the first transaction of a run, `xe_detect` takes the longest run of
   admitted transactions from k (at most 4,096), from their fields and
   senders alone: a 0x76 transaction of the chain on the expiring nonce key,
   no valid_after, fee payer, key authorization, authorization list or
   access list, a 65-byte secp256k1 signature, fees below 2^64, one call
   with no value into a TIP-20, transfer(to, amount) with a clean recipient
   word and an amount below 2^128, the fee token named as a TIP-20 or left
   to the call's, a gas limit within the fork's cap, and hd_ftk's replay
   hash for this sender. Only T12 and T13 outside zones (T14's configurable
   accounts change the intrinsic gas and the sender checks).
2. `xe_gather` reads from the node state every value the run needs into
   the kernel's arenas (one mapping, the kernel's layout): the ring pointer;
   per token once a run its config (initialized, paused, the registry
   binding, policy 1, currency USD, the coinbase's validator token) and,
   for a fee token, the fee manager's balance and collected_fees; per
   account once a run its facts (an existing account with a nonce and no
   code, no receive policy: else the kernel's XF_SLOW / XF_POLICY) and its
   balance per token (2^128 or more: XF_WIDE); user_tokens[sender] when
   the fee token is left to the call (nonzero ends the run); seen[h] (nonzero
   ends the run: a hash the state has seen is the generic path's); the ring
   slots' keys (keccak256_many, 256 at a time), their values (the hashes the
   run evicts) into the kernel's ring, the trie keys of the slots the run
   creates and the evicted hashes' seen keys in one more keccak256_many
   pass, then the evicted entries' expiries into the kernel's seen table.
3. `xe_kernel` runs src-tl/xe/xe_kern.tl's xe_tx over the run until its
   first transaction that is not plain success (a rejection, a revert or
   the kernel's generic case): the kernel writes nothing for that one, so
   the run ends before it and the import runs it with exec_tx. The seen
   table is emptied right after (every live cell holds a hash in a ring
   slot of the run).
4. Each transaction the loop then asks for gets the kernel's outputs as
   exec_tx leaves them (`xe_take`): if_success, if_gas_used and the
   receipt tail (node/handler.tl hd_logs_build's layout: the bloom, then
   Transfer(from, to, amount) by the token and Transfer(payer, fee manager,
   fee) by the fee token, bloom bits cached per account and token).
5. The run's writes go to the node state when the loop leaves the run
   (`xe_flush`, `xe_wb`): every balance that changed, collected_fees,
   the evicted seen entries zeroed, each transaction's seen entry and ring
   slot (offering the trie keys hashed at the gather), the ring pointer;
   each slot once, its final value, through its record handle. Only the
   transactions the loop took: when the loop stopped inside the run (its
   gas fit check, a deadline, a skip), the run is gathered and executed
   again for that prefix alone (nothing ran in between), then written back
   (`xe_rerun` counts these; 0 in the bench).

Handoff: xe's first run after a generic transaction flushes exec's batched
writes into the node state (`tp_bat_flush`); before a generic transaction
and before exec_block_end, `xe_leave` writes back the pending run and drops
exec's per-block cache (`sx_reset`, as tempo.tl tp_cache_bound does) when xe
wrote. xe keeps no values across runs (only the index, keys and record
handles), so the builder's retries, rewinds and decoys need nothing from it.

## Checks

- tests/node/xe_m1/run.sh (scripts/test.sh val_full): on TXG=1, the expiring
  MIX and MIX "1 1 1 1 4 1" (2,000 accounts, 4 each), the chain with TL_XE
  unset and TL_XE=1 is cmp-identical; the shadow mode agrees on every
  admitted transaction; an HD_FT=0 validator imports the xe chain
  (RESULT check all_ok=1); xe_pass=0 on the first two, > 0 on the mix
  (375 runs, 3,490 of 7,220 transactions xe's); the canary breaks the cmp.
- TL_XE=2 (shadow): per admitted transaction a run of one is planned, exec_tx
  runs, and the result, gas, log bytes, bloom and every slot xe would write
  (read back after flushing exec's batch) are compared; the first difference
  exits 70. On the bench's 48,000 TXG transfers: xe_sh_ok=48000.
- Untested here: eviction (the bench's ring never wraps: 3,000,000 slots);
  the code is the gather's reads of ring values and seen entries feeding
  the kernel's own eviction, which scripts/engine/xe_kern.sh checks.

## Measurements

The exec window as the bench counts it (imp_execute less the roots, the
tenth argument's instructions:u; exec_tx_s_f the microsecond timer),
ACCOUNTS=1000 PER=48 FEED=4000 VALID=25 SIGNERS=2, 48,000 transfers, on a
shared 5-vCPU development machine (EPYC, direction only for time):

scripts/engine/xe_m1_bench.sh N=3 (one core, interleaved; medians, ranges):

| input | generic (lanes) | xe | xe: gather / kernel / write-back |
|---|---|---|---|
| TXG=1, instructions a tx | 64,882 | 21,455 | 6,262 / 1,371 / 3,557 |
| TXG=1, us a tx | 11.33 (10.51-12.92) | 5.18 (5.10-6.24) | 1.42 / 0.41 / 2.30 |
| expiring, instructions a tx | 61,369 | 21,034 | 6,151 / 1,368 / 3,441 |
| expiring, us a tx | 11.10 (11.01-13.45) | 5.03 (4.97-5.35) | 1.50 / 0.40 / 2.26 |

The rest of the xe window (about 10,300 instructions) is the import's: the
sender loop, hd_ftk_block's replay hashes and seen keys, block begin and
end, the receipts and their trie puts. Gather and write-back are memory
bound (node-state records: hash lookups, new slot records for every seen
entry and ring slot, the block journal): their time per instruction is
several times the kernel's. Time from the bench box replaces these.

Budgets (comments on the functions, from the figures above): gather 1,400
ns/tx, kernel 250 ns/tx (now 400-500 on that machine with the seen table's pages
faulted in at start), write-back 900 ns/tx.

## Files and hooks

- node/iface.tl: XE_PASS. node/import.tl: `xe_block_begin` before the loop,
  `xe_run_tx` / `xe_after` around exec_tx in the plain branch, `xe_leave`
  before exec_block_end. node/propose.tl: pr_us_exec. drivers/node_build.tl:
  xe_seed in nb_fund, xe_init after the anchor, exec_us_f, exec_tx_s_f and
  xe_summary in RESULT (xe_tx, xe_pass, xe_runs, xe_rerun, xe_g_ns,
  xe_k_ns, xe_w_ns and, with the counter, xe_g_ins, xe_k_ins, xe_w_ins).
- node/sources.sh links xe_none.tl unless STATE_FILES=xe (whose builds link
  src-tl/xe/xe.files after the node); bench.sh XE=1 builds nb-xe with
  STATE_FILES=xe and runs the builder with TL_XE=1, the CHECK validator
  with TL_XE unset.
