# Where tempolang's speed comes from: engine design vs tl0c's code generation

Measured 2026-12-01. tl0c's optimizations were turned off with its ablation switches (`TL_OPT`, `TL_OPT_OFF`: src-tl/tl0c/gen.tl, "optimization ablation"). The same xe and disk3 nodes were then built and run against Rust tempo 1.19.0 on one bench box, N=3 interleaved, and every tempolang chain was replayed by Rust. The second half is an inventory of the engine pieces, with what a Rust port could take back. It also lists where the compiler doesn't matter.

## The answer

The terms used here (xe, disk3, r3, tip20, public-mix, arm, offered, guards) are defined in Terms, right after this section.

- **On tip20, most of the lead over Rust is engine design.** With every tl0c optimization off (TL_OPT=0, a plain one-pass compiler), xe still lands **4.18x Rust** (89,262 vs 21,352 tx/s) and disk3 1.52x (32,450). tl0c's optimizations take those to 6.61x and 3.00x. On a log scale, design is ~76% of xe's lead (79% by CPU per transaction) and ~38% of disk3's (62% by CPU).
- **On public-mix, disk3's lead is the compiler's, and specifically the part only tl has.** disk3 leads Rust 1.19x (17,278 vs 14,579 tx/s). With a plain compiler it would be 0.52x Rust (7,584). The conventional optimizations bring it to parity (TL_OPT=1: 14,408, 0.99x). The proof-driven part (guards the checker proved need not be emitted) adds the last +20%, which is the whole lead. disk3 keeps only 3.0 of its 8 cores busy there, so codegen on its serial path is what moves it. Which guards matter most there has not been profiled.
- **On tip20, the part only tl has is small.** TL_OPT=1 turns off only what rests on the checker's proofs (facts, cse). That costs xe 1.8% of its tx/s, or 5.0% in CPU per transaction, because the default arm lands 95% of what it is offered, so its tx/s can't show the whole difference. The rest of what tl0c does (inlining, register allocation, instruction selection, its own range analysis) is what any optimizing compiler does, and LLVM does it better.
- **Codegen quality matters to tempolang itself.** A plain compiler costs xe 37% of its tx/s, disk3 49% on tip20 and 56% on public-mix. tl0c is still ~3x behind gcc -O2 on xe's compute-bound loops ([xe_codegen_gap.md](xe_codegen_gap.md)), so better codegen would raise tempolang's numbers further, most of all disk3's.
- **A Rust port loses nothing on the conventional codegen and can't get the proofs for free.** LLVM beats tl0c on everything conventional. The proof-driven guard elision is 1-2% on tip20 xe but 20% on public-mix disk3, and Rust only matches it with unchecked accesses behind invariants nobody checks. The design is what a port has to copy: one-pass intake, r3-style streaming roots, and xe's hot-shape path with a leader that only orders. The single-box Rust PRs measured so far compound to ~1.38x on tip20 (est.), under a fifth of the way to xe in log terms. On public-mix they compound to ~1.25x (est.), enough to pass disk3's 1.19x.

## Terms

- **xe**: the in-memory node with the execution engine for the TIP-20 hot shape: a transfer or transferWithMemo (0x76, expiring nonce, pathUSD fee). Its leader thread **L** pops admitted transactions and runs them through a native kernel over balance columns. It never runs an EVM for them. Front workers decode each transaction once into a 256-byte **XR record**, and a separate admission process checks it against resident state. See [xe_intake.md](xe_intake.md).
- **disk3**: the node over datadir v2: a resident record table on a WAL and delta layers, with a stager process ([disk3.md](disk3.md)). It runs the general EVM path, so it can run public-mix. xe can't.
- **r3**: streaming state roots ([r3.md](r3.md)). Fixed workers own trie subtrees, keep hot paths resident and hash the upper levels once per block.
- **tip20**: the scoreboard's load of TIP-20 hot-shape transfers only. **public-mix**: txgen's default mixed preset: transfers, transfers with memo, mints, MPP channel opens, zone deposits and withdrawals, and vault deposits and withdrawals.
- **arm**: one build and configuration in the rotation. **offered**: what the node's RPC accepted. An arm landing near its offer is bound by the load generator, not the node.
- **the checker and guards**: `tlc check0` proves which of the traps the source implies (bounds, overflow, divisor, fuel, call depth) can't fire. A **guard** is the code that tests one at run time, and the code generator leaves out each guard the checker proved.
- **validators and the follower**: the node binaries scripts/node-devnet/build-validator.sh builds (STATE_FILES=full, xe, disk3, and xe over disk3), and the block follower.
- **@insns and @tick**: per-function budgets on emitted instructions and cycles, checked at compile time (src-tl/tl0c/cost.tl and tick.tl). Switching an optimization off grows the code past them by design.

