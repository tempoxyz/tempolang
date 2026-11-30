# Types that pay: the ledger

Each row is a type or constraint that is on by default (no annotation needed
to get its check), the bug classes it removes, the real bugs it now rejects
at compile time (tests/bugrev cases), what it costs or saves at run time,
and the commit that landed it. Rows are ranked by bugs caught, then by
performance delta. A feature that did not pay stays here with why.

Measured on main 1c59b52a (2026-11-30, scripts/meter.sh): 97.9% of src-tl
function lines checked, 2.1% @trusted (1,110 functions), 0 @legacy;
deterministic 5.8% of function lines (node/ 0.8%). Units and sealed types
are applied only to transaction application and gas in exec/; enums in six
files; 44 sessions.

How a row is proven:

- (a) bugrev: each corpus bug put back into the real tree fails to compile,
  with its error number on the bug's line (tests/bugrev/NAME.rev).
- (b) cost: the follower and validator ELFs are byte-identical with and
  without the feature (checker-only features), or an N>=3 interleaved A/B
  on the clock-gated m4-metal-large (xe_kern, replay, and 150k-offered node
  TPS with the full validator's verify all_ok).
- (c) bash scripts/test.sh and sh scripts/scorecard.sh --check pass.

## Ledger

| rank | feature (default-on) | bug classes killed | bugs caught (bugrev) | perf delta | meter | commit |
|---|---|---|---|---|---|---|
| - | domain units (gas, amounts, block number, nonce, time, offset vs length, slot, hash vs root) | in progress | | | | |
| - | validated tokens and typestate across the tx and block lifecycle, the r3 root pipeline, store open/flush | in progress | | | | |
| - | enums and exhaustive match for kinds; forks as types | in progress | | | | |
| - | determinism by default in node/, exec/, store/, xe/ | in progress | | | | |
| - | ownership and regions for shared memory, arenas, mmap results and futex words (trusted base) | in progress | | | | |
| - | state-transition specs in the node path (nonce monotonicity, supply conservation) | in progress | | | | |
| - | optimizations from proven facts (purity, no-alias, typestate erasure, disjoint footprints) | in progress | | | | |

## Target corpus

The bugs the existing checks missed. Each names its class and the type or
constraint that makes it a compile error (filled in as the rules land).

| bug | fix | class | rule that rejects it | bugrev |
|---|---|---|---|---|
| r3 hot leaf: an 8-bit close number in the leaf header made a leaf written 256k closes later look already listed, so the close hashed a stale branch (wrong state root) | 1812e072 | | | |
| front workers staged transactions before the head's gas table was set; the kernel trusted the admitted gas (E_GAS_SUM at import) | 8208c413 | | | |
| validator applied only a V line's gas override, not its forks (T15 genesis refused with E_STATE_ROOT) | ba7b200d | wrong fork gate | 90, @effect(vline) | vline_forks_dropped |
| verifier import failures behind withdrawn throughput results | | | | |
| a bench bundle computed the root inline on the leader (TL_FULL_R3 missing) | | | | |
| a harness compared xe's chain with itself (its own validator re-ran its own chain) | | | | |

## Verification track

Properties no type or local check decides, proven by a prover or verifier
the way @total is, each a default-on annotation with a meter and a ratchet.
Each row states the property, the prover and fragment, whether the proof is
unbounded or bounded (or only tested), its soundness caveats, the corpus bugs
the verifier rejects, and the proof's build time and run-time cost.

| rank | property (default-on) | prover, fragment | unbounded / bounded / tested | caveats | bugs caught | proof time, run-time cost | meter | commit |
|---|---|---|---|---|---|---|---|---|
| - | functional equivalence: xe/disk3 transition == interpreter (executable spec) == the reference precompiles; tl0c's x86 == interpreter (translation validation) | in progress | | | | | | |
| - | refinement: xe, disk3, r3 streaming roots and deferred roots refine the reference state machine per block step (@refines) | in progress | | | | | | |
| - | global invariants on the node path: supply, nonces, gas sum == gas_used, receipts and roots commit to exactly the executed txs, fork-gate monotonicity | in progress | | | | | | |
| - | concurrency: race and deadlock freedom of xe workers, rings and futex protocols; parallel execution independent of schedule | in progress | | | | | | |
| - | consensus safety and liveness against its spec; disk3 crash consistency (every crash point recovers a committed prefix) | in progress | | | | | | |
| - | resources beyond @total: memory high-water bounds, no allocation in the run phase; constant time for all secret-dependent code | in progress | | | | | | |
| - | trusted reasons discharged into proof obligations | in progress | | | | | | |

