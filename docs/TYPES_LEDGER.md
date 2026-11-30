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
| - | static instruction budgets (@insns) on the xe leader's per-transaction functions as perf regression gates (proofs to speed, below) | a hot function grown past its budget (a build that adds work to a per-transaction helper does not compile) | none: no corpus bug of the class yet | 0: follower, full, xe, xe over disk3 and disk3 validator ELFs byte-identical with and without (main 1dfb654f) | speed gates 249 -> 276 of 1,261 xe/ functions; ratchet ARCHITECTURE.md "Speed-gate ratchet" | (this change) |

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

## Proofs to speed

What a proof makes safe to delete or skip, one row per optimization, kept
whether or not it paid. A/B: N>=3 interleaved, layout-randomized
(scripts/bench-box/layout-ab.sh) on the clock-gated m4-metal-large, with
median, spread, N, server ID, MHz and commit; "not measured" until then.

| optimization | the proof it rests on | where | A/B (median, spread, N, server, MHz, commit) | verdict |
|---|---|---|---|---|
| @insns budgets on 29 per-transaction helpers of the leader (x3_rec, x3_tsp, x3_cell, x3_walk, x3_dirty, x3_kwhy, xpp_item, xpp_item_len, xpp_result, xpp_ref, xe_pf_tx, xe_pf_rec, xe_pf_ring, xsl_receipt, xsl_put_gen, xi_rec, xi_fill, xi_tokid, xk_hash, xk_same, xk_unpend, xw_release, xe_cell, xe_flg, xe_owns) and the follower (imp_sender_at, imp_tx_gaslim, imp_is_system, imp_skip_tx); xe_tx1 @insns(9600) and xe_batch @insns(50 + 9900 * n), xe_seen_fix an @event | tl0c/cost.tl's static bound at every build (lane 1's mechanism) | src-tl/xe, node/import.tl | none needed: ELFs byte-identical | landed as gates. Not gated yet: x3_hot's loop body is inline (needs a helper), x3_undo probes the uncapped seen table, x3_bal/x3_utok are bounded by their cold state read (unbounded over disk3), and the follower's exec path is unbounded through tree_check's fan-out |
| finalization copies the kept transaction hashes into the RPC store, keeps the block's first decode, and refills the pool's kept hashes from xe's records | sealed KeptHx (made only by val_rpc.tl rs_kept_hx's digest and count check, read only once checked: 115/116, tests/units reject_kept_hx_unkeyed and reject_kept_hx_unchecked); @modifies on lz_stage_block and rs_alloc (checked over all they call) naming none of the decode pool | node/rpc.tl rpc_after_block, node/voter.tl vt_fin_ovl, xe/xe_pipe.tl xe_fin_hx | not measured yet (no bench box free: the member's box quota was full) | branch speed/fin; candidate 1 moved to the lane "perf: prune redundant work", which takes it from here |
| typestate erasing runtime state flags on the leader | sessions (tl0c/session.tl) | xe_src_rec/xm_at (8-15 calls a transaction, 3-6 cycles each), xq_at/xq_slot, xsa_st, xsn_ready, xpp_buf == 0 | not measured: about 60-140 cycles a transaction in all by the source and @insns (0.2-0.5% of L) | did not pay: the real cost at those sites is call overhead and repeated address work, which hoisting or inlining removes without a type; worth sessions for bugs (x3/x4 phase flags), not cycles |
| no-alias facts keeping globals and span words in registers | @modifies (scalar globals have no address, so only g = e writes one; across calls the callee's checked list) | x3_prep (141 global loads, 58 reloads with no call between), x3_walk, xk_cell's probe loop, xe_tx's replay hash read twice | prototype only (static): x3_prep 2,466 -> 2,507 instructions, stack loads 60 -> 109; ELF +98 KB | did not pay: tl0 locals have no address and allocated registers are callee-saved, so aliasing costs only L1-hit reloads, about 15-25 cycles a transaction; a key pays only when lane 5 gives it a register. Left to lanes 2 and 5 |
| parallel execution without runtime conflict checks from disjoint footprints | det.tl determinism plus footprint soundness | none on L: the hot segment runs serially on xe_kern with no conflict check; checks exist only in TL_PAR's committer (dropped Nov 27) and xe_par_block's phase M (semantic bounds, not read/write conflicts) | not measured: nothing to remove on L | not pursued: the site is the general segment's future footprint scheduler (xe_fp.tl's xfp_rec_first/xfp_kid, between xpp_fp and xpp_exec_once), and the proof it needs is footprint soundness (every access inside P_fp(calldata)), not determinism |

## Target corpus

The bugs the existing checks missed. Each names its class and the type or
constraint that makes it a compile error (filled in as the rules land).

| bug | fix | class | rule that rejects it | bugrev |
|---|---|---|---|---|
| r3 hot leaf: an 8-bit close number in the leaf header made a leaf written 256k closes later look already listed, so the close hashed a stale branch (wrong state root) | 1812e072 | width / wrap (refinement) | @refines(r3k_ref_step, r3k_abs) on r3_slot/acct/delacct/close/root: refck_r3 (every close against the from-scratch map, every gap 1..600) | r3_hot_close_wrap: `refck_r3: REJECT close=257 what=root engine=a6e8dd84... ref=fd2f9092...` (inline: what=acct, a stale storage root in the account leaf) |
| front workers staged transactions before the head's gas table was set; the kernel trusted the admitted gas (E_GAS_SUM at import) | 8208c413 | out-of-order state (refinement) | @refines on xin_pub_facts and the intake steps: refck_xein (staged intrinsic gas == the node's at the head, exhaustive to depth 7) | xe_gas_table_early: `refck_xein: FAIL stage-igas tx=0 got=13000 ref=34356` |
| validator applied only a V line's gas override, not its forks (T15 genesis refused with E_STATE_ROOT) | ba7b200d | wrong fork gate | 90, @effect(vline) | vline_forks_dropped |
| verifier import failures behind withdrawn throughput results: the xe cold tier applied an ACC after a removing group (the removed account came back as an empty leaf: wrong root) | cc292429 | parity (refinement) | @refines(xck_ref, xck_abs) on xc_put/xc_block/xc_undo: refck_xecold | xc_acc_after_removal: `refck_xecold: REJECT phase=apply what=abs.exists key=1`; the disk3 seam's d71f2a8e and bd7bd9d7 are not reintroduced (no seam checker yet: d3_block_ws and disk3's xc_block/xc_undo stay @unrefined) |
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
| - | refinement: xe (intake, kernel, shards, cold tier, r3 feed), disk3, r3 streaming roots and deferred roots refine the reference state machine per block step: `@refines(REF, ABS)` or `@unrefined("reason")` required on every engine step function in scope (docs/ARCHITECTURE.md, Refinement) | bounded model checkers in tl (src-tl/tests/refck_*.tl), engine and reference in one program, ABS over the engine's whole state (every universe key read back through the engine's own read path, plus the root, plus what it defers forced) compared after every step, over every step sequence within a stated universe and depth; reference = refck_spec.tl (store/state.tl's semantics as maps) rooted from scratch by refck_root.tl (no code shared with store/mpt*), xe_ref.tl for the kernel, the node's own decode/intrinsic gas/admission for the intake; per-checker bounds in docs/ARCHITECTURE.md | bounded: exhaustive within each stated universe and depth, plus wrap families to 600 closes; nothing proven unbounded; random lines are tested only | keccak assumed collision-free where roots are compared (every checker also compares the fields themselves); the references are hand transcriptions (rs_ of store/state.tl, xe_ref of hd_aa, the cold tier's map of state_iface.md) or the node's own functions (refck_xein), so a bug shared with the reference is invisible; small universes (2-6 accounts); one process for the intake (no seqlock races); not driven: the disk3 xe seam (d3_block_ws), x3/x4 segments, r3 at R=16 and bucket records, disk3 forked readers and build child | r3_hot_close_wrap and pipe_r3_heat_wrap (1812e072), xe_gas_table_early (8208c413), xc_acc_after_removal (cc292429), xe_kern_vb_order (4c319762), xe_kern_gascap_order (ec354f25), refck_d3_has_storage_top (d3core review find) | no build time; the checkers run in GROUP=drivers/xe (.run about 3.5 min in all on 4 shared cores, .heavy about 40 min); run time zero: validator (full, disk3, xe, pipelined disk3) and follower ELFs byte-identical with and without the annotations | refines 49 of 52 engine step functions (94%), 3 @unrefined (the disk3 xe seam: d3_block_ws, its xc_block and xc_undo); 65 @refines in all with state_full/state.tl; ratchet 49 | cd9b14e0, e4488d67, fd87efa6, 321c28ad, this push |
| - | global invariants on the node path: supply, nonces, gas sum == gas_used, receipts and roots commit to exactly the executed txs, fork-gate monotonicity | in progress | | | | | | |
| - | concurrency: race and deadlock freedom of xe workers, rings and futex protocols; parallel execution independent of schedule | in progress | | | | | | |
| - | consensus safety and liveness against its spec; disk3 crash consistency (every crash point recovers a committed prefix) | in progress | | | | | | |
| - | resources beyond @total: memory high-water bounds, no allocation in the run phase; constant time for all secret-dependent code | in progress | | | | | | |
| - | trusted reasons discharged into proof obligations | in progress | | | | | | |