## Method

- **Switches.** `tlc build0` reads `TL_OPT` (0, 1 or 2) and `TL_OPT_OFF` (a comma list) from its environment. Unset, or at TL_OPT=2, the ELF is byte-identical. Checked for the full, xe, disk3 and xe-over-disk3 validators and the follower, and the bootstrap fixed point holds. Each switch only takes a choice away, so the code that runs in its place is the code the optimization replaced. Every trap the source implies is still there, and @insns and @tick budgets are skipped with any switch off.

| switch | what turning it off emits instead | val_xe size vs default |
|---|---|---|
| facts | the carry, borrow, index, divisor, shift, store8, fuel and guard checks the checker proved away; every @pre and @span checked on entry | 1.34x |
| ranges | the checks gen's own bounds, hoisted index checks and counted loops drop | 1.01x |
| depth | the call-depth count in depth-free functions and leaves; inlined guards not folded into the prologue | 1.16x |
| ra | whole-function register allocation instead of live ranges | 1.00x |
| regs | every local in its frame slot | 1.18x |
| inline | no inlining | 0.54x |
| cse | unique spans' kept loads reloaded | 1.00x (byte-identical: no such span in these binaries) |
| isel | no constant division, constant folding, folded addressing or memory operands | 1.07x |
| cold | cold blocks kept in line | 1.00x |
| **TL_OPT=1** (facts, cse) | the proof-driven part only | 1.34x |
| **TL_OPT=0** (all) | a plain compiler | 0.74x |

  Sizes are from STATE_FILES=xe builds at 2987a0bd2 (tl0c is unchanged at the bench commit). Every switch builds, and TL_OPT=0 passes xe_node (chain_same in every mode), node/val_rpc and the x86 goldens.
- **Builds.** Bundles were packed at e15becbd4: the switch commit (feat(tl0c): TL_OPT and TL_OPT_OFF ...) on top of main ae0524e70, the version string 0.1.0-tempolang+e15becbd4e00. On main it is the same change rebased. xe was packed with `STATE_FILES=xe FULL_R3=1 scripts/engine/xe_box.sh pack`, disk3 with `scripts/harness/pack.sh`, each with TL_OPT unset, 0 or 1. The in-memory import used the default full bundle and the disk3 import the default disk3 bundle.
- **Box.** One m4-metal-large (FRA, AMD EPYC 9254, 48 threads, 377 GiB), with nothing else running on it. Clock gate 4,060 MHz on cores 0-7 before and after each workload, performance governor, loopback conntrack off.
- **Load.** `scripts/storage/stage100.sh load` through scripts/verify/bench's harness (vf_run.sh, with arms for the bundles above): CPUS=0-7, MEM_CAP=24G (24 GiB), COLD=1, bloat1gf, 60 s cold phase, `--max-pending 0`, the order of arms rotated each round.
  - tip20: 150k offered, 4 txgen pipelines on 8-23,32-47.
  - public-mix: TPS=40000, one pipeline on 8-15,32-39.
  - xe ran with `TL_XE=3 TL_XE_SRC=1 TL_XE_ADM_PROC=1 TL_RPCW=8 TL_FULL_R3=1 TL_FULL_R3_W=4 TL_PAR=0 TL_WARM_BUILD=0 TL_BS_W=1 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000`, and disk3 with `TL_D3_R3_PROV=3` (the default at ae0524e70).
- **Numbers.** tx/s is load.sh's figure over its window. CPU is the node cgroup's µs per landed transaction. Each cell is the median of 3 runs, with the range in brackets.
- **Validity.** No OOM or oom_kill in any run, and anon+shmem peaked at 38-71% of memory.max (public-mix 38-59%). Every tempolang chain was replayed block by block by Rust tempo 1.19.0 (697ea978, `scripts/verify/rust_replay.sh`, RR_CHUNK=8). Every replay was all_ok: 24 chains (15 tip20, 9 public-mix), every block the runs stored.

