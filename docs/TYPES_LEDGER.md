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
| - | zero @trusted: regions and ownership for shared memory, arenas and mmap results (trusted base; classes below) | in progress | | | 1,106 @trusted functions, 8,878 lines; ratchet a5a99cf2 | a5a99cf2 |
| - | state-transition specs in the node path (nonce monotonicity, supply conservation) | in progress | | | | |
| - | optimizations from proven facts (purity, no-alias, typestate erasure, disjoint footprints) | in progress | | | | |

## Zero @trusted: the trusted base

Goal: 0 @trusted functions and 0 @legacy files under src-tl. What stays
trusted moves into one counted place, never out of sight: the compiler
intrinsics whose contracts the checker assumes (one registry,
src-tl/tl0c/intrinsics.tl, one "// intrinsic NAME: contract; test: PATH"
line per intrinsic, with its table in docs/ARCHITECTURE.md), the committed
seed binary, and the kernel ABI (stated assumptions).

The ratchet (scripts/meter.sh, landed in a5a99cf2): every run prints the
@trusted functions and their function lines in all and per directory
("trusteddir") and the intrinsics in the trusted base; --check fails above
ARCHITECTURE.md's "Trusted ratchet: trusted <= F functions and <= L
function lines" and "Trusted base ratchet: intrinsics <= N" lines, and
notes when they can come down. Until the registry exists the meter counts
tl0c/lex.tl's builtins S_EXIT .. S_NW_LAST (36); once it exists it counts
the registry's "// intrinsic " lines, so an intrinsic added to replace
@trusted functions raises N there, with its reason.

At 47b1a659: 1,106 @trusted functions, 8,878 function lines (2.1%), 36
intrinsics, 0 @legacy. By directory (functions / lines): crypto 117 /
2,575, store 160 / 1,942, exec 290 / 1,263, net 108 / 655, node 129 / 666,
xe 89 / 626, consensus 117 / 544, the rest 96 / 607.

### Classes of the trusted rows and their lanes

Every row classified by its stated reason (docs/trusted_classes.tsv: file,
function, class, lane; at 47b1a659). Each class is attacked with one general
mechanism, not per-function proofs.

| class | what the reason stands for (the obligation) | regions lane | crypto lane | syscall lane | general mechanism |
|---|---|---|---|---|---|
| region_global | a global pointer is 0 or a block, mapping or shared region of known size made once; the index is checked or masked | 440 | 19 | 0 | span globals (tl0c/region.tl rg_gspans) widened: any @span(return, n) allocator, constant-expression sizes, returns after a halt never reached, regions carved from one mapping (xm_at), pointer tables, (pointer, length) global pairs |
| region_param | a pointer parameter or call result has the bytes the caller promises | 89 | 12 | 0 | the promise as a declared @span / @span(return) the checker proves at every call |
| call_unchecked | a wrapper over code that was not checked yet | 119 | 5 | 0 | none needed once the callee checks: the wrapper's own sites prove |
| hook | a seam the node or a driver defines (several definitions) | 42 | 0 | 0 | each definition checked in the build that links it |
| arena_alloc | an allocator wrapper returns a span of the arena or a mapping | 43 | 3 | 0 | arena_alloc / rt_alloc / mmap results as spans of their size argument, sums included |
| other | the rest (a gas product the caller bounds, a halting helper) | 4 | 0 | 0 | per case |
| syscall | a raw syscall the typed table does not cover | 0 | 7 | 192 | typed syscalls: each number's buffers as spans, in the intrinsic registry |
| argv | the argv intrinsic into a fixed buffer | 0 | 2 | 35 | argv typed as an intrinsic with a span |
| jit_cpu | call2 into generated code, CPU instruction stubs (fences, rdtsc, movnti) | 0 | 49 | 12 | CPU instructions as intrinsics with contracts; JIT entry points with declared effects |
| futex_atomic | a futex word or atomic protocol | 0 | 0 | 2 | a typed atomic cell intrinsic |
| crypto_core | limb and accumulator bounds the interval prover does not keep | 0 | 18 | 0 | crypto lane |
| byte_loop | hot byte or word loops over caller buffers | 0 | 18 | 0 | crypto lane |
| all | | 736 | 133 | 241 | |

Lanes: "regions" is this lane (types: trusted base), the region, ownership
and "other" classes outside crypto/; "crypto" is "trusted: crypto cores and
byte loops" (every row in crypto/, and byte loops and arithmetic cores
anywhere); "syscall" is "trusted: syscall and CPU intrinsics" (raw
syscalls, argv, JIT stubs, CPU instructions, futex words), which owns the
intrinsic registry. A lane that lands a mechanism updates its counts here.

## Target corpus

The bugs the existing checks missed. Each names its class and the type or
constraint that makes it a compile error (filled in as the rules land).

| bug | fix | class | rule that rejects it | bugrev |
|---|---|---|---|---|
| r3 hot leaf: an 8-bit close number in the leaf header made a leaf written 256k closes later look already listed, so the close hashed a stale branch (wrong state root) | 1812e072 | | | |
| front workers staged transactions before the head's gas table was set; the kernel trusted the admitted gas (E_GAS_SUM at import) | 8208c413 | out-of-order state (refinement) | @refines on xin_pub_facts and the intake steps: refck_xein (staged intrinsic gas == the node's at the head, exhaustive to depth 7) | xe_gas_table_early: `refck_xein: FAIL stage-igas tx=0 got=13000 ref=34356` |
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
| - | refinement: xe, disk3, r3 streaming roots and deferred roots refine the reference state machine per block step: `@refines(REF, ABS)` / `@unrefined("reason")` required on every engine step function in scope (docs/ARCHITECTURE.md, Refinement) | bounded model checkers in tl (src-tl/tests/refck_*.tl): engine and reference in one program, ABS over the engine's whole state compared after every step, every step sequence within a stated scope. xe intake (refck_xein): every order of 7 steps over head/gas table/publish/arrive/flush/admit/new head (428,125 sequences), 13 transactions, plus a 600-block ring-wrap family | bounded (exhaustive within scope), not unbounded; random runs labelled tested | the reference is the node's own decode, intrinsic gas and admission checks linked beside the engine (a bug shared by both is invisible); one process, one worker (seqlock races between publish and take not explored; that is the concurrency lane's); keccak collision-free | xe_gas_table_early (8208c413) | no build time (checkers run in GROUP=xe/drivers: refck_xein 42 s); run time zero: validator (full, disk3, xe, pipe) and follower ELFs byte-identical | refines 8 of 48 step functions (ratchet 8) | in progress |
| - | global invariants on the node path: supply, nonces, gas sum == gas_used, receipts and roots commit to exactly the executed txs, fork-gate monotonicity | in progress | | | | | | |
| - | concurrency: race and deadlock freedom of xe workers, rings and futex protocols; parallel execution independent of schedule | in progress | | | | | | |
| - | consensus safety and liveness against its spec; disk3 crash consistency (every crash point recovers a committed prefix) | in progress | | | | | | |
| - | resources beyond @total: memory high-water bounds, no allocation in the run phase; constant time for all secret-dependent code | in progress | | | | | | |
| - | trusted reasons discharged into proof obligations | in progress | | | | | | |