## Measured: tip20 (bloat1gf, 150k offered)

| arm | tx/s | vs Rust | node CPU µs/tx | cores busy | block p50 ms |
|---|---|---|---|---|---|
| Rust tempo 1.19.0 | 21,352 [20,700-21,646] | 1.00x | 332.5 [328.7-343.7] | 7.1 | 289 |
| xe, default | **141,123** [141,024-141,570] | 6.61x | 41.9 [41.2-42.5] | 5.9 | 194 |
| xe, TL_OPT=1 (proof-driven codegen off) | 138,573 [138,250-139,073] | 6.49x | 44.0 [43.6-44.1] | 6.1 | 209 |
| xe, TL_OPT=0 (plain compiler) | 89,262 [88,443-89,315] | 4.18x | 64.5 [64.2-64.9] | 5.7 | 324 |
| disk3, default | **64,158** [64,099-64,259] | 3.00x | 73.2 [73.0-73.5] | 4.7 | 395 |
| disk3, TL_OPT=0 | 32,450 [32,295-32,985] | 1.52x | 130.0 [128.2-130.1] | 4.2 | 416 |

- The xe arms are offered ~147.6-148.3k tx/s: the default lands 95% of that and TL_OPT=1 93%, so the 1.8% between them is a lower bound. CPU per transaction (+5.0%) is the better measure there. TL_OPT=0 lands 60% of its offer and is node-bound.
- disk3 answers only ~69.0k (default) and ~34.6k (TL_OPT=0) of the 150k asked, so both disk3 arms are node-bound.

**Shares of the lead over Rust, log scale (tip20):**

| node | lead | engine design (TL_OPT=0 vs Rust) | conventional codegen (TL_OPT=1 vs 0) | proof-driven codegen (default vs TL_OPT=1) |
|---|---|---|---|---|
| xe, tx/s | 6.61x | 76% (4.18x) | 23% (1.55x) | 1% (1.018x) |
| xe, CPU per tx | 7.94x | 79% (5.16x) | 18% (1.47x) | 2% (1.050x) |
| disk3, tx/s | 3.00x | 38% (1.52x) | 62% (1.98x, both codegen parts together) | |
| disk3, CPU per tx | 4.54x | 62% (2.56x) | 38% (1.78x, both together) | |

## Measured: public-mix (bloat1gf, TPS=40000, one txgen pipeline)

| arm | tx/s | vs Rust | node CPU µs/tx | cores busy | block p50 ms |
|---|---|---|---|---|---|
| Rust tempo 1.19.0 | 14,579 [14,337-14,697] | 1.00x | 385.9 [383.4-389.3] | 5.6 | 287 |
| disk3, default | **17,278** [17,058-17,395] | 1.19x | 176.7 [175.3-177.5] | 3.0 | 371 |
| disk3, TL_OPT=1 (proof-driven codegen off) | 14,408 [14,366-14,575] | 0.99x | 210.1 [209.0-210.5] | 3.0 | 374 |
| disk3, TL_OPT=0 (plain compiler) | 7,584 [7,563-7,621] | 0.52x | 403.1 [399.6-403.9] | 3.0 | 379 |

- Every arm is node-bound: the RPC answered ~20.2k (Rust), 23.6k (default), 19.7k (TL_OPT=1) and 10.8k (TL_OPT=0) tx/s of the 40k asked.
- The earlier capacity row (VERIFICATION.md, e0265fd8, a different box) had Rust ahead, 11,723 vs 10,686. At this commit, on this box, disk3 leads.
- **Shares, log scale.** The 1.19x lead is +0.17. Design alone (TL_OPT=0 vs Rust) is -0.65, conventional codegen +0.64 and proof-driven codegen +0.18. Without tl0c's proofs disk3 ties Rust, and with a plain compiler it runs at half Rust's rate.


## What a Rust port could take back

- **Conventional codegen: nothing to take back.** Rust gets LLVM. The conventional optimizations above (23% of xe's tip20 lead) are ones LLVM does better than tl0c: gcc -O2 needs 4.0-4.6x fewer instructions than tl0c on xe's compute loops ([xe_codegen_gap.md](xe_codegen_gap.md)).
- **Proof-driven codegen: the one piece Rust can't take back safely.** It is 1-2% on tip20 xe but 20% on public-mix disk3. Rust gets part of it where LLVM drops a bounds check it can prove itself. Past that it needs `get_unchecked` and similar behind invariants no checker verifies.
- **Design: all of it is language-neutral.** Every piece in the inventory below can be written in Rust. The single-box tempo PRs that already port some of it were each measured alone against main, N=3 interleaved, on 8 node CPUs and 24G at tip20 150k offered. They were never stacked: the one stacked run lost its box before it gave a number.

| tempo PR | what it ports | tip20 | public-mix |
|---|---|---|---|
| [#9629](https://github.com/tempoxyz/tempo/pull/9629) | the builder skips transactions the parent already included | +4.0% (370 → 350 µs/tx) | +4.6% (noisy) |
| [#9630](https://github.com/tempoxyz/tempo/pull/9630) | persistence threshold 25 → 50 (+~2 GiB peak) | +5.0% | +6.2% |
| [#9631](https://github.com/tempoxyz/tempo/pull/9631) | prewarm reads TIP-20 payment state instead of running the EVM | +6.4% | +3.3% |
| [#9633](https://github.com/tempoxyz/tempo/pull/9633) | 8-lane AVX-512 IFMA batched ecrecover (flag, off by default) | +7.7% | +6.5% |
| [#9634](https://github.com/tempoxyz/tempo/pull/9634) with [reth#28852](https://github.com/paradigmxyz/reth/pull/28852) | the sparse trie keeps up to 12M nodes (+~1.1 GiB) | +10.1% (240 s runs) | +2.1% (4M limit) |
| [#9632](https://github.com/tempoxyz/tempo/pull/9632) | block-body checks off the proposal path | networked: +6.2% (17,294 → 18,374) | |

  Compounded with no overlap assumed, which makes it an upper bound, the five single-box PRs give 1.38x on tip20: ~29k against this box's 21,352. That is under a fifth of the way to xe in log terms. Taking back the rest needs the architecture changes the inventory sizes: intake without an EVM pass per transaction, r3-style roots, and a hot-shape builder path with the leader only ordering.

| tip20, this box | tx/s | how |
|---|---|---|
| Rust 1.19.0 | 21,352 | measured |
| + the five single-box PRs | ~29k (est., 27-30k) | compounded, never measured stacked |
| + one-pass intake and r3-style roots | ~45-60k (est.) | ~120 µs/tx left, builder-bound near 16.5 µs/tx serial |
| + xe's hot-shape path, leader only ordering | ~90-140k (est.) | xe's own design at LLVM's code quality |
| xe, plain compiler (TL_OPT=0) | 89,262 | measured: design alone, with worse codegen than Rust's |
| xe, default | 141,123 | measured |

On public-mix the same five PRs compound to ~1.25x (est.: 1.046 x 1.062 x 1.033 x 1.065 x 1.021, measured at 50k offered against 13.7-13.9k baselines), ~18.2k on this box against disk3's 17,278. That part of the lead is within PR reach.

The last two rows bracket a full port on tip20. Design alone, with a compiler worse than Rust's, already reaches 89k. A Rust port's ceiling is xe's own number or higher, since its code would be better than tl0c's.

## Where Rust's CPU goes (why it stops at ~21-24k)

The node is CPU-bound at ~332-370 µs/tx over all 8 cores ([docs/engine/reth_pipeline.md](https://github.com/tempoxyz/tempolang/blob/2987a0bd2465425be796f56051536c1414cfe4b7/docs/engine/reth_pipeline.md) §0, §4; the tempo PRs' baselines run at 358-374 µs/tx). Here is the split, measured on a Zen 5 box at 234 µs/tx total and scaled by 1.42 to the 9254 (est.):

| Rust stage | µs/tx (Zen 5, measured) | µs/tx on the 9254 (est.) | tempolang's counterpart |
|---|---|---|---|
| JSON-RPC and pool admission (decode, recovery, a full EVM validation pass per tx) | 82 | ~116 | xe front workers + admission: ~31 + 3.7 (ad30a07a profile) |
| rayon sparse-trie jobs + proof and storage workers | 38 + 37 | ~107 | r3 workers: ~4.4 |
| speculative prewarm execution | 23 | ~33 | none (keys prefetched by admission) |
| payload builder (the only serial execution) | 11.6 | ~16.5 | L: 4.61 (XP 3.84 + finalize 0.74) |
| persistence | 10.6 | ~15 | stager process, ~0.2 on L |
| rest of the block path | 22 | ~31 | consensus, broadcast and other work, under 1 each |
| **total** | **234** | **~332** | **xe: 35.6-36.3 µs/tx on 6.0 cores** |

Each transaction runs through the EVM about 2.5 times (admission, prewarm, builder), and the trie hashes 26.5 times per transaction against r3's 8. Both are design choices, not language costs.

## Inventory, piece by piece

### 1. xe's hot-path kernel over XR records (TL_XE=3), with the leader only ordering

- **What it does.** The leader (L) pops admitted record refs and runs the TIP-20 hot shape (transfer or transferWithMemo, 0x76, expiring nonce, pathUSD fee) through a native kernel over account-indexed balance columns. It never touches an EVM, a journal or raw bytes. Everything else stays off L.
- **Measured.**
  - xe 168,590 vs the in-memory full node 51,918: **3.25x**, same compiler and box (4d98b0600). That gap is design alone.
  - The kernel itself takes 84.9 / 109.5 / 157.8 ns/tx at 20k / 1M / 10M accounts.
  - L is 4.61 µs/tx (it was 5.06 at 401256e05). After the RPC store's pruning, L fell from 5.20 to 4.15 µs/tx at 7bf82568.
  - Account shards for the hot shape were rejected: P=6 gives 1.89-2.17x for 2.8-3.2x the core time.
- **Rust today.** No equivalent. Every transaction runs through evm2 with a journal. TIP-20 is a native precompile but still pays the EVM frame, gas accounting and an `EvmState` per transaction sent to the state hook.
- **Portable as design?** Yes. It is a specialization keyed on transaction shape, plus a state layout (u32 account index, balance columns).
- **Recoverable for a Rust port: 70-90% of its 3.25x (est.).** It would need a hot-shape fast path in the payload builder with its own columns, kept coherent with reth's state provider, and a serial builder near 5 µs/tx (now ~16.5). The scope limit carries over: tip20 is 99.9% hot shape, and with protocol nonces the hot path takes 0% of transactions (xe 36,925, bound by the offer).

### 2. Admission and front-worker intake (decode once into 256 B XR records, batched keccak and ecrecover)

- **What it does.** Pinned front processes parse eth_sendRawTransaction on a fixed-shape fast path. Each transaction is decoded once into a 256 B record ([docs/engine/xe_intake.md](https://github.com/tempoxyz/tempolang/blob/2987a0bd2465425be796f56051536c1414cfe4b7/docs/engine/xe_intake.md) §2.1), with four keccaks 8-way and sender recovery batched up to 256 on IFMA. Admission, in its own process, checks dedup, seen, fee and balance against resident columns. It runs no EVM pass.
- **Measured.**
  - Admission process on vs off: 79,035 → 105,257 (+33%) at 519fa95a, and 80,323 → 112,148 (+40%) in the Nov 30 cross-check.
  - Front workers cost ~31 µs/tx (ad30a07a). Of that, 24-32% is recovery and 25-33% is loopback TCP send in the kernel, already at one send per connection per loop.
- **Rust today.** Partly. Recovery is batched in tempo#9633 (+7.7% tip20, +6.5% public-mix), behind a flag that is off by default. Pool validation still runs a full EVM pass per transaction on ~20 tokio threads.
- **Portable?** Yes, entirely.
- **Recoverable: 80-100% (est.).** This is Rust's largest CPU item: ~116 → ~35 µs/tx is ~80 µs/tx saved, of which #9633 took ~28.

### 3. r3: streaming state roots (and the deferred root)

- **What it does.** Fixed workers own first nibbles and keep resident tries, including the nonce ring and hot balances. They take a stream of writes and hash the upper levels once at close ([docs/engine/r3.md](https://github.com/tempoxyz/tempolang/blob/2987a0bd2465425be796f56051536c1414cfe4b7/docs/engine/r3.md)).
- **Measured** ([docs/engine/reth_h2h.md](https://github.com/tempoxyz/tempolang/blob/2987a0bd2465425be796f56051536c1414cfe4b7/docs/engine/reth_h2h.md): same writes, same box, CPUs 0-15, tempolang 74c790e05 vs reth b7cc5f53, N=3):
  - Worker CPU: r3 3.93 µs/tx vs reth 81.47 at 10 GiB (no bloat: 3.38 vs 66.39). That is 20x, at 8 vs 26.5 hashes/tx.
  - With reth's pruning cycle: 78.5 vs 3.93 µs/tx. reth's median close-to-root is lower (8.2 ms vs 11.2) but its p90 is 43 ms.
  - In the node: letting r3's workers share L's core beats moving them off it by 3.65% (N=8 runs over 4 code-layout pads, REAL_STATE.md). eth_getProof from the workers' tries: 2.00x at one proof a second (48,106 vs 24,088).
  - The deferred root has no xe measurement (TL_XE_DEFER is not on main).
- **Rust today.** Partly. Rust already has the sparse trie concurrent with execution and kept across blocks. It lacks hash-once-at-close, keeping hot paths resident (it prunes after each persistence and re-proves them), and fixed worker ownership (~5% of its samples are scheduling). tempo#9634 with reth#28852 retains up to 12M nodes: +10.1% on tip20, +2.1% on public-mix.
- **Portable?** Yes.
- **Recoverable: ~80% of a ~100 µs/tx gap (est.).** #9634 took ~33 µs/tx of it.

### 4. disk3 storage (datadir v2, delta layers, WAL, stager, Nonce run)

- **What it does.** A resident record table sits over datadir v2: a WAL, delta layers and paced merges, all owned by a forked stager process. The Nonce precompile's run is rewritten whole and packed (TL_V2_NRUN).
- **Measured.**
  - Stager vs no stager: +6.3% cold, +10.7% warm (989bd41c).
  - NRUN at bloat75gf: disk3 warm 52,191 → 64,242; xe over disk3 warm 41,932 → 78,769 (90a9cfd, unverified at 75 GiB).
  - Store-off-L knobs: +9.0% (85,469 → 93,182), with L's faults falling 0.294 → 0.009 per transaction (bfae3922).
  - The disk tier costs xe -27.7% against xe in memory at X-M4's settings. But xe in memory is OOM-killed at 10 and 75 GiB under 24G, so disk3 is what lets xe run there at all.
  - Datadir 6.91 GB vs Rust's 27.7 GB, against Rust's 8.07x write amplification.
- **Rust today.** Has an equivalent: MDBX plus static files plus RocksDB, persisted off the critical path in batches with one fsync. On tip20 Rust reads only 416 B/tx cold and loses ~2% from 10 to 75 GiB, so it is not storage-bound. tempo#9630 (threshold 25 → 50): +5.0% tip20, +6.2% public-mix, for +1.7-2.5 GiB of memory.
- **Portable?** Yes.
- **Recoverable on tip20: 3-8% (est.).** That is persistence's ~15 µs/tx after #9630. disk3 adds roughly nothing to tempolang's tip20 lead over Rust; it is the price tempolang pays for leaving memory. On cold-heavy and public-mix loads Rust leads (13,446 vs 8,339; 10,980 vs 5,354).

### 5. Block store and finalize off the leader

- **What it does.** The block store writer runs in its own process (TL_BS_W=1). Finalize takes hashes from the XR refs instead of decoding blocks again, and the RPC store's per-block work is pruned.
- **Measured.**
  - The block store writer costs 0.36-0.38 µs/tx in its own process.
  - Finalize on L fell from 3.23 to 0.82-0.95 µs/tx. #783 alone took L down 0.4 µs/tx (-7%) with landed tx/s flat.
  - Pruning the RPC store took L down 20% for +1.4% landed (138.6-139.4k → 140.6-141.0k), because L was not the bound at 150k.
- **Rust today.** Already off path: persistence has its own thread, and the builder isn't saturated (~80-100 ms of a ~290 ms block).
- **Portable?** Yes.
- **Recoverable: ~0% (est.).** It fixes tempolang's own serial path, not something Rust pays.

### 6. Pipelined stages, seal off the leader (TL_XE=4, TL_PIPE)

- **Measured: every variant loses at the current head.**
  - TL_XE=4 158,978 vs TL_XE=3 168,590 (-5.7%, 4d98b0600), although L does less per transaction (4.51 vs 4.61 µs/tx).
  - Pipelined disk3 (TL_PIPE=1): -12.2% cold, -13.5% warm.
  - TL_PIPE_NET on 4 validators: -12 to -13%.
- **Rust today.** Already concurrent: tx and receipts roots are built on builder-roots-task as each transaction completes, and the state root runs during execution. tempo#9632 takes block-body checks off the proposal path (+6.2% networked, 17,294 → 18,374).
- **Recoverable: 0% (est.).** Nothing here is a measured win in tempolang.

### 7. Batched AVX-512 keccak and IFMA ecrecover (JIT pages)

- **What it does.** x86_jit.tl emits hand-scheduled machine code: 8-way Keccak, and 8-lane secp256k1 recovery with 52-bit limbs.
- **Measured.**
  - Recovery: 7.1-7.3 µs/sig at batch 256 in the fronts, and 5.4-5.5 in the later microbench, against 21.5-28.3 µs scalar.
  - Keccak, 532 B: 216 ns 8-way vs 752 ns single.
  - Keccak takes 0.65-0.73 µs/tx of L.
- **Rust today.** Recovery: tempo#9633 gets 7.5 µs/sig at batch 256 (libsecp256k1 33.8), the same class as tempolang's. Keccak: reth's trie-hashing thread uses scalar Keccak (reth_pipeline.md §6.4).
- **Portable?** Yes. It is machine code, not tl0c output, and Rust reaches it with intrinsics.
- **Recoverable: ~100% (est.).** Already shown for recovery.

### 8. Mempool and selection

- **Measured.**
  - TL_XE_FULL=2 (cut a block only when the queue holds a whole next block): +13.9% at 150k (105,976 → 120,693, N=3, verified).
  - Selection by ring pop: 0.015 µs/tx.
  - Mempool removal from the digest ring: finalize 1.0 → 0.84 µs/tx.
  - Pool auto-sizing: zero refusals at 100k.
- **Rust today.** tempo#9629 skips the parent's transactions: +4.0% tip20, +4.6% public-mix. Rust's pacing estimator fills about a third of each interval.
- **Portable?** Yes.
- **Recoverable: 0-5% (est.).** Cadence matters only once the serial builder binds, and Rust's is CPU-bound.

## Where the compiler doesn't matter

- **The kernel's own time.** xe_tx takes 0.085-0.16 µs of L's 4.61 µs/tx and of 35.6 µs/tx node-wide (under 0.5%), so tl0c's 3x gap inside it is ~0.1 µs/tx (est.). TL_OPT=0's +22.6 µs/tx on xe (64.5 vs 41.9) lands elsewhere: the front workers, admission, r3 and finalize are tl0c code too.
- **tl0c's code is worse, not better.** bal takes 318 instructions to C's 68 (14.3 vs 4.4 ns); probe takes 184.7 to 46.1 (19.3 vs 11.1 ns). Safety traps account for only 1-6% of that. So a Rust port would gain on the compute-bound loops (est.).
- **Syscalls.**
  - Front workers spend 25-33% under fw_send and ~5% under fw_read, at the minimum of one send and one receive per connection per loop.
  - A per-transaction HTTP request costs ~10-13 µs of kernel time.
  - L's ~15-24k clock_gettime calls per 8 s cost ~0.002 µs/tx.
- **Memory and IO bound.**
  - disk3 all-cold at 75 GiB: 4,518 tx/s, bound by device reads ([REAL_STATE.md](../REAL_STATE.md), 2bb708b, Rust-replayed).
  - 100 GiB disk mode: ~750 tx/s at ~44 KB/tx written.
  - probe's 64 MiB table misses: already near C's floor.
- **Bound by the offer or by txgen.**
  - Protocol-nonce transfers: xe 36,925, bound by the offer.
  - At 200k on one box, txgen managed 157-161k sends/s at ~180 µs per send.
  - Rust and the in-memory node took everything they were sent.
  - 400k asked delivered ~265k offered.
- **JIT'd crypto.** Recovery and Keccak are generated machine code, as section 7 describes.
- **Rust's own costs are design.**
  - EVM execution ~2.5x per transaction, a full EVM validation pass at admission, and 8 prewarm threads.
  - JSON-RPC at ~82 µs/tx, and 26.5 trie hashes per transaction.
  - evm2 even has a JIT.
