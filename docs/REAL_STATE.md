# Real-state benchmark

(Nov 28 2026: datadir v1 (Store Format 2: store/kv.tl, trie_db.tl, eng.tl, eng_layers.tl, filedisk.tl, warm.tl), the STATE_FILES=disk node over it (node/state_disk.tl, node/store_load.tl) and their drivers and tests were deleted; datadir v2 (STATE_FILES=disk2) and disk3 replaced them. What this document says about them is history.)

tempolang against Rust tempo (reth v1.19.0, `Tempo Version: 1.19.0`) on bloated
state: the same dump imported by both, then node startup and sustained txgen
load on one lone validator each.

**Nov 29 2026, 1812e072:** r3 (the state-root workers xe, the in-memory node and disk3 share) computed wrong state roots on long runs: a leaf's 8-bit block tag aliased every 256 blocks, so long-lived r3 workers missed dirty leaves. Every result below measured on a binary older than 1812e072 does not count, verified or not, until rerun on 1812e072 or later. That covers M2f (630a535a), X1 (f049e15b), X-M3a (be06ba86), the networked N3 matrix (d31c6a21) and everything before them.

**Dec 1 2026, what INVALID(mem) means:** MEM_CAP (the node cgroup's memory.max) makes the state bigger than RAM, so page cache filling memory.max is what is measured, not a fault: a row whose memory.events max count rose from file cache alone is valid. A row is INVALID(mem) only when memory.events counted an oom or an oom_kill, or the peak of anon+shmem (memory.stat, sampled every second through the run) reached 90% of memory.max. Beside gate_mhz, env and memory.events (high, max, oom, oom_kill), every row records the peaks of anon+shmem and of file cache, workingset_refault_file and pgmajfault; `xe_box.sh show` prints them and names the reason of an INVALID(mem), and `xe_box.sh rescore TAG` recomputes a saved row under this rule (rows from before the sampler say "no samples, rerun"). Rows below marked INVALID(mem) for memory.events max > 0 alone were judged by the older rule. Details: [disk_budget.md](engine/disk_budget.md), "Measurement rule".

**Nov 30 2026, what verified means:** a row is verified when Rust tempo replayed its chain block by block, every block the run finalized, with every header, root, gas and receipts check passing (scripts/engine/xe_box.sh verify runs scripts/verify/rust_replay.sh; the row has rust_import_ok=1 and rust_blocks equal to its finalized height, and xe_box.sh show prints tps=N). A chain only tempolang's own validator imported all_ok (a STATE_FILES=full bundle, or disk3's replayer) is TL_ONLY (show: tps=TL_ONLY:N). Every row below dated before Nov 30 that says verified, import-verified or all_ok was checked by tempolang's own validator only.

**Nov 30 2026, Rust cross-check ([VERIFICATION.md](VERIFICATION.md)):** Rust tempo 1.19.0 re-executed the chains behind the rows below, block by block (rust_replay.sh), and the rows were re-measured on the same boxes, interleaved, N=3. What holds and what does not:

- **Chains:** every single-box xe, in-memory and disk3 chain replayed (tip20 at every tree of the rows below, the fixed workloads, public-mix) and all 20 networked disk3 tip20 phases are valid Rust chains. Not valid: networked disk3 public-mix chains (2,500 gas too much per first zone deposit under the newer ZonePortal; the storage-credit hook did not warm 0x1060, fixed in #818). The v0 (in-memory, xe) datadir's block 0 header differs from Rust's regenesis (0x6bdace.. vs 0x93e22e..; same state), so Rust follows those chains only from the merged genesis.
- **xe 80-112k on tip20, bloat1gf, 60 s cold:** reproduces (xe 80,323; xe with the admission process 112,148 by load.sh, 115,975-120,261 by the busy window, which runs 3.4% high; full 37,010; Rust 21,122). It is a hot-path microbenchmark: 99.9% of the txs take xe's one hot shape; the same transfers with protocol nonces take it 0% (xe 36,925, offer-bound); xe never proposes a tx over 512 raw bytes, so it cannot run public-mix; the in-memory arms are OOM-killed in the warm phase at 24G (9 of 9) and cannot start on bloat10gf at 24G or 96G.
- **disk3 vs Rust:** tip20 bloat10gf 46,441 vs 20,709 (2.2x) holds; on the cold-heavy load Rust leads (cold 13,446 vs 8,339 at 24G; 20,515 vs 8,383 at bench-e2e.nu's 16 CPUs / 60G); on public-mix at capacity Rust leads (bloat1gf 11,723 vs 10,686 at 24G, 16,083 vs 11,038 at 16 CPUs / 60G; bloat10gf 10,980 vs 5,354).
- **Networked:** N3b's 2.15x reproduces on its harness (29,228 vs 13,282) but its Rust arm was untuned; against the tuned arm disk3 is 1.69x (28,949 vs 17,080), load-generator-bound. Public-mix: disk3 0.45x Rust at a matched 6k offer.
- **CPU per transaction** in rows below (node CPU over the run / (tx/s x 60 s)) includes startup and drain: over the counted window it is 45% lower on the same run (75.7 vs 109.7 us/tx). Quote load_<phase>.cpu_us_tx.

## xe in memory (tmpfs) at 300k offered on a4b26202e: the same-leader shortcut (TL_SLEAD=1) builds block N+1 while N's votes are collected on the lone validator, 229.8k against 226.2k tx/s (+1.6%), N=3 interleaved, every pair won; its chain Rust-replayed (2026-12-09)

**TL_SLEAD=1 (src-tl/node/val_glue.tl's same-leader shortcut, [streamed_verify.md](engine/streamed_verify.md)) fires on the lone xe validator: the leader builds the next block on its own unfinalized parent's post-state instead of waiting for the parent's notarize and finalize, with no consensus-rule change. Every number in this section is with the data directory on tmpfs; fdatasync on the leader is unchanged. The P lines' wait_us (the leader's wait before building) fell from 96 ms to 5.4 ms, the mean full-block interval from 133.1 ms to 129.0 ms (tmpfs) and the F lines' finalize commit from 20.7 ms to 17.5 ms (tmpfs). It was first kept off by default (+1.6% is small next to one box's run-to-run spread, though all three pairs won); since 2026-12-09 it is on by default (TL_SLEAD=0 turns it off): with it on, main at 5de86b670 ran 244,347 / 239,161 / 236,671 tx/s (tmpfs, 300k offered, VERIFY=0).**

Box c7i.metal-48xl (192 vCPU), /data a tmpfs, a bundle packed from a4b26202e (`STATE_FILES=xe xe_box.sh pack`), `xe_box.sh run` at 300k offered with the standard 300k arguments plus TL_XE_FIN_W=1 on both arms, arm s adding TL_SLEAD=1; GATE_MIN=3700, gate 3,794-3,797 MHz; VERIFY=0 on the six A/B runs, run order b1 s1 b2 s2 b3 s3 (Dec 8 22:51-23:10 PST). One more SLEAD run with VERIFY=1 (v_s1) was replayed by Rust tempo 1.19.0.

| Arm | tx/s (r1 / r2 / r3), tmpfs | Mean, tmpfs | Block p50 / p99 ms | Node CPU µs/tx (cpu_us_tx) |
|---|---|---|---|---|
| base (TL_XE_FIN_W=1) | 226,604 / 224,299 / 227,793 | 226,232 | 131 / 402 | 39.6-41.7 |
| TL_SLEAD=1 | 227,224 / 227,629 / 234,413 | **229,755** | 125-129 / 394 | 38.9-40.8 |
| TL_SLEAD=1, VERIFY=1 (v_s1) | 232,594 | - | 127 / 395 | 39.8 |

**Verification (v_s1):** rust_import_ok=1, rust_blocks 772 of 772 finalized, rust_first_bad 0 (Rust replay 3,244 s); tempolang import_ok=1 (772 blocks), import_chain_ok=1.

**Where the leader's thread goes with TL_SLEAD=1** (perf of the leader process on an SLEAD run, tmpfs, the thread about 96% busy): building (node_idle -> vg_sl_build) 74.3%; on the certificate (sx_on_cert) 19%: node_finalized / vt_fin_ovl 12.5% (sfh_file's history copy 5.8%, about 7.4 ms a block; vt_keep_tip 1.8%, mp_seen_n 1.7%, xfw_post 1.4%) and node_propose 6.5% (xin_drain -> xsa_pump -> xsa_flush -> xin_lref / xsn_bal_fill 5.1%, about 6 ms a block under TL_XE_GDRAIN; rv_store 1.4%); vote signing (vd_flush) 2.3%, about 3 ms; jb_cp_check 4%. RPC intake on the leader's thread is about 0. A TL_TRACE run (232,579 tx/s, tmpfs) gives the block's timeline: build to propose 5.2 ms, propose to notarize 6.7 + 3, the speculative build about 100, finalize to commit 16.6, commit to next build 0. So the vote round trip is now hidden; what is left to reach a block every 107.5 ms (300k at 32,260 a block) is about 21 ms a block of work on the leader's thread itself (the finalize commit, sfh_file's copy, xin_lref), which has to move off that thread or get cheaper, not overlap more.

## xe in memory (tmpfs) at 300k offered on main 6a14eddb2: 177,046 tx/s, N=3, all three chains Rust-replayed; L per stage now on every row: the 8 MiB block cap at 32,260 tx and a 171.8 ms block loop hold it (2026-12-08)

**Main 6a14eddb2 (TL_NB_XFEED, the sender workers, x3_prep5, x3_fpf, x3_bpf and the rest since 7f56acb5f) includes 177,046 tx/s at 300k offered (median of 3), against 179,280 for 7f56acb5f in the section below on the same box, a 1.2% gap inside the spread of the two sets (176,978 to 179,339). Every number in this section is with the data directory on tmpfs; fdatasync on the leader is unchanged. `xe_box.sh show` now prints L per stage for every row, read from the run's own log, so the earlier rows have it too. What holds these runs at 177k is the block's bytes: 262 of the median run's 266 blocks with transactions stop at the selection's byte budget (src-tl/xe/xe_pipe.tl stop=3: PR_CAP, 8,388,608 bytes, reth's MAX_RLP_BLOCK_SIZE, less PR_HDR_RES), at about 260 bytes a transaction 32,260 of them, and full blocks come every 171.8 ms (mean), 188k tx/s while full. Of those 171.8 ms the leader's thread spends 105.3 in node_propose (the P lines' wait_us; its stages are 2.92 µs/tx, tmpfs, the XP lines) and 41 finalizing the block before (the F lines' fin_us: st_us 24 the state's commit, rpc_us 16.5 the RPC store), 4.21 µs/tx (tmpfs) on that thread with the commit counted; the remaining ~25 ms are the vote round trips and polls between. 300k at 32,260 a block needs a block every 107.5 ms. (Corrected: this section first said L was 2.92 and the leader busy half the run; that left out the finalize commit on the same thread.) **

Box and method as the section below (c7i.metal-48xl, /data a tmpfs, Rust tempo 1.19.0, `xe_box.sh run` with the same arguments, GATE_MIN=3700), on a bundle packed from 6a14eddb2 (`STATE_FILES=xe xe_box.sh pack`), then `xe_box.sh verify` on each. These three ran after the six below, not interleaved with them.

| Tree | tx/s (r1 / r2 / r3), tmpfs | Median, tmpfs | Block p50 / p99 ms (median run) | Node CPU µs/tx (cpu_us_tx) | Blocks replayed by Rust |
|---|---|---|---|---|---|
| main 6a14eddb2 | 177,046 / 176,978 / 178,395 | **177,046** | 169 / 402 | 43.9-46.0 | 426 / 459 / 439 of 426 / 459 / 439 |

**L per stage, µs/tx, tmpfs (the stage's time on the leader's thread, summed over the blocks with transactions, over their transactions: src-tl/xe/xe_glue.tl's XP lines; wall time on that thread, not CPU time):**

| Stage | 6a14eddb2 r1 / r2 / r3 | 7f56acb5f r1 / r2 / r3 | e99be8b8c b1 / b2 / b3 |
|---|---|---|---|
| Selection (sel) | 0.048 / 0.050 / 0.050 | 0.050 / 0.049 / 0.049 | 0.050 / 0.049 / 0.049 |
| Execution with receipts and roots (exe) | 2.175 / 2.191 / 2.209 | 2.190 / 2.142 / 2.145 | 2.151 / 2.147 / 2.151 |
| of it, state root (P lines' root_us) | 0.315 / 0.317 / 0.316 | 0.317 / 0.314 / 0.313 | 0.314 / 0.316 / 0.314 |
| Seal | 0.677 / 0.670 / 0.673 | 0.682 / 0.684 / 0.680 | 0.676 / 0.674 / 0.667 |
| Finalization poll (fin) | 0.015 / 0.015 / 0.015 | 0.015 / 0.015 / 0.015 | 0.015 / 0.015 / 0.015 |
| v0 feed (feed) | 0 / 0 / 0 | 0 / 0 / 0 | 0 / 0 / 0 |
| **Total (l_us_tx)** | **2.916 / 2.926 / 2.946** | **2.938 / 2.891 / 2.888** | **2.892 / 2.885 / 2.883** |
| Finalized block's commit (F fin_us: l_fcommit) | 1.298 / 1.306 / 1.312 | 1.312 / 1.304 / 1.292 | 1.229 / 1.220 / 1.222 |
| **Leader thread with the commit (l_thread)** | **4.214 / 4.231 / 4.259** | **4.250 / 4.194 / 4.180** | **4.121 / 4.105 / 4.104** |

- **Verified:** each of the three: Rust tempo replayed every finalized block (all_ok), tempolang's validator replayed them to all_ok with mpt_mem roots against the producer's r3, and the chain served over RPC matched (chain_ok).
- **Clock:** gate 3,794-3,797 MHz, scored with GATE_MIN=3700 as below; not like for like with rows gated at 3,900.
- **Not this head:** main has since taken 30bd39d5a (finalize commits where the state is) and later commits; that head's scoreboard waits on its state_full mismatches being fixed.

## xe in memory (tmpfs) at 300k offered on a 192-vCPU box: main 7f56acb5f includes 179,280 tx/s against e99be8b8c's 180,068, N=3, all six chains Rust-replayed (2026-12-08)

**329daa256 (included hashes looked up ahead) and e69a74fa6 (futex-idle vpx/rcw, spv backoff, 256 MiB rpool) cost nothing measurable at 300k offered: main 7f56acb5f, which holds both, includes 179,280 tx/s (median of 3), and e99be8b8c (the seal helper on by default, before both) 180,068, a 0.4% gap inside the run-to-run spread. Every number in this section is with the data directory on tmpfs (/data, 220G, in memory); fdatasync on the leader is unchanged.**

Box: c7i.metal-48xl (192 vCPUs), /data a tmpfs. Rust tempo 1.19.0 at /data/storage/bin/tempo-reth. Method: `xe_box.sh run TAG BUNDLE DS=bloat1gf TPS=300000 TXGEN_PIPES=8 LOAD_ACCOUNTS=600 VERIFY=0 DURATION=45 CPUS=0-23 GATE_MIN=3700 MEM_CAP=64G COLD=1 TXGEN_CPUS=24-95,120-191 TL_XE=3 TL_XE_SRC=1 TL_FULL_R3=1 TL_PAR=0 TL_WARM_BUILD=0 TL_XE_ACCTS=262144 TL_RPCW=8 TL_RPC_HOLD=220000 TL_POOL_PENDING=240000`, then `xe_box.sh verify TAG` on each.

| Tree | tx/s (r1 / r2 / r3), tmpfs | Median, tmpfs | Block p50 / p99 ms (median run) | Node CPU µs/tx (cpu_us_tx) | Blocks replayed by Rust |
|---|---|---|---|---|---|
| main 7f56acb5f | 177,528 / 179,280 / 179,339 | **179,280** | 169 / 400 | 44.1-45.6 | 482 / 449 / 484 of 482 / 449 / 484 |
| e99be8b8c | 179,226 / 180,144 / 180,068 | **180,068** | 165 / 399 | 44.2-45.2 | 456 / 454 / 485 of 456 / 454 / 485 |

- **Verified:** for each of the six, Rust tempo replayed every finalized block (all_ok), tempolang's validator replayed the same blocks to all_ok with mpt_mem roots against the producer's r3, and the chain the node served over RPC matched (chain_ok).
- **Clock:** this box's gate reads 3,794-3,796 MHz on every row, under the default GATE_MIN of 3,900, so the rows ran and are scored with GATE_MIN=3700; `xe_box.sh show` at the default prints INVALID(clock) for them. Both trees ran on the same box at the same clock, so the comparison holds; absolute tx/s against rows gated at 3,900 is not like for like.
- **Against the target:** 179k included at 300k offered is 60% of it. cpu_us_tx is the whole node's CPU over the run, not L; no per-stage L was recorded for these runs (bench.sh's L on e69a74fa6 is 5.65 µs/tx, against the 3.3 µs/tx that 300k needs). Main has since moved to dccf96261 (admission off L in bench.sh and later commits); that tree is the next scoreboard row.

## xe bench with admission off L (TL_NB_XFEED=1, now bench.sh's default with XE_PIPE=1): 1M transactions at 221,056 tx/s against 176,343, N=3 interleaved; L 4.52 µs/tx (2026-12-08)

**bench.sh's builder used to admit on L: the mempool's add (keccak, dedupe, insert) and the v0 feed's record (raw copied, gas, valid_before) ran on the serial thread, 1.14 µs/tx, where the node has front workers and an admission process hand L ready records (src-tl/xe/xe_in.tl, xe_src_adm.tl). With TL_NB_XFEED=1 a feeder process forked before the clock does that work (drivers/node_build_xe.tl nbf_run, src-tl/xe/xe_src.tl xsv_xf_*) and L takes ready refs off a shared ring, at most FEED a block as before. Admission and selection on L fall from 1.14 to 0.044 µs/tx, and the run goes from 176,343 to 221,056 tx/s (+25.4%, median of 3). Every other stage is where it was.**

Box: c7i.metal-48xl (192 vCPUs), eu-central-1. Method: `ACCOUNTS=500000 PER=2 RR=0 SIGNERS=180 CHECK=0 XE_PIPE=1 XE=3 FULL_R3=1 TXG=1 TS0=1796000000 VALID=25 bash scripts/node-build/bench.sh` with TL_NB_XFEED=0 and =1, alternated (0 1 0 1 0 1), on main 7f56acb5f plus this change. Two CHECK=1 runs with the feeder (219,638 and 217,497 tx/s, 50 blocks) imported all_ok in the frozen checker; Rust tempo did not replay them (no tempo-reth on that box).

| TL_NB_XFEED | tx/s (r1 / r2 / r3) | Median | Blocks |
|---|---|---|---|
| 0 (L feeds itself) | 175,699 / 176,343 / 178,354 | 176,343 | 49 |
| 1 (the feeder) | 221,056 / 218,582 / 223,070 | **221,056** | 50 |

**L per stage, µs/tx (1e6 / the stage's tx_s, the median run of each arm):**

| Stage on L | TL_NB_XFEED=0 | TL_NB_XFEED=1 | 10.1 at 300k |
|---|---|---|---|
| Admission (admit_tx_s) | 0.85 | 0.0003 | 0 |
| Selection (select_tx_s) | 0.28 | 0.044 | 0.1 |
| Execution window (exec_tx_s) | 2.96 | 2.97 | 0.8 (+0.2 pre-exec, +0.1 reads) |
| State root (root_tx_s) | 0.38 | 0.36 | 0.1 |
| Seal (seal_tx_s) | 0.69 | 0.69 | 0.3 with finalize |
| Finalize (fin_tx_s) | 0.48 | 0.44 | (in seal) |
| **Total** (wall: 1e6 / tx/s) | **5.64** (5.67) | **4.50** (4.52) | **1.8** |

- **The feeder forks without L's big private mappings** (xe_x4.tl x4_fork_skip, as r3's workers and the lanes do), and the input window it reads is a shared mapping (nb_txb_new). A first version forked with them: every page L wrote after the fork was copied at its first write, and the execution window went from 2.97 to 3.48 µs/tx (195,379 tx/s, N=3).
- At 300k L must be 3.3 µs/tx or less: the execution window alone is 2.97, and seal, finalize and root are 1.49 together.

## xe bench, 1M transactions, main e69a74fa6: 176,163 tx/s, N=3, every chain Rust-replayed; L is 5.65 µs/tx against ENGINE.md 10.1's 1.8 at 300k (2026-12-08)

**Main e69a74fa6 builds m1 (500k x 2, 1M transactions, 49 blocks) at 176,163 tx/s (175,065-176,462, median of 3). The frozen checker imported every block all_ok, and Rust tempo 1.19.0 (697ea978) replayed all three chains (49/49 blocks, tip hash matching). L, the serial thread, is 5.65 µs/tx where ENGINE.md 10.1 allows 1.8 at 300k (3.3 is the ceiling at 300k). Its execution window, 2.87, is still half of L.**

Box: c7i.metal-48xl (96 physical cores, 192 vCPUs, 2 NUMA nodes, 377 GB), eu-central-1. Method: `ACCOUNTS=500000 PER=2 RR=1 SIGNERS=180 CHECK=1 XE_PIPE=1 XE=3 FULL_R3=1 TXG=1 TS0=1796000000 VALID=25 bash scripts/node-build/bench.sh`, txgen in-process, 10 s nonce-ring windows, no network, nothing else running (load under 1.5 at each start). Each chain has 49 blocks at a median of 20,000 transactions a block (the m1 rows below had 31 blocks).

| Head | tx/s (r1 / r2 / r3) | Median | Checker | Rust 1.19.0 replay | Verify µs/tx (checker) |
|---|---|---|---|---|---|
| e69a74fa6 | 175,065 / 176,163 / 176,462 | **176,163** | all_ok x3 | 49/49 all_ok x3 (295-297 s) | 14.66-15.04 |
| f0863f801 | 167,943 / 175,911 / 133,875 | 167,943 | all_ok x3 | 49/49 all_ok x3 (295-305 s) | 14.93-15.59 |

f0863f801 is three commits below e69a74fa6 (329daa256, 6ff16c2da, e69a74fa6). Its third run is a slow run: the execution window took 4.39 µs/tx against 2.88-3.04 in the other two, with every other stage unchanged. A fourth f0863f801 run, made while a test group ran on the same box, was 139,186 and is left out. None of e69a74fa6's three runs was slow; three runs do not show that slow runs are gone.

**L per stage, µs/tx (1e6 / the stage's tx_s, median of 3), against ENGINE.md 10.1's L column:**

| Stage on L | e69a74fa6 | f0863f801 | 10.1 at 300k | 10.1 at 1M |
|---|---|---|---|---|
| Admission (admit_tx_s) | 0.86 | 0.80 | 0 | 0 |
| Selection (select_tx_s) | 0.31 | 0.31 | 0.1 | 0.05 |
| Execution window (exec_tx_s) | 2.87 | 3.04 | 0.8 (+0.2 pre-exec, +0.1 reads) | 0.1 |
| State root (root_tx_s) | 0.45 | 0.47 | 0.1 | 0.02 |
| Seal (seal_tx_s) | 0.68 | 0.69 | 0.3 with finalize | 0.05 with finalize |
| Finalize (fin_tx_s) | 0.48 | 0.59 | (in seal) | (in seal) |
| **Total** | **5.65** | **5.93** | **1.8** | **0.27** |

The stages add up to the run's wall time (5.65 vs 1e6 / 176,163 = 5.68). Against the 96-core box's 6.6 (main ead408c91, below), the execution window fell from 3.55 to 2.87 and the root from 0.62 to 0.45; admission went up from 0.66 to 0.86. At 300k, L must be 3.3 µs/tx or less. The execution window, at 2.87, is almost that on its own. Admission, seal and finalize together are 2.02, where 10.1 wants 0.3.

## xe in memory at 300k offered, main 4d4be4a9e: 169,354 tx/s, TL_XE_SEALH=1 181,043, the helper on by default 184,193, N=3 each, every chain verified (2026-12-08)

**Same box, arguments and method as the section below (bloat1gf, TPS=300000, 45 s, CPUS=0-23, GATE_MIN=3700, the xe in-memory arguments). Main 4d4be4a9e includes 169,354 tx/s (169,400 / 168,753 / 169,354) and with TL_XE_SEALH=1 181,043 (180,142 / 181,043 / 181,370, +6.9%), interleaved; every helper run is above every main run. The tree that turns the helper on by default under TL_XE=3 (no flag set) includes 184,193 (181,896 / 184,606 / 184,193). Rust tempo 1.19.0 replayed all nine chains all_ok (447-483 blocks each) and tempolang's validator re-imported each all_ok. Block p50 is 178-180 ms with the helper off and 165 ms with it on, p99 about 402 ms. The xe commits between 182de36a8 and 4d4be4a9e leave this row where it was. Still not a verified 300k: the node includes about 61% of what is offered.**

## xe in memory at 300k offered on a 192-vCPU box: main 182de36a8 includes 169,501 tx/s and TL_XE_SEALH=1 181,694 (+7.2%), N=3 interleaved, all six chains Rust-replayed (2026-12-08)

**At 295k tx/s offered, main 182de36a8 at the xe in-memory arguments includes 169,501 tx/s (median of 3), and wip/w14-sealh (main plus 24cfb25e7, landed as ddc56c770, the transactions and receipts roots on the seal helper) with TL_XE_SEALH=1 includes 181,694 (+7.2%). Every sealh run is above every main run (179,932-184,397 against 167,396-170,101). Rust tempo 1.19.0 (stock) replayed all six chains block by block, 8.0-8.8M transactions each, all_ok, and tempolang's validator re-imported each one all_ok. This is not yet a verified 300k: the node includes 57-62% of what is offered and refuses the rest (send_failed 4.4-5.3M a run), with the node on 8 cores of its 24 at 45-47 us of CPU a transaction.**

Method: one c7i.metal-48xl (Xeon, 192 vCPU, 2 NUMA nodes, 377 GiB RAM, a 100 GB EBS root, no local NVMe). xe_box.sh's clock gate read 3,794-3,796 MHz on cores 0-7 in every run, under the default GATE_MIN of 3,900, so every run passed GATE_MIN=3700. xe_box.sh pack STATE_FILES=xe FULL_R3=1 at each arm's tree (main 182de36a8, and main merged with wip/w14-sealh), then xe_box.sh run with TL_XE=3 TL_XE_SRC=1 TL_FULL_R3=1 TL_PAR=0 TL_WARM_BUILD=0 TL_XE_ACCTS=262144 TL_RPCW=8 TL_RPC_HOLD=220000 TL_POOL_PENDING=240000 (the 10 GiB in-memory row's arguments, the RPC hold and pending pool doubled for 300k), plus TL_XE_SEALH=1 on the sealh arm. bloat1gf, TPS=300000, cold phase 45 s, CPUS=0-23, MEM_CAP=64G, COLD=1, txgen on the same box (TXGEN_CPUS=24-95,120-191, 8 pipes, LOAD_ACCOUNTS=600, `--max-pending 0`), VERIFY=0 and then xe_box.sh verify on each chain. Run order: s1 a2 s2 a3 s3. a1 is n300-b1, run alone just before.

- **Verify**: stock Rust 1.19.0 (697ea978) replayed every chain block by block (one block for each pipeline run, every header, tx root, sender, gas, receipts root, bloom and state root checked): accepted 434/434, 466/466, 463/463 (main) and 439/439, 427/427, 463/463 (sealh), all_ok, in 1,806-2,003 s each (about 4.4k tx/s). tempolang's validator re-imported each chain all_ok (mpt_mem roots against the producer's r3), and xe_chain_check tied every stored block to the node's chain over RPC: chain_ok 6 of 6.
- **The checker's disk**: on the EBS root, the same Rust replay ran at about 600 tx/s, with Execution and MerkleExecute each about 13 s for a 16k-transaction block and IO pressure at 80%. With `$SD/dd` and `$SD/results` on tmpfs (150G each) it ran 7x faster. A replay of 13.5M transactions (300k for 45 s) at 4.4k tx/s takes about 51 min. At 1M the checker needs RR_INCR=1 or RR_CHUNK, or several chains replayed at once (all six ran in parallel here).
- **The 44k run first**: the same run without the in-memory arguments (TL_FULL_R3=1 only) offered 48,835 and included 44,082 tx/s on 3.0 cores: txgen paced itself to what the node answered. Rust replayed its 239 blocks all_ok.
- **What the flag A/B at bench.sh showed**: TL_XE_SEALH and TL_XE_TXRH change nothing under scripts/node-build/bench.sh (m1, N=3: 150,217 / 150,270 / 133,302 main, 148,467 / 148,931 / 135,457 sealh): node_build never starts xe_pipe's helper, so the seal helper exists only on the node path measured here. Since then drivers/node_build_xe.tl starts the helper at its first proposal: on one c7i.metal-24xl (96 vCPU), bench.sh at the big row's arguments (ACCOUNTS=100000 PER=4 CHECK=1 XE_PIPE=1 XE=3 FULL_R3=1 TXG=1 TS0=1796000000 VALID=25), N=3 interleaved, main 61c6acaf5 included 171,236 / 170,342 / 170,289 tx/s and TL_XE_SEALH=1 176,353 / 178,221 / 175,625 (+3.5% median; root_tx_s 1.59M to 2.51M), all_ok every run; the flag off 171,983; TL_XE_SEALH=2 (L computes both roots as well and compares) all_ok.

| 295k offered | Included tx/s (3 runs) | Median | Blocks | Txs | send_failed | CPU / tx | Cores | Block p50 / p99 | Rust replay |
|---|---|---|---|---|---|---|---|---|---|
| main 182de36a8 | 169,501 / 170,101 / 167,396 | **169,501** | 434 / 466 / 463 | 8.01-8.11M | 5.16-5.27M | 45.6-47.1 us | 7.7-8.0 | 179-181 / 402 ms | all_ok 3/3 |
| + w14-sealh, TL_XE_SEALH=1 | 181,694 / 179,932 / 184,397 | **181,694** | 439 / 427 / 463 | 8.61-8.78M | 4.45-4.68M | 45.0-46.5 us | 8.3-8.4 | 165-168 / 401 ms | all_ok 3/3 |

## xe bench on a 96-core box: ~150k tx/s, the same cap as 48 cores, and Rust tempo replayed every chain, 1M included, N=3 (2026-12-08)

**Main ead408c91 with RR=1 (bench.sh replays the bench chain on Rust tempo): m1 (1M transactions, 31 blocks) at 150,431 tx/s (124,133-151,385) and wide (400k, 13 blocks) at 150,498 (138,827-151,053), median of 3. The frozen checker imported every block all_ok, and Rust tempo 1.19.0 (697ea978) accepted every block of all six chains up to the measured tip hash. These are the first Rust-verified xe bench rows; the rows of the section below are TL_ONLY. Twice the cores give the same ~150k as the 48-core box: L, the serial thread, is the cap, at ~6.6 µs/tx where ENGINE.md 10.1 allows 1.8 at 300k (3.3 is the ceiling at 300k).**

Box: c7i.metal-48xl (96 physical cores, 192 vCPUs, 2 NUMA nodes, 377 GB). Method: the section below's (`CHECK=1 XE_PIPE=1 XE=3 FULL_R3=1 TXG=1 TS0=1796000000 VALID=25 bash scripts/node-build/bench.sh`), with SIGNERS=180, txgen in-process, 10 s nonce-ring windows, no network. RR=1 builds a genesis whose alloc is the builder's starting state (scripts/node-build/bench_rr.py, from the checker's input), then runs scripts/verify/rust_replay.sh over the chain and requires Rust's tip hash to equal the measured tip and every block to be accepted.

| Scenario | tx/s (r1 / r2 / r3) | Blocks | Checker | Rust 1.19.0 replay | Verify µs/tx (checker) |
|---|---|---|---|---|---|
| m1 500k x 2 (1M txs), RR=1 | 124,133 / 151,385 / 150,431 | 31 | all_ok x3 | 31/31 all_ok x3, tip matches (180-188 s) | 14.57-15.32 |
| wide 200k x 2, RR=1 | 150,498 / 138,827 / 151,053 | 13 | all_ok x3 | 13/13 all_ok x3, tip matches (43 s) | 13.92-14.25 |

Without RR, main ead408c91 / 8a79f54cd, same box, all checker all_ok, verify 13.75-15.29 µs/tx:

| Scenario | Unpinned (r1 / r2 / r3) | Pinned to NUMA node 0 (taskset 0-47,96-143) |
|---|---|---|
| m1 (1M txs) | 150,000 / 152,197 / 140,017 | 151,447 / 150,998 / 148,963 |
| wide | 139,682 / 150,473 / 151,855 | 152,788 / 152,252 / 151,988 |

Pinning to one node only narrows the spread; it moves no median.

**L per stage, µs/tx (1e6 / the stage's tx_s), m1 RR runs r2 and r3 (r1, the 124k run, in parentheses), against ENGINE.md 10.1:**

| Stage on L | m1 (1M) | 10.1 at 300k |
|---|---|---|
| Admission | 0.66 (0.70) | 0 |
| Selection | 0.33 | 0.1 |
| Execution window | 3.55 (4.71) | 0.8 (+0.2 pre-exec, +0.1 reads) |
| State root | 0.62 | 0.1 |
| Seal | 0.78 (0.81) | 0.3 with finalize |
| Finalize | 0.67 (0.84) | (in seal) |
| **Total** | **~6.6** | **1.8** |

Off L, ns/tx in the x3 lanes (r2, r3): fill ~1,800, prep (sender recovery) ~1,075 (1,919 on the 48-core box before 8a79f54cd's work-stealing recovery lanes), kernel ~455, emit ~1,300, receipts ~335.

What it says: more cores buy nothing until L shrinks. 300k needs L at or under 3.3 µs/tx; the execution window (3.6-4.7) is the lever, then admission, root, seal and finalize (~2.7 together, where 10.1 wants ~0.5).

## xe bench on a 48-core box: 1M transactions at 144,045 tx/s, every block imported by the frozen checker, median of 3; the fix that ended the ~60k slow runs (2026-12-08)

**38d68eee9 plus 029f32364 (fix(crypto): keep secp256k1's IFMA table in a mapping of its own): bench.sh's xe arm (XE=3, XE_PIPE=1, FULL_R3=1) builds 1M transactions in 31 blocks at 144,045 tx/s (142,831-145,228), and the frozen checker (CHECK=1) imported every block all_ok. That is half the 300k milestone: L, the serial thread, spends 6.94 µs/tx where ENGINE.md 10.1 allows 1.8 at 300k (3.3 is the ceiling at 300k), and its execution window alone is 4.17. TL_ONLY: no Rust replay of these chains yet.**

Box: c7i.metal-24xl (48 physical cores, 96 vCPUs, Xeon Platinum 8488C, IFMA). Method: `CHECK=1 XE_PIPE=1 XE=3 FULL_R3=1 TXG=1 TS0=1796000000 VALID=25 SIGNERS=96 bash scripts/bench.sh` per scenario, txgen in-process (TXG=1), 10 s nonce-ring windows, no network. Checker caps removed in 32f60a76a (validator input buffer 256 MiB to 2 GiB, with a warning when input is cut), and wide is back to 200,000 x 2.

| Scenario | tx/s (r1 / r2 / r3) | Blocks | Checker | Verify µs/tx (sequential) |
|---|---|---|---|---|
| wide 200k x 2 | 143,973 / 150,336 / 139,427 | 13 | all_ok x3 | 13.1-13.6 |
| big 100k x 4 | 157,969 / 160,906 / 157,393 | 13 | all_ok x3 | 12.1-13.1 |
| feed 50k x 8 + 20k | 168,336 / 164,855 / 163,097 | 19 | all_ok x3 | 11.5-12.2 |
| holdout 120k x 3 + 40k | 142,288 / 145,852 / 144,320 | 12 | all_ok x3 | 12.4-13.0 |
| m1 500k x 2 (1M txs) | 142,831 / 144,045 / 145,228 | 31 | all_ok x3 | 13.9-14.3 |

These N=3 runs used the MADV_NOHUGEPAGE form of the fix; the committed MADV_RANDOM form ran wide 6 of 6 fast (139,163-153,582, all_ok).

On main 9918257a5 itself (the fix as landed, plus 0bdde6dc4 and 357dfaf6b), same box and method: wide 153,364 / 152,261 / 152,324 tx/s and m1 (1M txs, one run) 153,339, all checker all_ok, verify 13.1-13.9 µs/tx.

**L per stage, µs/tx (1e6 / the stage's tx_s, median of 3), against ENGINE.md 10.1's L column:**

| Stage on L | m1 (1M) | wide | 10.1 at 300k | 10.1 at 1M |
|---|---|---|---|---|
| Admission (admit_tx_s) | 0.61 | 0.48 | 0 | 0 |
| Selection (select_tx_s) | 0.26 | 0.28 | 0.1 | 0.05 |
| Execution window (exec_tx_s) | 4.17 | 4.16 | 0.8 (+0.2 pre-exec, +0.1 reads) | 0.1 |
| State root (root_tx_s) | 0.55 | 0.68 | 0.1 | 0.02 |
| Seal (seal_tx_s) | 0.71 | 0.69 | 0.3 with finalize | 0.05 with finalize |
| Finalize (fin_tx_s) | 0.63 | 0.64 | (in seal) | (in seal) |
| **Total** | **6.94** | **6.95** | **1.8** | **0.27** |

The stages add up to the run's wall time (6.93 vs 1e6 / 144,045 = 6.94). Off L, per transaction in the x3 lanes (m1 medians): fill 2,616 ns, prep (sender recovery) 1,919, kernel 419, emit 1,107, receipts 302. Verify on the checker is 13.9-14.3 µs/tx sequential against 10.1's 3 at 300k.

What it says: the next 2x is L's execution window (4.17 of 6.94); admission, root, seal and finalize together are another 2.5 that 10.1 wants near 0.5.

**The slow runs (58-75k tx/s, 6 of 15 before the fix) and the fix.** secp256k1's IFMA JIT maps a 512 KiB table (kv, crypto/secp256k1_jit.tl kv_build). The kernel sometimes merged that mapping with a neighbouring ~16 GiB private arena. store/fork_skip.tl advises every private mapping of 16 MiB or more MADV_DONTFORK around xe's lane fork (xrp_start), so the merged mapping, kv included, was absent in the forked x3_prep workers, which faulted in ecv_sqrt on their first store into kv. xq_run then turned the lanes off for the run and L recovered senders alone: ~60k. The fix advises kv MADV_RANDOM, a flag no other mapping carries, so it is never merged; it changes no byte. Before, on 38d68eee9 alone: 6 of 15 runs slow (58,339-74,515), in every scenario. After: 15 of 15 (NOHUGEPAGE form) and 6 of 6 wide (RANDOM form) fast, no worker faults.

Next: the two-box xe_box.sh 300k verify with Rust replay, and L's execution window.

## xe over disk3 at 75 GiB: D1's row of record at main 6bc954513 (the f2ca580c5 revert), 114,917 tx/s Rust-replayed, 7.0% over 34f94552e; and 5301c3cbe 1.3% under it on the same box (2026-12-03)

**Main 6bc954513 (revert: feat(node): block store fdatasync on its writer behind TL_BS_ASYNC) at its defaults includes 114,917 tx/s at 75 GiB (150k offered, median of 3), and Rust tempo 1.19.0 + rr_patch replayed all three chains block by block. That is 7.0% over 34f94552e's 107,373 and at or above cd2962040's spread (112,891-113,601): the revert takes back f2ca580c5's cost. A second set on another box, interleaved with 5301c3cbe (feat(lean,tl0c): real-code & multi-opt differential fuzzing and fixes for D3, D5, D6 (#1163)), puts 6bc954513 at 114,652 (114,210-115,796) and 5301c3cbe at 113,181 (112,126-114,136), 1.3% under (all six Rust-replayed), with all three 5301c3cbe runs below 6bc954513's slowest. So 6bc954513's row is not 5301c3cbe's.**

Boxes: first set bench pyramid-prd-d1rb-d271 and replay pyramid-prd-d1rr-4bd2; second set bench pyramid-prd-d1rb-5c0f and replay pyramid-prd-d1rr-18e5; all m4-metal-large in AMS (EPYC 9254). Clock gate 4,060-4,061 MHz on cores 0-7 before every run.
Method: the D1 rows'. xe_box.sh d3run, plain bloat75gf, defaults, TL_XE_SRC=1, TL_XE_D3P2 unset, 150k offered, CPUS=0-7, MEM_CAP=24G, COLD=1, cold phase 30 s, TXGEN_CPUS=8-23,32-47, 4 pipes, VERIFY=0. First set: harness and node at 6bc954513, one bundle (sha bc339e11). Second set: harness at 5301c3cbe (its scripts differ from 6bc954513's only in lean-diff.sh), one bundle per commit, run order o1 n1 n2 o2 o3 n3.

First set, 6bc954513:

| run | Included tx/s | Blocks | CPU / tx | Block p50 / p99 | Blocks Rust replayed |
|---|---|---|---|---|---|
| rec1 | 114,917.4 | 136 | 50.61 us | 241 / 434 ms | 1..230 all_ok (3,699,996 txs) |
| rec2 | 115,058.0 | 134 | 50.79 us | 244 / 466 ms | 1..228 all_ok (3,680,590 txs) |
| rec3 | 112,387.8 | 131 | 51.83 us | 247 / 668 ms | 1..225 all_ok (3,597,309 txs) |

Second set, same box, interleaved:

| run | Commit | Included tx/s | Blocks | CPU / tx | Block p50 / p99 | Blocks Rust replayed |
|---|---|---|---|---|---|---|
| o1 | 6bc954513 | 114,209.5 | 134 | 50.97 us | 241 / 489 ms | 1..227 all_ok (3,675,032 txs) |
| o2 | 6bc954513 | 114,652.1 | 134 | 51.50 us | 241 / 700 ms | 1..227 all_ok (3,680,905 txs) |
| o3 | 6bc954513 | 115,796.1 | 134 | 50.41 us | 241 / 683 ms | 1..227 all_ok (3,695,284 txs) |
| n1 | 5301c3cbe | 114,135.8 | 133 | 51.41 us | 242 / 662 ms | 1..226 all_ok (3,663,760 txs) |
| n2 | 5301c3cbe | 113,180.9 | 133 | 51.57 us | 244 / 671 ms | 1..226 all_ok (3,647,593 txs) |
| n3 | 5301c3cbe | 112,125.6 | 132 | 52.06 us | 245 / 696 ms | 1..225 all_ok (3,615,043 txs) |

- **Verify**: on each replay box, stock Rust 1.19.0 imported bloat75gf and check-base passed (base_trie_ok=root). Rust 1.19.0 (697ea978) + rr_patch 1a29b37a9babbef6 (RR_INCR=1) replayed every block each run finalized, chain_ok on each. 9 of 9 all_ok: first set 3.60-3.70M txs, second set 3.62-3.70M txs.
- **Memory**, each run: memory.events high / max / oom / oom_kill 0 / 0 / 0 / 0, workingset refaults 0. First set: cgroup peak 21.00-21.40 of 24.00 GiB, anon+shmem peak 13.86 / 13.27 / 13.86 GiB (57.8 / 55.3 / 57.8% of memory.max), file peak 13.41-13.52 GiB. Second set: cgroup peak 21.28-21.35 GiB, anon+shmem peak 13.62-13.77 GiB (56.7-57.4%). Valid, not cap-bound.
- **5301c3cbe against 6bc954513**: CPU per tx 51.4-52.1 us against 50.4-51.5 us, block p50 242-245 ms against 241 ms, one or two fewer blocks per run. Why #1163 costs is not measured.

## xe over disk3 at 75 GiB: the funded 5-minute row at main d8eb79a38 (fund5m, bloat75gf-rich), 143,633 tx/s, Rust-replayed 1,477 of 1,477 (2026-12-03)

**Main d8eb79a38 at its defaults holds 143,632.7 tx/s over a funded 300 s phase on bloat75gf-rich (150k offered, one run; 144,521.0 over the active window), and Rust tempo 1.19.0 + rr_patch replayed every finalized block all_ok. Rows measured with harness d8eb79a38 up to, but not including, 6875a7f2f read ~8% low; rows before and after are comparable. This row's tx/s comes from load_sum's --follow record, which d8eb79a38 added, so the whole phase was counted.**

- **Run**: fund5m, the storage harness's load round (group fund5m, tempolang@disk3) at main d8eb79a38 (fix(storage): refuse load phases the senders cannot fund, and keep a long phase's blocks), defaults, 150k offered, cold phase 300 s, bloat75gf-rich (dump sha256 fb380990..., BLOAT_BALANCE=1099511627775, so every sender stays funded for the phase), memory.max 24 GiB.
- **Result** (load_sum, WORKLOAD=cold): 1,366 blocks in the window, 0 missing, 43,415,432 txs over 302.3 s, 143,632.7 tx/s; block p50 / p99 206 / 398 ms; CPU 45.81 us/tx (6.58 cores); device writes 1,500 B/tx, 2.2% busy.
- **Verify**: Rust 1.19.0 (697ea978) + rr_patch 1a29b37a9babbef6, base rr-1cd1dc372c0e31db-bloat75gf-rich (base_trie_ok=root), replayed blocks 1..1,477 all_ok (43,415,432 txs), tip 0xfcf1d390a2a7f4af2dd8369bba251adccd5ceae0ed15fb800166888405ee2b70, equal to the node's finalized tip. The RPC ring had evicted blocks 0..3 by the end, so the finalized height and hash were taken from the node log.
- **Memory**: not recorded. The run's results hold memory.max (24 GiB) but no memory.events or anon+shmem peak, so under the memory rule it is unscored for memory.

## xe over disk3 at 75 GiB: D1's row of record at main 34f94552e, 107,373 tx/s Rust-replayed, 4.5% under 380f075b5; the drop bisected to f2ca580c5 (2026-12-03)

**Main 34f94552e at its defaults includes 107,373 tx/s at 75 GiB (150k offered, median of 3), and Rust tempo 1.19.0 + rr_patch replayed all three chains block by block. That is 4.5% under 380f075b5's 112,375.9, outside its spread (112,276-114,087), with CPU per tx at 52.6-53.9 µs against 50.8-52.1 µs. A same-box bisect puts the drop on f2ca580c5 (feat(node): block store fdatasync on its writer behind TL_BS_ASYNC), which costs 5.8% against its parent cd2962040 with TL_BS_ASYNC unset: f2ca580c5 explains the gap. Its off path is to cost nothing, shown by an A/B against cd2962040, or f2ca580c5 is reverted. Why it costs is not yet known.**

Boxes: bench pyramid-prd-d1rm-9672 and replay pyramid-prd-d1rr-cd66, both m4-metal-large in AMS (EPYC 9254). Clock gate 4,060-4,061 MHz on cores 0-7 before every run.
Method: the D1 rows'. Harness and node both at 34f94552e (after 6875a7f2f, so not in the d8eb79a38 window). xe_box.sh d3run, plain bloat75gf, one bundle at 34f94552e, defaults, TL_XE_SRC=1, 150k offered, CPUS=0-7, MEM_CAP=24G, COLD=1, cold phase 30 s, TXGEN_CPUS=8-23,32-47, 4 pipes, VERIFY=0.

| run | Included tx/s | Offered tx/s | CPU / tx | Block p50 / p99 | Blocks Rust replayed |
|---|---|---|---|---|---|
| rec1 | 107,235.3 | 142,119 | 53.20 us | 259 / 669 ms | 1..221 all_ok |
| rec2 | **107,373.3** | 143,431 | 53.86 us | 259 / 586 ms | 1..220 all_ok |
| rec3 | 108,388.6 | 144,056 | 52.57 us | 256 / 688 ms | 1..222 all_ok |

- **Verify**: on the replay box, stock Rust 1.19.0 imported bloat75gf and check-base passed (base_trie_ok=root). Rust 1.19.0 (697ea978) + rr_patch 1a29b37a9babbef6 (RR_INCR=1) replayed every block each run finalized: 3 of 3 all_ok (3.48-3.50M txs).
- **Memory**, each run: memory.events high / max / oom / oom_kill 0 / 0 / 0 / 0. Cgroup peak 21.17-21.22 of 24.00 GiB, anon+shmem peak 13.74 / 13.68 / 13.58 GiB (57.3 / 57.0 / 56.6% of memory.max), file peak 13.31-13.34 GiB, workingset refaults 0. Valid, not cap-bound.
- **Same-box A/B** on the bench box (unverified): 380f075b5 111,434 / 117,623 against 34f94552e 106,388 / 106,353. The gap reproduces on one box.
- **Bisect** (unverified, same box and settings, one bundle per commit, memory 0 / 0 / 0 / 0 in every run). Scan, N=1, commits between 380f075b5 and 34f94552e: 8611da5 113,343; 2125fbb 112,388; 9f647d7 112,858; 6d3a4e9 112,903; 11adb45 111,452; 27db267 113,684; 9433800 114,285; aa0db99 113,254; e9f693f 110,933; 51dcb4c 114,301; **f2ca580 104,041**; 37e3852 104,681; 6cdaf8b 106,440; 380f075b5 control 112,724. Inside the step: fd84584a7 113,244, cd2962040 115,792.
- **The culprit, N=3 interleaved**: cd2962040 113,027 / 113,601 / 112,891 (median 113,027, block p50 243-246 ms, CPU 50.8-51.9 us/tx) against f2ca580c5 106,534 / 106,511 / 104,255 (median 106,511, p50 260-265 ms, CPU 53.5-54.5 us/tx): -5.8%. Two more pairs: 113,163 against 103,899 and 112,976 against 105,376. cd2962040 is f2ca580c5's only parent.
- **What changes**: CPU per tx +5.6% (51.6 to 54.5 us), block p50 243 to 265 ms, transactions per block unchanged (~27k), txgen send_failed 0.60M to 0.89M (the node refuses more at the same offer), disk writes scale with tx/s. With TL_BS_ASYNC unset, everything f2ca580c5 adds runs once per block, not per transaction (bs_await in d3_fin_stage, d3s_fin and d3x_apply; bs_cover in vg_commit; bs_acked in ppc_keep; ppc_empty; vg_bsa_kv; the writer loop bs_wloop reading RQH, RQS and END each pass). In perf, bs_wloop goes from 0.26% to 0.51% of samples, too small for 5.6%. A code-layout shift or a per-pass cost in the writer loop are open; symbolized profiles are owed.

## xe over disk3 at 75 GiB, phase 2 with the early stream: TL_XE_P2H=1 against off, N=3 interleaved, at 2e7bafba8 (2026-12-03): cap-bound, 1 GiB verify chains Rust-replayed

**harness d8eb79a38..6875a7f2f^: absolute tx/s ~8% low, A/B deltas within the run still valid** (recorded harness: cd2962040, the base of 2e7bafba8).

**With TL_XE_D3P2=1 TL_XE_P2S=1, TL_XE_P2H=1 (r3's workers run a hash-ahead pass after each early batch) cuts the leader's root wait p2_rt from 0.871 to 0.715 µs/tx (medians, -18%) and x3_root from 1.374 to 1.220 µs/tx (-11%). The early stream on L (p2_st) rises 0.843 -> 0.902 µs/tx, the cost of publishing the pass records. Included tx/s is 69,627 against 68,773 cold (+1.2%) and 77,452 against 76,968 warm (+0.6%): every P2H run is above every off run in both phases. Every run is cap-bound (memory.max reached, 0 OOM kills).**

The change: the TL_XE_P2H commit (2e7bafba8 on the box: cd2962040 plus the switch). One bundle (mio_ab.sh build, kind xd) for both arms; only TL_XE_P2H differs. One m4-metal-large in AMS (pyramid-prd-p2h-ab-4bc0, server sv_dYjv5rE8wNqp7, EPYC 9254), clock gate 4,059-4,061 MHz on cores 0-7 before every run, all six runs valid.
scripts/engine/mio_ab.sh all with VERIFY_AFTER=1, both arms TL_XE=3 TL_XE_SRC=1 TL_FULL_R3=1 TL_PAR=0 TL_WARM_BUILD=0 TL_XE_ACCTS=262144 TL_RPCW=8 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000 TL_D3_STX=1 TL_X3_HKR=1 TL_D3_R3_PROV=3 TL_XE_D3P2=1 TL_XE_P2S=1, NDB at its default, plain bloat75gf, 150k offered, CPUS=0-7, MEM_CAP=24G, phases cold and warm of 90 s, N=3 rotated (off p2h, p2h off, off p2h).

- **Verify**: each arm ran 30 s on bloat1gf, and Rust 1.19.0 + rr_patch replayed that chain on the same box: off 181/181 blocks, p2h 181/181, first_bad 0, chain_ok 1 for both. The 75 GiB chains were not replayed.
- **Memory** (per run, off / p2h): memory.events max 5,730-5,919 / 5,740-6,070, high 0 / 0, OOM kills 0 / 0; anon+shmem peak 19.4-19.6 / 19.5-19.6 GiB. Cap-bound: memory.max was reached in every run of both arms.
- **Leader per tx** (XP lines, blocks with at least 1,000 transactions; off / p2h): exe 9.95-10.03 / 9.82-9.89 µs, x3_root 1.353-1.384 / 1.215-1.232, p2_rt 0.848-0.878 / 0.710-0.725, p2_st 0.837-0.854 / 0.899-0.906, x3_rfill 1.564-1.584 / 1.543-1.569.
- The close still waits on the branches above r3's hash-ahead depth (R3_AHK 4) and the close's own entries (the last part batch and the general tier's emit).
- Kept off by default. TL_XE_P2H only matters with TL_XE_P2S on.

| 150k offered | Cold tx/s (3 runs) | Cold median | Warm median | CPU / tx (cold) | Leader p2_rt | Chain import |
|---|---|---|---|---|---|---|
| **P2H=1** | 69,423.5 / 69,955.4 / 69,627.3 | **69,627** | 77,452 | 68.8-70.5 us | 0.715 µs/tx | 1 GiB verify chain Rust all_ok |
| P2H=0 | 68,757.8 / 69,266.8 / 68,772.6 | **68,773** | 76,968 | 68.7-71.4 us | 0.871 µs/tx | 1 GiB verify chain Rust all_ok |

## xe over disk3 at 75 GiB: NDB's 5-minute set at wip branch 0ed5c8296, all three chains Rust-replayed, tx/s from the block store (2026-12-03)

**At wip branch 0ed5c8296 (main 09d0eaf96 + the NDB commit), not main, TL_D3_NDB=1 holds 146,477 tx/s (median of 3, 150k offered, 300 s, bloat75gf-rich), and Rust tempo 1.19.0 + rr_patch replayed all three chains all_ok, every block with a transaction. Every minute after the first is 147k or more. This is the 5-minute evidence for the NDB default already on main (e1c36c251), not a row of record for current main. There is no off arm at this commit, so it is not a met flip bar.**

- **Commit**: 0ed5c8296 (origin wip/ndb-rb) is main 09d0eaf96 plus one commit, the NDB code. That commit landed as c15d34fbe with two more fixes: the NDB root worker's relay resets r3's read-ahead under TL_D3_R3_PF=1, and r3 reveal hints skip the external owner's storage. e1c36c251 then turned TL_D3_NDB on by default. git diff --stat 0ed5c8296 e1c36c251 -- src-tl scripts: 426 files, +24,762 / -7,203 (main is 151 commits ahead). List them with git diff --name-only 0ed5c8296 e1c36c251 -- src-tl scripts.
- **Runs**: xe_box.sh d3run, one bundle at 0ed5c8296 (elf c74396eb41f8f880), TL_D3_NDB=1 TL_XE_SRC=1, defaults otherwise, 150k offered, CPUS=0-7, MEM_CAP=24G, COLD=1, cold phase 300 s, TXGEN_CPUS=8-23,32-47, 4 pipes, VERIFY=0, bloat75gf-rich (dump sha256 fb380990..., BLOAT_BALANCE=1099511627775). m4-metal-large boxes in AMS: ndb1-long on pyramid-prd-d1nt-0a85 (clock gate 4,061 MHz), ndb1-long2 and ndb1-long3 on pyramid-prd-d1qt-db69 (the gate passed; its MHz was not kept).
- **tx/s**: read from each run's block store (journal.blocks) with scripts/storage/load_qrpc.py's build, over load_sum's window (WORKLOAD=cold: from the first block with a transaction, the first 5 dropped, trailing empty blocks dropped). The store holds every block, so the summary ring cut no run short. Per minute: the transactions of the blocks whose timestamps fall in that minute of the window.

| run | blocks (tip) | txs in window | span | tx/s | min 1 | min 2 | min 3 | min 4 | min 5 | block p50 / p99 |
|---|---|---|---|---|---|---|---|---|---|---|
| ndb1-long | 1,454 (1,454) | 43,701,366 | 298.3 s | 146,477 | 139,183 | 148,240 | 148,396 | 148,300 | 148,444 (58.3 s) | 210 / 328 ms |
| ndb1-long2 | 1,453 (1,453) | 43,647,312 | 297.9 s | 146,522 | 138,208 | 148,933 | 148,395 | 148,395 | 148,730 (57.9 s) | 200 / 332 ms |
| ndb1-long3 | 1,454 (1,454) | 43,665,066 | 298.4 s | 146,336 | 138,503 | 148,262 | 147,850 | 148,781 | 148,310 (58.4 s) | 202 / 334 ms |
| **median** | | | | **146,477** | | | | | | |

- **Verify**: Rust 1.19.0 (697ea978) + rr_patch 1a29b37a9babbef6, built on dev-georgios, base rr-1cd1dc372c0e31db-bloat75gf-rich (base_trie_ok=root), replayed each chain block by block: ndb1-long 1,454/1,454, ndb1-long2 1,452/1,452, ndb1-long3 1,454/1,454, all all_ok, each tip equal to its manifest's. long2's store holds one block more than its manifest (1,453, hash 0x564a4861...): it has no transactions (the store's 43,663,024 txs equal the replay's) and lies outside the window, so it is not replayed. Store tips: long 0xb600f4b5..., long3 0x175a7bac..., the replayed tips.
- **Memory** (cap rule of 2026-12-03: a run that reaches memory.max with no OOM kill is valid for an A/B and is labelled cap-bound): ndb1-long is **cap-bound**: memory.events high / max / oom / oom_kill 0 / 14,781 / 0 / 0, cgroup peak 24.00 of 24.00 GiB, anon+shmem peak 18.32 GiB (76.4% of memory.max), file cache peak 16.20 GiB, workingset_refault_file 413,879 (xe_box.sh rescore ndb1-long: VALID). ndb1-long2 and ndb1-long3: not recorded. Their rows hold no memory fields (xe_box.sh show printed none) and their box is destroyed, so whether they were cap-bound is not known. They ran the same load as ndb1-long.
- **Chains**: ndb1-long.store is kept on D1's working host and long2 and long3 on the replay host until this section is on main; the R2 copies were removed.
- **Off arm**: none at this commit (no 300 s TL_D3_NDB=0 run exists at 0ed5c8296; its NDB=0 runs are 30 s on plain bloat75gf), so whether on leads off every minute is not measured. The 5-minute run at main d08cd2c0c (NDB not in it) cliffs at block ~526 (the 9c819d720 section). That is a different commit, not an A/B.

## xe over disk3 at 75 GiB: D1's row of record at main 380f075b5 with TL_D3_NDB on by default (e1c36c251) against TL_D3_NDB=0, N=3, Rust-replayed (2026-12-02)

**Main 380f075b5 at its defaults (TL_D3_NDB on, the PF knobs unset) includes 112,376 tx/s at 75 GiB (150k offered, median of 3) against 104,427 with TL_D3_NDB=0 (+7.6%), and Rust tempo 1.19.0 + rr_patch replayed all six chains block by block. Every NDB run is above every NDB=0 run (112,276-114,087 against 104,344-104,905). CPU per tx is 50.8-52.1 µs against 60.3-61.7 µs (-9.5 µs). The previous row of record, 104,106 at c15d34fbe, is within 0.3% of the NDB=0 arm; the 109,745 off arm of the phase-2 section below (8e2178a17) was not replayed.**

Boxes: bench pyramid-prd-d1ut-9a2c and replay pyramid-prd-d1ur-b5b0, both m4-metal-large in AMS (EPYC 9254). Clock gate 4,060-4,061 MHz on cores 0-7 before every run.
Method: the D1 rows'. xe_box.sh d3run, plain bloat75gf, one bundle at 380f075b5 for both arms, only TL_D3_NDB differs, 150k offered, CPUS=0-7, MEM_CAP=24G, COLD=1, cold phase 30 s.

| 150k offered | Included tx/s (3 runs) | Median | CPU / tx | Block p99 | Blocks Rust replayed, each run |
|---|---|---|---|---|---|
| **defaults (NDB on)** | 112,276.4 / 112,375.9 / 114,087.2 | **112,375.9** | 50.8-52.1 us | 619-689 ms | blocks 1..225, 1..225, 1..227 all_ok |
| TL_D3_NDB=0 | 104,344.3 / 104,426.6 / 104,905.2 | **104,426.6** | 60.3-61.7 us | 492-723 ms | blocks 1..218, 1..219, 1..219 all_ok |

- **Verify**: Rust 1.19.0 (697ea978) + rr_patch 1a29b37a9babbef6 (RR_INCR=1) replayed every block each run finalized, on the replay box: 6 of 6 accepted.
- **Memory**: not recorded for these six runs. Their memory.events counts and anon+shmem peaks were not copied off the bench box before it was destroyed, so whether any was cap-bound is not known. The same method's nine 30 s runs at c15d34fbe on plain bloat75gf (defaults, and TL_D3_NDB=0 and =1 with TL_D3_R3_PF=1) did not reach memory.max: memory.events high / max / oom / oom_kill 0 / 0 / 0 / 0, cgroup peak 21.68-23.93 of 24.00 GiB, anon+shmem peak 13.65-14.12 GiB (56.9-58.8%). The re-measure at the landed head records these fields.
- Kept on by default. The NDB=1 30 s figures in the NDB 5-minute gate section below (0ed5c8296, unverified) are consistent with this row.

## xe over disk3 at 75 GiB: phase 2's early stream (TL_XE_P2S=1) against off, both with TL_XE_D3P2=1, N=3 interleaved, at e9f693f6 (2026-12-02): stays off with phase 2, Rust-replayed

**harness d8eb79a38..6875a7f2f^: absolute tx/s ~8% low, A/B deltas within the run still valid** (recorded harness: e9f693f6).

**With phase 2 on (TL_XE_D3P2=1), TL_XE_P2S=1 includes 57,547 tx/s at 75 GiB (150k offered, median of 3) against 54,366 with it off (+5.9%), and Rust tempo 1.19.0 + rr_patch replayed all six chains block by block. Every P2S run is above every off run (57,182-57,729 against 53,816-54,676). The state root on L (x3_root_us) goes from 4.42-4.58 to 2.36-2.45 µs/tx, because L waits less for the root (p2_rt_us 2.87-3.07 -> 1.82-1.90) and the close stage's write-fill and cross-check (p2_wf_us 0.57-0.58, p2_xc_us 0.44-0.48) go to 0. The early stream costs 0.97-1.01 µs/tx on L at 3.60-3.61 streams per tx. Phase 2 is off by default, so this changes nothing on the default path: P2S stays off as part of the phase-2 stack.**
e9f693f6 (TL_XE_P2S, off by default): one bundle (xe_box.sh pack, STATE_FILES=xe XE_COLD=disk3 FULL_R3=1) for both arms; only TL_XE_P2S differs. One m4-metal-large in FRA
(xe_box.sh's clock gate 4,060 MHz on cores 0-7). xe_box.sh d3run each run, VERIFY=0, both arms TL_XE_SRC=1 TL_XE_D3P2=1, plain bloat75gf, 150k offered,
CPUS=0-7, MEM_CAP=24G, COLD=1, cold phase 30 s, TXGEN_CPUS=8-23,32-47, 4 pipes, N=3 alternating (on off on off on off).

- **Verify**: the six chains went to a second box with the bloat75gf base (rr75_twobox.sh), and Rust 1.19.0 (697ea978) + rr_patch 1a29b37a9babbef6
  replayed each one: on 190/190, 187/187, 189/189 blocks; off 191/191, 189/189, 190/190; all_ok, first_bad 0, base_trie_ok=root.
- **Where the gain goes** (XP lines, per tx): exe 13.06-13.24 against 14.04-14.16 µs; xp_total 13.42-13.61 against 14.40-14.53; free (p2_free_us) 0.13-0.14 against 0.09.
  The early stream moves work off the root wait and onto L itself, so the next step is running it off L.
- The off arm (54,366) matches the phase-2 section below (54,900 at 8e2178a17, another box and commit, not an A/B).
- Next: measure P2S with W8's TL_XE_D3P2_NM, the phase-2 stack together against phase 2 off.

| 150k offered | Included tx/s (3 runs) | Median | Block p50 / p99 | CPU / tx | Cores | Blocks | Chain import |
|---|---|---|---|---|---|---|---|
| **75 GiB D3P2=1 P2S=1** | 57,182 / 57,547 / 57,729 | **57,547** | 412-416 / 539-1038 ms | 77.9-80.5 us | 4.5-4.6 | 92-93 | Rust all_ok (3/3) |
| 75 GiB D3P2=1 P2S=0 | 53,816 / 54,366 / 54,676 | **54,366** | 405-408 / 848-1067 ms | 80.6-82.1 us | 4.4 | 93 | Rust all_ok (3/3) |

## xe over disk3 at 75 GiB: phase 2 (TL_XE_D3P2=1) against off, N=3 interleaved, at main 8e2178a17 (2026-12-02): stays off; the 75 GiB chains UNVERIFIED, the 1 GiB verify chains Rust-replayed

**With TL_XE_D3P2=1, xe over disk3 includes 54,900 tx/s at 75 GiB (150k offered, median of 3) against 109,745 with it off (0.50x). Every phase-2 run is below every off run (54,519-55,311 against 108,209-110,446). L's exe goes from 6.45 to 13.93 µs/tx: the ring fill (x3_rfill_us) rises 2.40 -> 7.03 and the state root on L (x3_root_us) 1.70 -> 4.49. Phase 2 makes 3.01 xe tier fills (xg_fill) per tx at 1.37 µs each (4.12 µs/tx), almost all answered by the tier: 0.018 per tx go to the region (xg_fres) and 0.002 per tx to the store (d3_store). Batched fills (xg_fbat) stop growing after the first blocks (0.008 per tx).**
main 8e2178a17 (contains d5fb330e5): one bundle (mio_ab.sh build, kind xd: STATE_FILES=xe XE_COLD=disk3) for both arms; only TL_XE_D3P2 differs. One m4-metal-large in AMS
(FRA2 had no stock; EPYC 9254, xe_box.sh's clock gate 4,059-4,060 MHz on cores 0-7 before every run, all valid). scripts/engine/mio_ab.sh all
(xe_box.sh d3run each run, VERIFY=0), both arms TL_XE=3 TL_XE_SRC=1 TL_FULL_R3=1 TL_PAR=0 TL_WARM_BUILD=0 TL_XE_ACCTS=262144 TL_RPCW=8
TL_RPC_HOLD=110000 TL_POOL_PENDING=120000 TL_D3_STX=1 TL_X3_HKR=1, TL_D3_NDB at main's default, plain bloat75gf, 150k offered, CPUS=0-7, MEM_CAP=24G, cold phase 30 s, N=3 rotated
(off p2 p2 off off p2), every run on a fresh copy of one datadir v2 import.

- **Verify**: the 75 GiB chains were not replayed. Each arm instead ran 30 s on bloat1gf and Rust 1.19.0 (697ea978) + rr_patch replayed that
  chain on the same box (mio_ab.sh verify): off 236/236 blocks, p2 193/193, first_bad 0, chain_ok 1 for both.
- **Memory**: mio_sum.py's peak was 21.9-22.0 GiB (off) and 19.8 GiB (p2) of the 24 GiB cap.
- **Where phase 2's cost goes** (XP lines, blocks with at least 1,000 transactions, per tx): exe 13.77-13.98 against 6.39-6.47 µs.
  x3_rfill_us 6.96-7.04 against 2.37-2.41 (+4.6), consistent with the tier fills' 4.05-4.17 µs/tx (xg_fill_us). x3_root_us 4.42-4.57 against 1.69-1.75 (+2.8).
  seal_us 0.32 against 0.48. Nearly every read is answered by the tier, so the cost is the fill path itself, not the store.
  Batching (W13's xg_fill_many, d3pf_block) covers only the first blocks.
- Against the pre-batching run at 260b68e9b (26,777 against 97,791, another box and commit, not an A/B): the gap narrowed from 0.27x to 0.50x.

| 150k offered | Included tx/s (3 runs) | Median | Block p50 / p99 | CPU / tx | Cores | Blocks | Chain import |
|---|---|---|---|---|---|---|---|
| 75 GiB D3P2=1 | 54,519 / 54,900 / 55,311 | **54,900** | 400-402 / 477-962 ms | 76.5-80.8 us | 4.2-4.4 | 95-97 | 1 GiB verify chain Rust all_ok |
| **75 GiB D3P2=0** | 108,209 / 109,745 / 110,446 | **109,745** | 244-246 / 635-667 ms | 51.9-52.2 us | 5.6-5.7 | 133-134 | 1 GiB verify chain Rust all_ok |

- Kept off by default: 0.50x is a clear loss. The next step is the per-fill cost on L (one xg_fill per read, about 3 per tx) and the state-root cost under phase 2, not store reads.

## disk3 all-cold (gascost S1) at 75 and 100 GiB, TL_D3_R3_PROV 3, and 0 against 3 at 100 GiB (2026-12-02): 75 GiB Rust-replayed, 100 GiB UNVERIFIED

**At 100 GiB, all-cold S1 includes a median of 4,392 tx/s with TL_D3_R3_PROV=0, against 2,469 with PROV=3 (+78%, 3 of 3 interleaved pairs on one box). PROV=3 restarts r3 10 times a run, and its p99 block is 4.9 s. PROV=0 doesn't restart r3, and its p99 is 604-855 ms. At 75 GiB, PROV=3 includes 3,048 tx/s with 8 restarts a run, and Rust tempo 1.19.0 + rr_patch replayed every chain block by block. The 100 GiB rows are not Rust-replayed.**

Method: scripts/engine/gascost/run.sh setup, then arms 3 (S1: WORKLOAD=cold LOAD_AMOUNT=1, 50k offered, one txgen pipe, 2,000 senders, 120 s), COLD=1, MEM_CAP=24G, CPUS=0-7, VERIFY=0, on m4-metal-large in AMS. The disk3 bundle was packed at the run's head (TL_SYMS=1). 75 GiB: main 2440f074d, gate 4,059-4,060 MHz, TL_D3_R3_PROV=3. 100 GiB: main 613b538c8, gate 4,060-4,061 MHz, with two arms added to run.sh on the box only (S1 with TL_D3_R3_PROV=3, and with 0), alternated and rotated each round. Every run is valid, with oom 0.

| all-cold S1 | Included tx/s (3 runs) | Median | Block p50 / p99 | Node CPU / tx | Device read / tx | r3 restarts | Finalized |
|---|---|---|---|---|---|---|---|
| 75 GiB PROV=3 | 3,047.8 / 3,039.7 / 3,050.1 | **3,048** | 338-340 / 4,780-4,847 ms | 851-856 us | 33.3-33.5 KB (3.35 reads) | 8 | 364 / 363 / 364 |
| 100 GiB PROV=3 | 2,477.8 / 2,466.2 / 2,469.1 | **2,469** | 320-323 / 4,900-4,953 ms | 1,058-1,068 us | 48.0 KB (4.05 reads) | 10 | 351 / 354 / 354 |
| 100 GiB PROV=0 | 4,392.2 / 4,354.3 / 4,398.3 | **4,392** | 372-373 / 604-855 ms | 538-540 us | 56.2-56.4 KB (3.92 reads) | 0 | 421 / 422 / 422 |

- **Serial thread at 100 GiB**: block build is 377 us/tx at PROV=3 against 209 at PROV=0, and the wait for r3's root is 292 against 121 us/tx.
- **r3 line** (one extra diagnostic run per arm at 100 GiB with TL_D3_R3_STATS=1, 2,472 and 4,408 tx/s; medians over the active blocks after the first 85):
  - PROV=3: rv=5,750/770 (reveals / ms a block), pv=160,433/9,300/556 (answers / page reads / ms).
  - PROV=0: rv=8,067/750, pv=129,072/9,995/674.
  - A PROV=0 block holds about twice the transactions, so it spends about half the reveal time per transaction.
  - The 75 GiB runs printed no r3 line.
- **Against the 75 GiB PROV=0 row of 4,518 tx/s (98bf7a5)**: that row has a different commit and box, so this isn't an A/B.
- **75 GiB verified**: a second box regenerated bloat75gf on XFS (dump sha256 188029a5..., equal) and imported it into Rust 1.19.0 in 80.1 min, and check-base --root passed (stored-trie root 0x7c6b173d... equal, 256 sampled leaves, base_trie_ok=root). rr_patch 1a29b37a9babbef6 was built on that box with plain cargo (binary sha256 9c4f1cc808a270a8, TEMPO_RR_INCREMENTAL present). The three chains replayed in parallel, each all_ok with its tip hash equal to the chain's:
  - run 1: 364 of 364 blocks, 385,571 txs, 1,008 s.
  - run 2: 363 of 363 blocks, 382,544 txs, 965 s.
  - run 3: 364 of 364 blocks, 386,512 txs, 1,008 s.
  - An earlier attempt used a binary whose reth a build cache had compiled without the patch, so it ran as stock 1.19.0 (a whole MerkleExecute per block) and ran out of box time; #1116 makes rust_replay.sh refuse such a binary.
- **Why 100 GiB is unverified**:
  - Rust 1.19.0's import of bloat100gf (dump sha256 5bae52e2...) was still computing its state root after 104 min on a 2 h box, so no 100 GiB base exists. The chains, the genesis, the finalized heights and the node logs are kept with a SHA256SUMS manifest for a later replay.

## disk3 against Rust tempo at 10 GiB public-mix: the four PF knobs with r3 at W=8 and PROV=0, the row of record at main 99ef35108, Rust-replayed (2026-12-02)

**With TL_V3_PF=4 TL_V3_PF_BLK=1 TL_V3_PF_MEMO=1 TL_D3_R3_PF=1 TL_D3_R3_W=8 TL_D3_R3_PROV=0, disk3 includes a median of 12,557 tx/s on bloat10gf public-mix, against 11,299 for tuned Rust tempo (1.11x) and 11,242 for Rust 1.19.0 (1.12x), on the same box, interleaved, N=3. At disk3's defaults the same cell gives 5,399 tx/s (0.48x tuned Rust). So the 1x result holds only with that configuration, until W=8 and a per-workload PROV rule become defaults.** Rust tempo 1.19.0 (sha 697ea978) replayed all six tempolang chains (d3 and d3k, three runs each) block by block: 6 of 6 pass.

Commit 99ef35108 (contains dcc85e0ab, the memo prefetch, and 46ccd63da, v3_pf re-reading a page whose in-place hit stopped holding).
Box: one m4-metal-large in AMS (EPYC 9254), nothing else on it. Clock gate 4,059-4,060 MHz on cores 0-7 before and after the runs.
Method: xe_box.sh d3run (tempolang arms) and run-rust (Rust arms), bloat10gf (SIZE_MIB=10240), `PRESET=public-mix PHASES=cold`, TPS=40000, TXGEN_PIPES=1 (load.sh allows one pipe for public-mix), TXGEN_CPUS=8-23,32-47, `--max-pending 0`, CPUS=0-7, MEM_CAP=24G, COLD=1, cold phase 60 s, VERIFY=0, then xe_box.sh verify on every tempolang chain. Arms rotated each round.

- **d3k**: the default disk3 bundle with TL_V3_PF=4 TL_V3_PF_BLK=1 TL_V3_PF_MEMO=1 TL_D3_R3_PF=1 TL_D3_R3_W=8 TL_D3_R3_PROV=0 TL_D3_R3_STATS=1.
- **d3**: the default disk3 bundle at its defaults (TL_D3_R3_PROV=3 set explicitly, the default).
- **Rust tuned**: tempo 365b5f40, `--profile maxperf`, features jit and min-debug-logs, `-C target-cpu=x86-64-v3 -C target-feature=+aes,+pclmulqdq,+adx`, run with `--jit` and bench-e2e.nu's node arguments (deferred verification, shared execution cache, 200k pools).
- **Rust 1.19.0**: the release binary.

| arm | run 1 | run 2 | run 3 | median tx/s | against tuned Rust | sent tx/s |
|---|---|---|---|---|---|---|
| d3k | 11,932 | 12,743 | 12,557 | **12,557** | **1.11x** | 16.8-17.7k |
| d3 | 5,365 | 5,399 | 5,406 | 5,399 | 0.48x | 8.0-8.3k |
| Rust tuned | 11,299 | 10,954 | 11,348 | 11,299 | 1.00x | 21.0-21.3k |
| Rust 1.19.0 | 11,242 | 11,328 | 10,942 | 11,242 | 0.99x | 21.3-21.8k |

- **r3 restarts:** d3k never restarted r3 in a run (root at most 177-204 ms a block). d3 restarted it once a run, at block 207, 211 and 210, and the restart's settle took 7.0, 6.2 and 6.4 s (root at most 7.5-8.4 s that block).
- **Why the defaults lose here:** at the defaults the validator builds each block to the deadline at about 129 us/tx with the CPU mostly idle, reading cold state one key at a time (the memo prefetch removes about 95% of those reads), and r3's root at PROV=3 costs about 55 us/tx on this mix (about 23 provider answers a reveal, about 7k reveals a block). PROV=0 lost 43% on the 75 GiB transfer cell in an unreplayed A/B, so PROV stays 3 by default.
- **CPU per transaction:** d3k 267-273 us, d3 375-381 us, tuned Rust 483-510 us.
- None of the runs exited early; the v3_pf re-read counter read 1 in each d3k run.

## xe in memory, uncapped: the in-memory reference at 10 GiB, 133,936 tx/s Rust-replayed; 75 GiB does not fit (main 216448636, 2026-12-02)

**xe in memory includes 133,936 tx/s at 10 GiB with a memory cap that never binds (MEM_CAP=340G, 150k offered, median of 3), and stock Rust tempo 1.19.0 replayed every chain block by block. At 75 GiB xe in memory does not fit on an m4-metal-large: the run was OOM-killed while loading, at 339 GiB of anon+shmem (99.7% of 340G). A 75 GiB in-memory row needs a box with more than ~400 GiB of RAM.**

Method: one m4-metal-large in AMS (EPYC 9254, 377 GiB RAM, msr loaded, xe_box.sh's clock gate 4,060 MHz on cores 0-7 in every run).
xe_box.sh pack STATE_FILES=xe at 216448636 (root=r3), xe_box.sh run with 42657e2d2's arguments (TL_XE=3 TL_XE_SRC=1
TL_FULL_R3=1 TL_PAR=0 TL_WARM_BUILD=0 TL_XE_ACCTS=262144 TL_RPCW=8 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000), MEM_CAP=340G,
CPUS=0-7, COLD=1, cold phase 30 s, txgen on the node's box (TXGEN_CPUS=8-23,32-47, 4 pipes), VERIFY=0, then xe_box.sh verify
(VERIFY_TL=0) on each chain. The three runs ran back to back: one arm, nothing to interleave with.

- **Verify**: stock Rust 1.19.0 (697ea978) replayed all 3 chains block by block: rust_import_ok=1, rust_blocks equal to each
  run's finalized height (245, 243, 244), and xe_chain_check.py tied every stored block to the node's chain over RPC: chain_ok
  3 of 3. No tempolang second check (VERIFY_TL=0).
- **Memory**: every 10 GiB run valid, memory.events high/max/oom/oom_kill 0/0/0/0, workingset_refault_file 0, pgmajfault
  129-131. anon+shmem peaked at 82.9-83.0 GiB (24.4% of the cap), file cache at 61.1 GiB: about 8x the state in anon.
- **75 GiB** (bloat75gf, an 80.9 GB dump): run 1 exited 137 before its first block, anon+shmem 339.05 GiB (99.7% of the cap),
  memory.events 0/84,309/3/1: INVALID(mem). Runs 2 and 3 were not run. 75 GiB in memory needs a box with more than ~400 GiB of RAM.
- Against xe over disk3 at 10 GiB: 1.37x aac906bf3's d3x1 (97,653), a different commit and box, not an A/B.

| 150k offered | Included tx/s (3 runs) | Median | Offered | Block p50 / p99 | CPU / tx | Cores | anon+shmem / file peak | Chain import |
|---|---|---|---|---|---|---|---|---|
| **10 GiB xem, MEM_CAP=340G** | 135,358 / 133,936 / 133,884 | **133,936** | 145.9-148.0k | 201-212 / 412-440 ms | 42.7-43.3 us | 5.8 | 82.9-83.0 / 61.1 GiB | Rust all_ok 3/3 |
| 75 GiB xem, MEM_CAP=340G | OOM-killed (1 run) | - | | | | | 339.05 GiB (99.7%) | |

## xe over disk3 at 75 GiB: D1's row of record at main e37e91eaf (TL_D3H_SPRE on, TL_FW_EARLY off), 103,864 tx/s Rust-replayed, with its W=8 and FW arms; and NDB's 5-minute gate (2026-12-02)

**Main e37e91eaf includes 103,864 tx/s at 75 GiB (150k offered, median of 3), and Rust tempo 1.19.0 + rr_patch replayed every chain block by block. That is D1's 30 s half, verified on main with a 3.9% margin. On the same box, TL_D3_R3_W=8 is flat (103,646) and TL_FW_EARLY=1 TL_FW_RFULL=1 loses every round (102,138). Separately, at 0ed5c8296 (the TL_D3_NDB code later PR'd off by default), TL_D3_NDB=1 holds 146.5-149.3k tx/s through a 300 s run on bloat75gf-rich with no finalize or seal over 1 s. Rust replayed its first 218 blocks all_ok, and tempolang's own validator re-imported all 1,454. The full Rust replay is owed (since done: all three 5-minute chains all_ok, in the NDB 5-minute section).**

Box T: one m4-metal-large in AMS (EPYC 9254), nothing else on it. Clock gate 4,057-4,061 MHz on cores 0-7 in every run.
Method: the D1 rows'. xe_box.sh d3run, bloat75gf (sha256 188029a5...), one bundle (pack.sh STATE_FILES=xe XE_COLD=disk3 FULL_R3=1 at e37e91eaf), TL_XE_SRC=1, defaults otherwise, 150k offered, CPUS=0-7, MEM_CAP=24G, COLD=1, cold phase 30 s, TXGEN_CPUS=8-23,32-47, 4 pipes, VERIFY=0. The three arms rotated each round: row w8 fw, w8 fw row, fw row w8.

| round | row (defaults) | TL_D3_R3_W=8 | TL_FW_EARLY=1 TL_FW_RFULL=1 |
|---|---|---|---|
| 1 | 102,781 | 103,245 | 102,138 |
| 2 | 103,864 | 103,646 | 103,469 |
| 3 | 104,329 | 105,701 | 101,346 |
| **median** | **103,864** | 103,646 | 102,138 |
| L XP build, us/tx | 7.31-7.37 | 7.25-7.40 | 7.33-7.55 |
| CPU / tx, us | 61.2-62.5 | 60.8-62.3 | 61.8-62.7 |
| block p50 / p99, ms | 257-260 / 589-681 | 245-251 / 695-854 | 261-263 / 617-684 |
| anon+shmem, % of cap | 58.4-58.7 | 59.9-61.8 | 58.1-58.5 |

- **Verify**: box R, a second m4-metal-large in AMS, imported the same bloat75gf into stock Rust 1.19.0. check-base --root passed: base_trie_ok=root. rr_patch was built on R; its binary holds TEMPO_RR_INCREMENTAL 6 times (stock: 0). Rust 1.19.0 (697ea978) + rr_patch 1a29b37a9babbef6 (RR_INCR=1) replayed all 9 chains through xe_box.sh verify (VERIFY_TL=0): 9 of 9 all_ok, rust_import_ok=1, rust_blocks equal to the finalized height (216-221 blocks, 3.33-3.55M txs). chain_ok on all 9.
- **Memory**: memory.events 0/0/0/0 in the row and FW arms. The W=8 arm counted memory.max events from file cache alone (35-256), with no oom.
- W=8: it wins 2 of 3 rounds but its median is 0.2% under the row's, at a higher block p99 and ~1 GiB more anon+shmem. At 7a271833a, without TL_D3H_SPRE, it measured +5.8% unverified; that gain does not carry over to main with SPRE on.
- FW: every round loses. On's fw_stats counted 0.80-0.90M early refusals and 4.2-6.0k rfull a run, and txgen's 'txpool is full' count is the same in both arms (0.81-0.90M). Refusing earlier saves no CPU per landed transaction that this run resolves.
- Unverified on the same box (the replay box expired first):
  - row-4..6 (defaults) 103,852 / 103,422 / 104,788.
  - TL_V3_PF_MEMO=1 TL_D3_R3_PF=1: 96,974 / 98,605 / 98,479, -5.2% against row-4..6 in every pair, with L XP +0.5 us/tx. xe over disk3 does not take these two on.
  - TL_D3_R3_TAIL 0 against 1 on 259f1c53a: 100,008 against 99,863, flat.

**NDB's 5-minute gate (0ed5c8296, TL_D3_NDB=1).** Run: bloat75gf-rich (sha256 fb380990..., BLOAT_BALANCE=1099511627775, so senders keep their fee token), 150k offered, 300 s, the same settings, box pyramid-prd-d1nt-0a85 (AMS, 4,060 MHz).
- **The run holds**: 146.5-149.3k tx/s in every 30 s window, 43.72M txs in 1,454 blocks. Max finalize 281 ms; max seal 31 ms; stx waits 0; 0 r3 restarts and 0 settles. On main the same run cliffs at block ~526 (finalize ~6 s) and stalls seals for 1-8 s from block ~190 (the 9c819d720 section).
- **Self-check**: tempolang's disk3 validator (TL_D3_NDB=1 TL_D3_R3=1 TL_D3_STX=1) re-imported blocks 1..1,454, every root checked, all_ok.
- **Rust prefix**: Rust 1.19.0 + rr_patch on a bloat75gf-rich base (base_trie_ok=root) replayed blocks 1..218 (6.24M txs), all_ok. The full 1,454-block replay has since passed (the NDB 5-minute section).
- 30 s on plain bloat75gf, same box, interleaved, unverified: NDB=1 111,783 / 113,778 / 112,483 (CPU ~51.6 us/tx) against NDB=0 102,065 / 97,216 / 99,550 (~63.7 us/tx).

## xe over disk3 at 75 GiB: the transactions root on xe_seal's helper while L executes (TL_XE_TXRH=1) against off (fb29bda39, 2026-12-02)

**With TL_XE_TXRH=1, xe over disk3 includes 101,983 tx/s at 75 GiB (150k offered, median of 3) against 101,024 with it off (+0.9%), and every chain was replayed by Rust tempo 1.19.0 + rr_patch. The ranges overlap (off's best 101,958 is above on's worst 101,689), but on wins each of the three adjacent pairs (+1,439, +2,903, +665). L's seal drops from 0.54 to 0.35 µs/tx and L's serial time from 7.54 to 7.38 µs/tx; CPU per tx is 61.91 against 62.18 µs (-0.4%).**
wip/w14-txrh fb29bda39 (main 46ccd63da + 86fcd0a99, 82bca41b2, fb29bda39): one bundle (xe_box.sh pack, STATE_FILES=xe
XE_COLD=disk3, elf fe6e32a249b400f2) for both arms, the knob only; TL_D3H_SPRE unset in both. One m4-metal-large in FRA
(FRA2 had no stock; EPYC 9254, xe_box.sh's clock gate 4,060-4,061 MHz on cores 0-7 before every run, all valid). xe_box.sh
d3run, TL_XE_SRC=1, TL_XE the bundle's default (xe=3 and x3_hot > 0 on every XP line in both arms), txgen on the node's box
(TXGEN_CPUS=8-23,32-47, 4 pipes), 150k offered, CPUS=0-7, MEM_CAP=24G, COLD=1, cold phase 30 s, N=3 interleaved (1 0 0 1 1 0),
every load before every check.

- **What it does**: xe_exec_run posts the selection's (address, length) pairs to xe_seal's forked helper before the
  execution's first step (posted again after x3_hot reorders the block), and the seal takes the helper's root instead of
  hashing the transactions trie on L. The helper answered 119, 122 and 117 blocks, and L rooted 1, 0 and 2 itself
  (XP txrh, txrh_l; 120, 122 and 119 full blocks). The seal waited 1.4-1.7 µs a block on average for the answer, 8 µs at
  most (txrh_w).
- **Verify**: Rust 1.19.0 (697ea978) + rr_patch 1a29b37a9babbef6 (RR_INCR=1, built natively on the replay box: TEMPO_RR_INCREMENTAL x6)
  on a base marked base_trie_ok=root by check-base --root (stored-trie root 0x7c6b173d… equal to the dump import's, 256
  sampled leaves, 0 bad). Two-box method (scripts/verify/rr75_twobox.sh): a second m4-metal-large in FRA, started with the
  load box, regenerated bloat75gf on XFS with reflink (dump sha256 188029a5…, equal to the load box's), and Rust's import
  took 80.4 min there. The chains moved through the hosted Hand with copy_files (SHA256SUMS checked at each end). That box
  replayed every chain at once: 6 of 6 all_ok (218-223 blocks, 3.28-3.41M txs, 1,007-1,043 s each), each tip equal to the
  run's finalized hash. The node logs are kept.
- **Memory**: every run valid, memory.events high/max/oom/oom_kill 0/0/0/0, workingset_refault_file 0, anon+shmem peak at most
  58.3% of the cap.

| 150k offered | Included tx/s (3 runs) | Median | Offered | Block p50 / p99 | CPU / tx | Cores | anon+shmem / file peak | Chain import |
|---|---|---|---|---|---|---|---|---|
| **75 GiB TXRH=1** | 101,983 / 104,861 / 101,689 | **101,983** | 140.0-141.5k | 261-265 / 429-719 ms | 61.0-62.4 us | 6.3-6.4 | 13.9-14.0 / 15.6-15.8 GiB | Rust + rr_patch all_ok 3/3 |
| 75 GiB TXRH=0 | 100,543 / 101,958 / 101,024 | **101,024** | 139.0-141.0k | 264-266 / 429-665 ms | 61.9-62.7 us | 6.3 | 13.5-13.9 / 15.6 GiB | Rust + rr_patch all_ok 3/3 |

- XP serial (sel+exe+seal+fin+feed) is 7.18-7.42 against 7.46-7.57 µs/tx (medians 7.38 against 7.54). seal_us is
  0.343-0.358 against 0.541-0.545 µs/tx: the 0.19 µs/tx the root cost on L goes, and exe_us is unchanged (6.81-7.03
  against 6.90-7.01).
- L (perf -g at 999 Hz, 15 s, one profile run per arm, not the rows above): 7.25 against 7.09 µs/tx in the profiled
  window, where XP serial is 7.56 against 7.61. xsl_hash is 4.96% against 7.72% of L (0.36 against 0.55 µs/tx).
  xpp_txroot (the transactions root) is 0.06% against 2.81% (0.004 against 0.20 µs/tx), xsl_hash under it 0.05% against
  2.73%. The receipts root (xe_rroot, whose frame the stacks don't show: its xsl_mpt_root under imp_execute1) stays at
  5.34% against 5.42% (0.39 µs/tx in both), xsl_hash under it 4.91% against 4.99%. Posting costs L 0.34% (xpp_th_post
  0.21%, xpp_th_again 0.13%: 0.02 µs/tx). [kernel] leaf samples are 6.7% against 4.7% of L (0.49 against 0.33 µs/tx),
  which is why L's profiled total did not fall. That is one profile run per arm, with no kernel symbols in the kept
  profile, so it is unattributed.
- Against the HKR=1 row (100,026 at 93d657fd5, another FRA box): TXRH=0 here is +1.0%, a different commit and box, not an A/B.
- Both arms are node-bound: 0.79-0.93M (on) and 0.88-0.95M (off) sends refused per run.

- Kept off by default: +0.9% with overlapping ranges is not a clean N=3 win; to be revisited with the receipts root on the helper too.

## xe over disk3 at 75 GiB: x3's seen-slot hints (TL_D3H_SPRE) 0 against 1, Rust-replayed, and the default flipped on (2026-12-02)

**TL_D3H_SPRE=1 includes a median of 102,669 tx/s at 75 GiB, against 100,642 with it off (+2.0%). It wins 3 of 3 interleaved pairs, and Rust tempo 1.19.0 + rr_patch replayed all six chains block by block. L's XP build drops from a median of 7.57 to 7.37 us/tx, and CPU per tx from 62.97 to 62.05 us. This change turns it on by default.**
Commit 95aebbb5d (W11's wip/w11-spre on main 09d0eaf96: e4b84cca8 adds the hints, 95aebbb5d hashes a waiting seen slot only for a read that may be it).
Box T: one m4-metal-large in AMS (EPYC 9254), nothing else on it. Clock gate 4,059-4,060 MHz on cores 0-7 in every run.
Method: the D1 rows'. xe_box.sh d3run, bloat75gf (sha256 188029a5...), one bundle (pack.sh STATE_FILES=xe XE_COLD=disk3 FULL_R3=1), TL_XE_SRC=1 TL_X3_HKR=1, 150k offered, CPUS=0-7, MEM_CAP=24G, COLD=1, cold phase 30 s, TXGEN_CPUS=8-23,32-47, 4 pipes, VERIFY=0. Only TL_D3H_SPRE varies, in the order 0 1 1 0 0 1.

| pair | SPRE=0 tx/s | SPRE=1 tx/s | L XP build, us/tx (0 / 1) | CPU / tx, us (0 / 1) | block p50 (0 / 1) |
|---|---|---|---|---|---|
| 1 | 97,835 | 101,005 | 7.78 / 7.56 | 64.1 / 63.3 | 273 / 268 ms |
| 2 | 102,013 | 102,669 | 7.46 / 7.36 | 62.4 / 62.1 | 266 / 262 ms |
| 3 | 100,642 | 102,889 | 7.57 / 7.37 | 63.0 / 61.4 | 269 / 264 ms |
| **median** | **100,642** | **102,669** | 7.57 / 7.37 | 62.97 / 62.05 | |

- **Verify**: box R, a second m4-metal-large in AMS, imported the same bloat75gf into stock Rust 1.19.0, passed check-base --root (base_trie_ok=root), and built rr_patch on the box (TEMPO_RR_INCREMENTAL 6 times in its binary, stock 0). Rust 1.19.0 (697ea978) + rr_patch 1a29b37a9babbef6 (RR_INCR=1) replayed all 6 chains through xe_box.sh verify (VERIFY_TL=0): 6 of 6 all_ok, rust_import_ok=1, rust_blocks equal to the finalized height (213-217 blocks, 3.24-3.36M txs). chain_ok on all 6.
- **Memory**: every run valid, memory.events high/max/oom/oom_kill 0/0/0/0, anon+shmem 57.7-58.4% of the cap.
- The hints are taken: x3_spl (seen slots hashed late) is 0 or 1 a run, where SPRE v1 (ae2e5d901's parent) hashed ~2.76M late with no gain.
- Two unverified runs of the same A/B on W11's box (pyramid-prd-w11-t2-2579, AMS, 4,060 MHz) agree: ae2e5d901 99,251 -> 103,772 (L XP 7.67 -> 7.26), and 95aebbb5d 100,363 -> 104,129 (7.62 -> 7.26). Across the three boxes, the gain is +2.0% to +4.6% and L XP falls 0.20-0.41 us/tx.
- Against D1's bar (a verified 30 s median >= 100,000): the SPRE=1 arm clears it in every run, with 1.0-2.9% to spare.

## Networked: AWS 4 validators, xe over disk3, the rows of record (2026-12-02; Rust-replayed)

**N1 is 62,837 included tx/s, verified:** 4 x c6id.8xlarge in us-west-2, xe over disk3 (TL_XE=3 TL_XE_SRC=1 TL_PIPE=0
TL_D3_XE=1, the x3 verify path on by default since 41b80465c), tip20, 160k offered by eight sharded txgen generators
(sent ~159.9k/s), 90 s phases, bloat 10, RPC ring 4 GiB. Each A/B pair is one bench-e2e-multi-region dispatch with
baseline and feature arms run in turn; included is txgen's run_stats over its window. Rust tempo 1.19.0 replayed
every feature chain block by block (scripts/netbench/aws_replay.sh), all_ok, base state root equal to the snapshot
builder's.

| run | arms | included tx/s | interval / verify / build / deliver p50 (ms) | status |
|---|---|---|---|---|
| 46823057036 | baseline d5fa4fe9e | 41,652 / 41,391 / 41,621 (median 41,621) | 571-578 / 263-267 / 257-261 / ~40 | control |
| same | feature 992e6acd4 (follower verify: no second prefetch of the hot prefix; proven-zero nonce slots skip the cold read) | 63,143 / 62,837 / 61,690 (**median 62,837, +51%**) | 444-480 / 210-221 / 180-193 / ~40 | **Rust 1.19.0 replay all_ok 3 of 3** (426, 404, 411 blocks; 17.69M txs) |
| 46788449962 | eb8187d52, TL_XE_VERIFY=1, 4 runs | 37,900 / 38,201 / 38,664 / 37,780 (median 38,051) | 565-583 / 267-271 / 253-273 / 23-39 | Rust 1.19.0 replay all_ok 4 of 4; superseded |
| 46784702120 | f7d6afcc8: old verify vs TL_XE_VERIFY=1, one pair | 29,776 vs 38,497 (+29%) | 814 vs 545 / - / 216 vs 263 / 48 vs 30 | DEV: N=1 |

- **The load generator was the earlier cap:** one txgen process signs at ~33k/s (a serial producer thread), so
  every networked row before these offered at most 24-34k/s whatever was asked. These rows use `generate --shard I/N`
  across 8 processes (tempoxyz/txgen fb1686efd) and a c7a.16xlarge load generator.
- **The node is the cap now:** at 160k offered it refuses about half (53-54% on the feature arm). The interval is
  serial: deliver + the next leader's verify of the parent + its build of the child, which only starts after the
  verdict. A two-term fit over handoff heights gives 299 ms + 10.5 us x parent txs on the feature arm.
- **Where verify goes (feature, ~30k-tx block, vx):** sender stage ~3.7 us/tx (of which x3_ring_need's reads of
  uncovered nonce-ring and seen slots are 1.69 us/tx, measured with TL_XE_VERIFY=2 in run 46833340001), exec
  ~2.7 us/tx, receipts root ~0.5 us/tx.

## xe over disk3 at 75 GiB: D1's 30 s row at main e9e5ddc7c, 100,893 tx/s Rust-replayed, against 9c819d720 on the same box (2026-12-02)

**Main e9e5ddc7c includes 100,893 tx/s at 75 GiB (150k offered, the median of rounds 1-3), and Rust tempo 1.19.0 + rr_patch replayed every chain block by block. That meets the 30 s half of D1 (a verified median >= 100,000). It is not a code gain over 9c819d720. On the same box, interleaved over six rounds, 9c819d720 has medians of 99,501 (rounds 1-3) and 100,812 (all six), and e9e5ddc7c wins 2 of 6 pairs. xe over disk3 at 75 GiB runs at about 100k ± 1.5% on both commits.**
Box T: one m4-metal-large in AMS (EPYC 9254), nothing else on it. Clock gate 4,059-4,061 MHz on cores 0-7 in every run.
Method: the 9c819d720 section's. xe_box.sh d3run, bloat75gf (sha256 188029a5...), pack.sh STATE_FILES=xe XE_COLD=disk3 FULL_R3=1 at each commit, TL_XE_SRC=1, defaults otherwise (TL_X3_HKR=1), 150k offered, CPUS=0-7, MEM_CAP=24G, COLD=1, cold phase 30 s, TXGEN_CPUS=8-23,32-47, 4 pipes, VERIFY=0. The two arms alternated, e9e5ddc7c first, for six rounds, and every load ran before every check.

| pair | e9e5ddc7c tx/s | 9c819d720 tx/s | L XP build, us/tx | CPU / tx, us |
|---|---|---|---|---|
| 1 | 99,160 | 101,692 | 7.68 / 7.54 | 64.3 / 63.1 |
| 2 | 100,893 | 98,251 | 7.57 / 7.81 | 63.4 / 64.1 |
| 3 | 102,364 | 99,501 | 7.46 / 7.62 | 62.2 / 63.8 |
| 4 | 98,991 | 100,423 | 7.70 / 7.59 | 63.6 / 63.3 |
| 5 | 99,979 | 101,291 | 7.64 / 7.55 | 63.5 / 63.1 |
| 6 | 100,609 | 101,201 | 7.58 / 7.53 | 63.2 / 63.1 |
| **median, rounds 1-3** | **100,893** | 99,501 | | |
| median, all six | 100,294 | 100,812 | | |

- **Verify** (the two-box method):
  - Box R, a second m4-metal-large in AMS, regenerated bloat75gf (same sha256) and imported it into stock Rust 1.19.0. check-base --root passed: base_trie_ok=root.
  - rr_patch was built on R itself. Its binary holds TEMPO_RR_INCREMENTAL 6 times (stock: 0).
  - Rust 1.19.0 (697ea978) + rr_patch 1a29b37a9babbef6 (RR_INCR=1) replayed all 12 chains through xe_box.sh verify (VERIFY_TL=0): 12 of 12 all_ok, rust_import_ok=1, rust_blocks equal to the finalized height (213-217 blocks, 3.19-3.33M txs, 1,182-1,241 s each). chain_ok on all 12.
- **Memory**: every run valid, 0 oom/oom_kill, anon+shmem 56.2-58.1% of the cap.
- F finalize is 0.29-0.33 us/tx in both arms, and block p50 is 262-270 ms.
- 9c819d720's rounds 1-3 (99,501) reproduce its own row (99,503) on another box. Its rounds 4-6 run higher, which is the spread these medians sit in. A row within ~1.5% of 100k needs an interleaved control to be read.
- D1's other half, the 5-minute gate at 150k on bloat75gf-rich, still fails on main at the kept-layer cliff (the 9c819d720 section). TL_D3_NDB=1 passed it unverified on 77ad43eb. NDB's rebased head a876b0ac was held for three P0 fixes before any row ran on it.

## xe at 400k asked: the rows of record at main 1d10fa441, node CPUS 0-7 and 0-15, two-box, Rust-replayed (2026-12-02)

**At its own config (node CPUS=0-7), xe includes 172,096 tx/s at 400k asked, 2.1% over 168,590 at 4d98b0600. That is under the 4% a small gain needs, so this row is at least equal to the old one, not a gain. With CPUS=0-15, xe includes 220,395 tx/s. That is a new row with twice the node's CPUs, not like-for-like with the 0-7 row. Every busy block in every run holds exactly 31,889 txs, the selection's byte budget, so the next limit is block size.**
Main 1d10fa441. Two-box, the 4d98b0600 row's method (above):
- the node on one m4-metal-large in AMS (pyramid-prd-xe-rwnd-ce3f), txgen on a second (pyramid-prd-xe-rwtg-afba)
- bloat1gf, tip20 hot, 400k asked, MEM_CAP=24G, cold phase 30 s, N=3 interleaved
- TL_XE=3, TL_PIPE=0, sharding off
- gate_mhz 4,060 and valid in every run

Both boxes were deleted after the runs.

- **Verifier**: Rust tempo 1.19.0 replayed every chain block by block, and the r3-free mpt_mem validator replayed each one again: 6 of 6 pass both.
- **Memory**: memory.events 0 in every run.
- **Load**: every run ran to the end of its counted window with no empty-block tail. In each run, the last 10 counted blocks were full except the final one.
- **Leader**: XP plus the F line's finalize, per transaction, as in the 4d98b0600 row.

| 400k asked, 1d10fa441 | Included tx/s (3 runs) | Median | vs 168,590 | Leader XP + F | CPU / tx (cores) | Block p50 / p99 |
|---|---|---|---|---|---|---|
| **xe, node CPUS=0-7** | 171,695 / 172,096 / 172,120 | **172,096** | +2.1% | 4.35 us | 35.5 us (6.1) | 163 / 412 ms |
| **xe, node CPUS=0-15** | 218,162 / 220,395 / 221,220 | **220,395** | +30.7% (2x the CPUs) | 3.21 us | 37.7 us (8.3) | 129 / 419 ms |

- At CPUS=0-7, all three runs beat every run of the 4d98b0600 row. The leader's XP + F is 4.35 us/tx against 4.55-4.68 there, and most of the drop is finalize (0.74 -> 0.59 us/tx).
- Both arms are node-bound. The node refused 30% of sends at 0-7 and 14% at 0-15, and the generator offered 264-276k of the 400k asked.
- 31,889 txs in every busy block: throughput is that cap over the block interval. More txs a block or shorter blocks would raise it more than further work on the leader.

## xe over disk3 at 75 GiB: x3 hints the trie keys of its ring-fill reads (TL_X3_HKR=1) against off (main 93d657fd5, 2026-12-02)

**With TL_X3_HKR=1, xe over disk3 includes 100,026 tx/s at 75 GiB (150k offered, median of 3) against 94,572 with it off (+5.8%, no overlap), and every chain was replayed by Rust tempo 1.19.0 + rr_patch. CPU per tx is 62.73 against 65.73 µs (-4.6%), and L's serial time is 7.5 against 8.1 µs/tx.**
Main 93d657fd5 (the hint, 68d5f34c3 rebased; its consumer d3h_answer1 was already on main): one bundle (pack.sh STATE_FILES=xe
XE_COLD=disk3, elf 3e35fe835d8ce028) for both arms, the knob only. One m4-metal-large in FRA (EPYC 9254, msr loaded,
xe_box.sh's clock gate 4,060 MHz on cores 0-7 in every run, all valid). xe_box.sh d3run, TL_XE_SRC=1, txgen on the node's
box (TXGEN_CPUS=8-23,32-47, 4 pipes), 150k offered, CPUS=0-7, MEM_CAP=24G, COLD=1, cold phase 30 s, N=3 interleaved (1 0 0 1 1 0),
every load before every check.

- **What it does**: x3_ring_need hashes the trie keys of the NONCE slots it is about to read (ring slot, held hash's seen
  slot, each candidate's seen slot) in its keccak256_many batches and hints each to the state, so a record-table miss in
  d3h_answer1 takes the key instead of hashing it on L. 2.80-2.85 keys hashed and 2.65-2.70 hints taken per tx (XP x3_hk,
  x3_hkt; 94.7% taken).
- **Verify**: Rust 1.19.0 (697ea978) + rr_patch 1a29b37a9babbef6 (RR_INCR=1) on a base marked base_trie_ok=root by
  check-base --root (stored-trie root 0x7c6b173d… equal to the dump import's, 256 sampled leaves, 0 bad). Two-box method:
  bloat75gf regenerated on a second box, dump sha256 188029a5… equal to the load box's, Rust's import 80.2 min there.
  The base then moved over TCP (sha256 equal at both ends) to a third box with reflinks, which replayed every chain:
  6 of 6 all_ok (209-217 blocks, 3.07-3.34M txs, 968-1030 s each), each tip equal to the run's finalized hash.
  The node logs are kept.
- **Memory**: every run valid, memory.events high/max/oom/oom_kill 0/0/0/0, workingset_refault_file 0, anon+shmem peak at most
  57.8% of the cap.

| 150k offered | Included tx/s (3 runs) | Median | Offered | Block p50 / p99 | CPU / tx | Cores | anon+shmem / file peak | Chain import |
|---|---|---|---|---|---|---|---|---|
| **75 GiB HKR=1** | 101,913 / 100,026 / 100,018 | **100,026** | 139.5-140.9k | 266-267 / 457-692 ms | 62.1-62.8 us | 6.3 | 13.6-13.9 / 15.1-15.7 GiB | Rust + rr_patch all_ok 3/3 |
| 75 GiB HKR=0 | 94,572 / 93,325 / 95,105 | **94,572** | 140.0-141.2k | 277-280 / 678-732 ms | 65.2-66.2 us | 6.2 | 13.7-13.8 / 14.9 GiB | Rust + rr_patch all_ok 3/3 |

- L (perf -g at 999 Hz, 15 s, one profile run per arm, not the rows above): 7.19 against 8.01 µs/tx. keccak is 15.3%
  against 20.3% of L. d3h_answer1 is 0.91 against 1.69 µs/tx, and its keccak 3.9% against 12.9% of L: the direct hash
  goes, and d3h_sslot's 3.9% stays. XP serial (sel+exe+seal+fin+feed) is 7.37-7.62 against 8.07-8.25 µs/tx, with x3_rfill_us
  2.43-2.49 against 3.08-3.21.
- HKR=0 against aac906bf3's d3x1 at 75 GiB (95,422): -0.9%, a different commit, not an A/B.
- Both arms are node-bound: 0.84-0.98M (on) and 1.11-1.13M (off) sends refused per run.
- The `state_disk3: nonce ring` line prints only at startup in these runs (ms 12.1-12.3k, syncs 0), so d3h_sync's totals over
  a run are not in the logs.

## xe over disk3 at 75 GiB: the D1 row at main 9c819d720 (TL_X3_HKR=1 by default), its HKR and NRUN controls, plain against -rich, and the 5-minute gate (2026-12-02)

**Main 9c819d720 includes 99,503 tx/s at 75 GiB (150k offered, median of 3), and Rust tempo 1.19.0 + rr_patch replayed every chain block by block. D1 (a verified median >= 100,000) misses by 0.5%. TL_X3_HKR=1 beats HKR=0 in 3 of 3 pairs (+5.5%). TL_V2_NRUN=1 against 0 is within noise. The 5-minute gate fails at main d08cd2c0c: finalize reaches 6.4 s at block 526 on bloat75gf-rich.**
Box T: one m4-metal-large in AMS (EPYC 9254, msr loaded), nothing else on it. Clock gate 4,059-4,061 MHz on cores 0-7 in every run.
Method: the 3c5e8e53a section's. xe_box.sh d3run, bloat75gf (sha256 188029a5...), pack.sh STATE_FILES=xe XE_COLD=disk3 FULL_R3=1 at 9c819d720, TL_XE_SRC=1, 150k offered, CPUS=0-7, MEM_CAP=24G, COLD=1, cold phase 30 s, TXGEN_CPUS=8-23,32-47, 4 pipes, VERIFY=0. The arms ran interleaved row, HKR=0, NRUN=0 for three rounds, and every load ran before every check.

| 150k offered, 75 GiB | round 1 | round 2 | round 3 | median | CPU / tx | L: XP build / F fin, us/tx |
|---|---|---|---|---|---|---|
| **row (defaults: TL_X3_HKR=1, TL_V2_NRUN=1)** | 102,892 | 99,169 | 99,503 | **99,503** | 61.6-64.2 us | 7.33-7.70 / 0.30-0.35 |
| TL_X3_HKR=0 | 93,577 | 96,204 | 94,274 | 94,274 | 65.3-66.1 us | 7.99-8.28 / 0.27-0.28 |
| TL_V2_NRUN=0 | 100,333 | 97,710 | 99,290 | 99,290 | 63.0-63.5 us | 7.65-7.82 / 0.30-0.31 |

- **Verify** (the two-box method):
  - Box R, a second m4-metal-large in AMS, regenerated bloat75gf (same sha256) and imported it into stock Rust 1.19.0 (80.6 min, XFS with reflink).
  - check-base --root passed: base_trie_ok=root.
  - rr_patch was built on R itself with rustup's cargo. Its binary holds the patch's TEMPO_RR_INCREMENTAL switch (6 matches; stock tempo-reth has 0), and block 1's MerkleExecute ran from the base's tables in milliseconds.
  - Rust 1.19.0 (697ea978) + rr_patch 1a29b37a9babbef6 (RR_INCR=1) replayed all 9 chains in parallel through xe_box.sh verify (VERIFY_TL=0): 9 of 9 all_ok, rust_import_ok=1, rust_blocks equal to the run's finalized height (row 220/215/214, HKR=0 209/212/210, NRUN=0 215/214/214), 999-1,064 s each.
  - xe_chain_check.py: chain_ok on all 9.
- **Memory**: every run valid: 0 oom/oom_kill, anon+shmem 55.5-57.8% of the cap, refault_file 0. Three runs counted memory.max events from file cache alone (85-365).
- Row: block p50 260-267 ms, p99 447-712 ms, offered 139.0-140.6k. Against the 3c5e8e53a row (92,624, another AMS box): +7.4%.
- HKR=1 against 0: +9,316, +2,965 and +5,228 tx/s by round; L's XP build is about 0.4 us/tx lower.
- NRUN=1 against 0: +2,560, +1,459 and +212 by round (+0.2% on medians), inside the node-level noise. NRUN stays as it is (1, the default).

**Plain against -rich, same box, main d08cd2c0c, 30 s, interleaved x3, unverified.** bloat75gf-rich is bloat75gf with BLOAT_BALANCE=1099511627775 (sha256 fb380990...), so senders keep their fee token past 3 minutes.
- plain 99,535 / 99,736 / 99,711 (median 99,711), L XP 7.65-7.66 us/tx
- -rich 101,704 / 98,746 / 100,809 (median 100,809), L XP 7.50-7.74 us/tx

There is no gap at 30 s, so the 5-minute gate on -rich reads against the same rate.

**The 5-minute gate** (one run: 300 s at 150k, bloat75gf-rich, the defaults; it passes with no F over 1 s after warm-up and the rate held past ~180 s). Read from the node log's P (t=, w=) and F (fin_us) lines:

| commit | first F over 1 s | F lines over 1 s | last full-rate window | txs | tx/s by 30 s window |
|---|---|---|---|---|---|
| 3c5e8e53a | block 548, 6.11 s, 163.7 s in | blocks empty from ~553 | 120-150 s | 15.32M | stopped |
| 216381931 (HKR=1 by default) | block 556, 6.58 s, 164.1 s in | blocks empty after | 120-150 s | 15.18M by the cliff | stopped |
| d08cd2c0c (#1019) | block 526, 6.41 s | 70 | 120-150 s | 15.97M | 109k, 95k, 103k, 74k, 101k, 32k, then 2-5k |

- At d08cd2c0c no block is fully empty. #1019 counts sx3 0, sinv 0 and expd_n 1,136,403 txs dropped as expired, all after the stall.
- On plain bloat75gf (3c5e8e53a) no F passes 1 s (max 77 ms), but the rate falls to ~130 tx/s after 150 s: the senders' stock fee balance runs out. That is why the gate runs on -rich.
- The cliff is the kept layer's nonce-table rebuild: each sync after the first lap drops and rebuilds the tables in 5.6-6.0 s.
  - On the kept-layer branch at a181c9a4 (TL_D3_KREARM=0 TL_D3H_SYNCW=0 TL_D3H_PROF=1), NSLOT=1 cliffs at block 527 with a rebuild every block.
  - NSLOT=0 drops once (block 526, at the lap: adv 15.3M), then holds the chain to 302 s (21.09M txs, 2 F lines over 1 s), but at 44.6-47.4k tx/s, because every block's eviction sync costs ~205 ms with PROF's own clock_gettime syscalls included.
  - None of these 5-minute chains is Rust-replayed: -rich needs its own Rust base.

## xe over disk3 at 75 GiB: the D1 row of record at 3c5e8e53a, and an interleaved A/B against aac906bf3 (2026-12-01)

**xe over disk3 includes 92,624 tx/s at 75 GiB (150k offered, median of 3), and Rust tempo 1.19.0 + rr_patch replayed every chain block by block. D1 (a verified median >= 100,000) does not pass. On the same box, 3c5e8e53a beats aac906bf3 in 6 of 6 interleaved pairs (medians 95,541 against 92,599, +3.2%). The row's median sits below aac906bf3's recorded 95,422 because of box-to-box spread, not a regression.**
Main 3c5e8e53a (after ae0524e70, where TL_D3_R3_PROV defaults to 3). The commit was fixed before the first run and used for every D1 run.
Box T: one m4-metal-large in AMS (EPYC 9254, msr loaded), nothing else on it. xe_box.sh's clock gate read 4,060-4,061 MHz on cores 0-7 in every run (all valid).
Settings, the aac906bf3 section's method: xe_box.sh d3run, bloat75gf (the dump's sha256 188029a5..., equal to that section's), pack.sh STATE_FILES=xe XE_COLD=disk3 FULL_R3=1 (D3_XE=1, the default) with TL_XE_SRC=1, 150k offered, CPUS=0-7, MEM_CAP=24G, COLD=1, cold phase 30 s, txgen on the node's box (TXGEN_CPUS=8-23,32-47, 4 pipes), N=3, VERIFY=0. Every load ran before every check.

- **Verify** (the two-box method): box R, a second m4-metal-large in AMS, regenerated bloat75gf (same sha256) and imported it into stock Rust 1.19.0 (80.4 min, /data on XFS with reflink).
  check-base --root passed: the stored trie's root equals the import's (0x7c6b173d...), 256 sampled leaves, 0 bad, so the base is marked base_trie_ok=root.
  The chains moved from T to R through the hosted Hand with copy_files (sha256 equal on all three).
  Rust 1.19.0 (697ea978) + rr_patch 1a29b37a9babbef6 (RR_INCR=1) replayed all three in parallel through xe_box.sh verify (VERIFY_TL=0): 3 of 3 all_ok, rust_import_ok=1, rust_blocks equal to each run's finalized height, 860-881 s each.
  The node logs were kept this time, so xe_chain_check.py also tied every stored block to the node's chain over RPC and to load_sum's counted blocks, finalized hash included: chain_ok in all three. There is no tempolang second check at 75 GiB.
- **Memory** (de9119278's rule): every run valid, memory.events high/max/oom/oom_kill 0/0/0/0, workingset_refault_file 0, pgmajfault 26. anon+shmem peaked at 13.61-13.68 GiB (56.7-57.0% of the cap), file cache at 14.82-14.92 GiB.

| 150k offered, 75 GiB | Included tx/s | Offered | Block p50 / p99 | CPU / tx | Cores | L: XP build / F fin, us/tx | Rust 1.19.0 + rr_patch replay |
|---|---|---|---|---|---|---|---|
| r1 | 91,230 | 138.3k | 283 / 704 ms | 67.2 us | 6.13 | 8.49 / 0.25 | all_ok, 208 of 208 blocks (3,011,220 txs) |
| r2 | 95,614 | 140.9k | 278 / 693 ms | 65.7 us | 6.28 | 8.09 / 0.25 | all_ok, 210 of 210 (3,118,345) |
| r3 | 92,624 | 138.4k | 281 / 712 ms | 66.9 us | 6.20 | 8.36 / 0.25 | all_ok, 208 of 208 (3,062,533) |
| **median** | **92,624** | | | 66.9 us | | | 3 of 3 |

- L comes from scripts/engine/kv_sum.py: the XP lines' build time per included tx over the full blocks, including x3's root wait (1.8-1.9 us/tx), and F's fin_us per tx.
- Against aac906bf3's row (95,422): -2.9%. The A/B below shows the gap is the box, not the code. Block p99 is 693-712 ms against 441-471 ms there; aac906bf3 shows the same p99 on this box (690-731 ms).

**A/B, same box T, after the D1 runs.** aac906bf3 was packed the same way (pack.sh STATE_FILES=xe XE_COLD=disk3 FULL_R3=1 at that commit). Both arms ran under 3c5e8e53a's harness with the arguments above, each arm at its own commit's defaults. Order: aac906bf3, then 3c5e8e53a, for 6 rounds. Unverified (VERIFY=0): the chains are kept, not replayed.

| pair | aac906bf3 tx/s | 3c5e8e53a tx/s | CPU / tx, aac / new | L XP build, aac / new | F fin, aac / new |
|---|---|---|---|---|---|
| 1 | 93,144 | 94,979 | 66.8 / 65.7 us | 8.15 / 8.08 | 0.29 / 0.25 |
| 2 | 93,200 | 93,670 | 66.5 / 66.9 | 8.18 / 8.27 | 0.30 / 0.24 |
| 3 | 92,288 | 94,680 | 66.7 / 66.0 | 8.29 / 8.08 | 0.28 / 0.25 |
| 4 | 92,427 | 97,114 | 67.4 / 64.8 | 8.31 / 7.92 | 0.29 / 0.26 |
| 5 | 92,770 | 97,751 | 67.0 / 64.2 | 8.23 / 7.86 | 0.29 / 0.26 |
| 6 | 91,766 | 96,104 | 67.6 / 65.0 | 8.32 / 8.03 | 0.30 / 0.26 |
| **median** | **92,599** | **95,541** | 66.9 / 65.3 | 8.26 / 8.06 | 0.29 / 0.255 |

- 3c5e8e53a wins every pair, by +470 to +4,981 tx/s. Its leader's build is about 0.2 us/tx lower, and finalize about 0.04 us/tx lower.
- Since it never lost, the filer-off arm (TL_XE_FIN_W=0) was not run.
- aac906bf3 measured 92,599 here against its recorded 95,422 on another AMS box: about 3% of box-to-box spread at 75 GiB. A single-box median near the 100k gate needs an interleaved control to be read.
- Every A/B run is valid: memory.events 0/0/0/0, and the clock gate read 4,060-4,061 MHz.

## xe over disk3 at 10 and 75 GiB, D3_XE=1 against D3_XE=0, the baseline before TL_XE_D3P2 (main aac906bf3, 2026-12-01)

**xe over disk3 includes 97,653 tx/s at 10 GiB and 95,422 at 75 GiB (150k offered, medians of 3), every chain replayed by Rust tempo 1.19.0; the seam's link (D3_XE=1, #978's default) costs nothing measurable against the stub (D3_XE=0: 98,161). xe in memory cannot run either size at 24G.**
Main aac906bf3: #978's seam commits (61d5d9af7, 6965434c2, 27e60ee95) linked but inert, since nothing attaches the seam
until phase 2 (TL_XE_D3P2, not yet built). All arms built at that one commit. One m4-metal-large per size in AMS
(EPYC 9254, msr loaded, xe_box.sh's clock gate 4,060-4,061 MHz on cores 0-7 in every run, all valid). xe_box.sh
d3run (over disk3) and run (in memory), txgen on the node's box (TXGEN_CPUS=8-23,32-47, 4 pipes), 150k offered,
CPUS=0-7, MEM_CAP=24G, COLD=1, cold phase 30 s, N=3 interleaved, every load before every check.

- **d3x1**: pack.sh STATE_FILES=xe XE_COLD=disk3 (D3_XE=1, the default since #978) with TL_XE_SRC=1. **d3x0**: the
  same with D3_XE=0 (the stub). **xem**: xe in memory (xe_box.sh pack STATE_FILES=xe) with 42657e2d2's arguments.
- **Knobs that differ from the 09dcae73 row (xd1, 88,347)**: TL_XE_FULL=2 (xe's default since f5c1d1db8), TXGEN_CPUS
  8-23,32-47 (the default now; 8-23 then), the disk3 view's lean parse and scans (on with xe intake: TL_V2_RDLEAN,
  TL_D3X_VSCAN), D3_XE=1, and every commit between; FULL_R3 and syms as pack.sh's defaults in both. Not an A/B.
- **10 GiB verify**: stock Rust 1.19.0 replayed all 6 over-disk3 chains block by block (rust_import_ok=1, 214-217
  blocks each); disk3's own validator replayed each again through xe_box.sh's fixed d3run path (1707ab778), a
  self-check (VERIFY_SELF=1, import_self=1).
- **75 GiB verify**: Rust 1.19.0 + rr_patch 1a29b37a9babbef6 (RR_INCR=1) on a base marked base_trie_ok=root by
  check-base --root (520939f92: the stored trie's root equals the dump import's, 256 sampled leaves, 0 bad), on a
  second box (the two-box method: the same bloat75gf regenerated there, its dump's sha256 188029a5... equal to the
  load box's; the chains moved with copy_files). 3 of 3 all_ok (214-215 blocks, 3.09-3.14M txs, 884-898 s each).
  The load box's node logs were not kept, so the replays cover every stored block without the finalized-hash
  cross-check; there is no tempolang second check at 75 GiB.
- **Memory** (de9119278's rule): every over-disk3 run valid, memory.events high/max/oom/oom_kill 0/0/0/0,
  workingset_refault_file 0. Every xem run was OOM-killed (exit 137): INVALID(mem: oom=1, anon+shmem 99.3% of the cap
  at 10 GiB, 92.3% at 75 GiB).
- Main's restart canary TL_D3S_XCAN=1 is not red: it was green on main at 796cc9e54 (20 passed, 0 failed, twice).
  It does not touch these throughput rows.
- r3's eviction under the stager (TL_D3_R3_EVICT) is off in these rows. It had a merge-root bug under
  TL_D3_R3_PROV=0, fixed or being fixed; none of these rows ran it.

| 150k offered | Included tx/s (3 runs) | Median | Offered | Block p50 / p99 | CPU / tx | Cores | anon+shmem / file peak | Chain import |
|---|---|---|---|---|---|---|---|---|
| **10 GiB d3x1** | 97,669 / 97,354 / 97,653 | **97,653** | 143.5-147.5k | 277-279 / 435-463 ms | 63.5-64.7 us | 6.2-6.3 | 10.7-10.9 / 13.1-13.2 GiB | Rust all_ok 3/3 |
| 10 GiB d3x0 | 99,428 / 97,172 / 98,161 | **98,161** | 143.2-146.3k | 274-280 / 444-461 ms | 63.4-64.8 us | 6.3 | 10.8-10.9 / 13.1-13.2 GiB | Rust all_ok 3/3 |
| 10 GiB xem | OOM-killed 3/3 | - | | | | | 23.8 GiB (99.3%) | |
| **75 GiB d3x1** | 95,779 / 94,703 / 95,422 | **95,422** | 139.7-143.4k | 278-279 / 441-471 ms | 65.1-66.2 us | 6.2-6.3 | 13.1-13.2 / 14.5 GiB | Rust + rr_patch all_ok 3/3 |
| 75 GiB xem | OOM-killed 3/3 | - | | | | | 22.2 GiB (92.3%) | |

- d3x1 against d3x0 at 10 GiB: -0.5% (97,653 against 98,161), inside the 2% node-level noise: the linked seam is inert.
- From 10 to 75 GiB xe over disk3 keeps 97.7% of its rate (95,422 against 97,653), anon+shmem +2.3 GiB.
- All over-disk3 arms are node-bound: 1.05-1.26M sends refused per run.
- Against 09dcae73's verified xd1 (88,347 at 10 GiB): +10.5%, with the knobs above changed; not an A/B.

## disk3 and xe over disk3, TL_V2_NRUN 0 against 1 at 0e55682b4, N=3 (2026-12-02), Rust-replayed

*Scope: lone validator, tip20 hot shape at 150k offered, bloat75gf, 90 s cold and warm phases. Head 0e55682b4 for every
row, 48+ commits behind main when measured (before TL_X3_HKR, 93d657fd5, and the TL_D3_PWE/PWSEL build-worker
commits): not main's numbers.*

One m4-metal-large (FRA, EPYC 9254, server sv_dexA0qobz5lQV), clock gate 4,060 MHz before and 4,061 MHz after
on cores 0-7, nothing else on the box; the same stage100 load as the 90a9cfd rows below (CPUS=0-7 MEM_CAP=24G COLD=1
TXGEN_PIPES=4 TXGEN_CPUS=8-23 LOAD_ACCOUNTS=1250 --max-pending 0 TL_D3X_LOG=1), arms interleaved d0 d1 x0 x1 for three
rounds. d1-n0 ran under the schedutil governor and was replaced by a rerun (d4-n0); d2-n1's one-instant clock sample
at 60 s read 2,900 MHz on one core (the other seven 4,122-4,125), so the disk3 NRUN=1 row is N=2 without it (its warm
61,877 is inside that range). The memory samples are missing on every run (UNSCORED(mem)); no OOM.

| run | NRUN=0 tx/s cold / warm | NRUN=1 tx/s cold / warm | warm p99 ms 0 / 1 | merge writer bytes/tx 0 / 1 |
|---|---|---|---|---|
| disk3 | 49,934 / 61,841 [49,479-49,990 / 61,608-61,873] | 49,026 / 61,882 [48,754-49,300 / 61,602-62,163], N=2 | 782 / 688 | 2,215 / 1,494 |
| xe over disk3 | 65,535 / 78,178 [65,000-66,435 / 77,522-80,967] | 67,945 / 86,004 [67,632-67,994 / 82,891-87,080] | 818 / 734 | 1,293 / 1,218 |

- **Rust-replayed**: Rust 1.19.0 (sha 697ea978e + rr_patch 1a29b37a9babbef6) replayed all 12 chains block by block
  from a bloat75gf base that passed check-base --root, every header, tx root, sender, gas, receipts root, bloom and
  state root checked: all_ok on every block. disk3 d1-n1 635, d2-n0 627, d2-n1 629, d3-n0 628, d3-n1 637, d4-n0 629;
  xe over disk3 x1-n0 695, x1-n1 728, x2-n0 690, x2-n1 713, x3-n0 689, x3-n1 730 blocks.
- **N per arm**: 3 runs each (d0, x0, x1 arms), 2 for disk3 NRUN=1 (d2-n1 left out on its clock sample); one Rust
  replay per chain. **Memory verdict: unscored on all 12 runs**; no memory samples were kept, so xe_box.sh rescore
  has nothing to rescore ("no samples, rerun"). The +10% warm on xe over disk3 is therefore not a scored win.
- Against the 90a9cfd rows below, the NRUN=0 control moved from 52,191 to 61,841 warm (disk3) and from 41,932 to
  78,178 (xe over disk3), so their +23% and +88% are 90a9cfd's effect, not the current one: at 0e55682b4 NRUN=1 is
  flat on disk3 (merge writer bytes -33%) and +10% warm on xe over disk3.

## disk3 and xe over disk3: the Nonce owner's run rewritten whole and packed (TL_V2_NRUN=1, default since 90a9cfd), N=3 (2026-12-01), measured at 90a9cfd

*Scope: lone validator, tip20 hot shape at 150k offered, bloat75gf, 90 s cold and warm phases. Not a node-vs-node comparison.*

One m4-metal-large at a time (FRA, EPYC 9254, clock gate 4,060 MHz on cores 0-7, nothing else on the box),
stage100 load via scripts/engine/loadprof/run.sh, CPUS=0-7 MEM_CAP=24G COLD=1 TXGEN_PIPES=4 TXGEN_CPUS=8-23
LOAD_ACCOUNTS=1250 --max-pending 0 TL_D3X_LOG=1, bundles of main 90a9cfd (disk3, and STATE_FILES=xe
XE_COLD=disk3), TL_V2_NRUN=0 set for the control, interleaved 0 1 1 0 0 1. Every row valid under the
INVALID(mem) rule (no OOM, anon+shmem 75-81% of memory.max).

| run | NRUN=0 tx/s cold / warm | NRUN=1 tx/s cold / warm | warm p99 ms 0 / 1 | merge device writes, warm KB/tx 0 / 1 | merge device reads, warm KB/tx 0 / 1 |
|---|---|---|---|---|---|
| disk3 | 56,772 / 52,191 [55,519-57,053 / 50,140-53,260] | **58,004 / 64,242** [57,846-58,215 / 63,862-64,402] | 924 / 863 | 2.33 / 1.44 | 2.06 / 0.80 |
| xe over disk3 | 69,346 / 41,932 [68,978-70,694 / 41,738-43,555] | **78,816 / 78,769** [78,017-78,968 / 78,706-79,431] | 5,611 / 1,143 | 2.31 / 1.43 | 3.20 / 0.84 |

- **UNVERIFIED at 75 GiB**: these chains were not replayed. Rust 1.19.0's base import of bloat75gf took 86 min on
  an earlier box and block 1 then rebuilt the whole trie (~35 min), past a box's 2 h; the replay fix that starts
  block 1 from the base's tables (71f292843, rr_patch) landed after these runs. Correctness rests on the 10 GiB
  replays: Rust 1.19.0 replayed every block of a disk3 NRUN=1 chain (bloat10gf, 373 blocks, 5.36M tx), an xe over
  disk3 NRUN=1 chain (417 blocks, 8.06M tx) and a disk3 NRUN=0 control (366 blocks), all_ok (bundles of the same run
  rewrite before rebasing, b77d103).
- What changed: the Nonce precompile's storage (ring and seen set under hashed keys) is 87-89% of each merge's FS
  pages written and read at NRUN=0, all of it dirty every merge; NRUN=1 rewrites it in one pass packed (78k pages a
  merge against 131-153k). docs/engine/disk3.md section 11.
- 100 GiB disk mode (WORKLOAD=disk LOAD_DROP=1, bloat100gfs, N=3): ~750 tx/s in both arms; a merge carries too few
  Nonce writes for the whole-run path (nr_whole 0), so no effect. The device writes ~44 KB/tx in both arms against
  the budget's 11.7, from the stager and its merges, not this owner.

## xe at 400k asked, the row of record at 4d98b0600: TL_XE=3 and TL_XE=4, two-box, Rust-replayed (2026-12-01)

**xe includes 168,590 tx/s at 400k asked (TL_XE=3, +11.4% over 151,339 at 401256e05), 8.1x Rust tempo and 3.2x the in-memory node; TL_XE=4 at the same arguments includes 158,978. The leader's serial path is 4.61 us/tx (XP 3.84 + finalize 0.74).**
Main 4d98b0600: SHARD's stack (general records past the leader's slots, transactions over 512 bytes), IFACE's three
commits and the region-end entry check's seed; not SCHED's landA. The row of record's method (the 401256e05 section
below): one m4-metal-large node box in AMS, txgen on a second m4-metal-large (TXGEN_SSH, 8 pipes, LOAD_ACCOUNTS=625,
TXGEN_CPUS=0-47 on the txgen box), bloat1gf, tip20 hot, node CPUS=0-7, MEM_CAP=24G, cold phase 30 s, N=3 interleaved
(rounds rotating the four arms), gate_mhz 4,060 and valid in every tempolang run.

- **xe**: TL_XE=3 TL_XE_SRC=1 TL_FULL_R3=1 TL_PAR=0 TL_WARM_BUILD=0 TL_XE_ACCTS=262144 TL_RPCW=8 TL_RPC_HOLD=110000
  TL_POOL_PENDING=120000 (42657e2d2's arguments; TL_XE_FULL=2 the default). **xe4**: the same with TL_XE=4.
- **Verifier**: Rust tempo 1.19.0 replayed every tempolang chain block by block (rust_import_ok=1) and a FULL_R3=0
  mpt_mem validator replayed it again (import_ok=1, import_self=0): 9 of 9.
- **Memory** (de9119278's rule): no run is INVALID(mem); memory.events high / max / oom / oom_kill 0 in all twelve;
  workingset_refault_file 0. Peak anon+shmem 16.5 GiB for xe (69% of the cap), 18.2 GiB (76%) for the in-memory node.
- **Leader**: XP (sel + exe + seal + xe_fin_poll) plus the F line's finalize, per transaction, median over full blocks.

| 400k asked | Included tx/s (3 runs) | Median | Offered | Block p50 / p99 | CPU / tx | Cores | cgroup peak | anon+shmem / file peak | Chain import |
|---|---|---|---|---|---|---|---|---|---|
| **xe (TL_XE=3)** | 168,590 / 168,880 / 164,905 | **168,590** | 264.1-265.9k | 168-175 / 415-437 ms | 35.6-36.3 us | 6.0 | 22.9-23.0 GB | 16.5 / 11.7 GiB | Rust all_ok 3/3 |
| xe4 (TL_XE=4) | 158,760 / 159,654 / 158,978 | **158,978** | 252.4-254.1k | 169-170 / 418-469 ms | 36.3 us | 5.8 | 22.7-22.8 GB | 16.5 / 11.5 GiB | Rust all_ok 3/3 |
| in-memory node | 51,670 / 52,127 / 51,918 | **51,918** | 56.2-56.7k | 372-374 / 429-442 ms | 59.3-59.6 us | 3.1 | 23.0-23.1 GB | 18.2 / 10.6 GiB | Rust all_ok 3/3 |
| Rust tempo | 20,623 / 20,894 / 21,367 | **20,894** | 23.5-24.4k | 291-296 / 475-553 ms | 321-332 us | 6.8 | 13.1-13.3 GB | 9.0 / 3.7 GiB | |

| Leader, us per tx | XP | F (finalize) | XP + F |
|---|---|---|---|
| xe (TL_XE=3), 3 runs | 3.80-3.93 | 0.74 | **4.55-4.68** |
| xe4 (TL_XE=4), 3 runs | 3.71-3.77 | 0.75 | **4.47-4.54** |
| 401256e05 (TL_XE=3) | 4.06-4.12 | 0.92-0.93 | 4.98-5.06 |

- Both xe arms are node-bound (2.4-2.7M sends refused). Against 401256e05: +11.4% included, the leader -0.43 us/tx
  (finalize -0.19), block p50 188-191 -> 168-175 ms, CPU 39.2 -> 35.6-36.3 us/tx.
- TL_XE=4 spends less leader time per transaction (4.51 against 4.61) yet includes 5.7% less; its runs took 4% less
  offer (252-254k against 264-266k) at the same refusal count.
- The in-memory node and Rust took everything they were sent; their own intake paced the offer.
- **TL_PIPE check (2026-12-01)**: scripts/harness/tempo turns TL_PIPE on for a bundle packed with PIPE_PROPOSE=1 when TL_PIPE is unset. This row's bundles were packed without it (pack.sh's default, no bin/PIPE), and its xe node logs carry no PP lines: the row ran unpipelined as stated.

## xe in memory on small machines: hot cores counted from the CPU quota (lib/layout.tl, 92c47eb0), Rust-replayed (2026-12-01)

Main a42e1c2f against 92c47eb0 on it (hot cores counted from the cgroup's CPU quota, none held below 6 cores and the leader's alone at 6-7, every pool at least 2). Neither arm sets a worker count in its environment. Bench box: m4-metal-large LON, server sv_ewOM5GjLXNp8E, EPYC 9254, 4,060-4,061 MHz all-core on CPUs 0-7 (xe_box.sh gate before every run). scripts/engine/xe_box.sh run with VERIFY=0, then verify of every chain: bloat1gf, tip20 at 150k offered, cold 60 s, MEM_CAP=24G, TXGEN_CPUS=8-23,32-47, TL_XE=3 TL_XE_SRC=1 TL_FULL_R3=1 TL_WARM_BUILD=0 TL_XE_ACCTS=262144 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000. The 4-CPU rows add cpu.max "400000 100000" to the load cgroup. N=3 per arm, interleaved (main, change, change, main, main, change), three code layouts per arm (TL_TEXT_PAD 0, 192, 384). Every chain was replayed by Rust tempo 1.19.0 (sha 697ea978e6a1914b2740365b293b890f865b9f57: rust_import_ok=1, rust_blocks = verify_n) and imported all_ok by main's STATE_FILES=full validator (FULL_R3=0).

| node | main a42e1c2f, tx/s (3 runs) | median | 92c47eb0, tx/s (3 runs) | median | |
|---|---|---|---|---|---|
| CPUs 0-7, cpu.max 4 CPUs | 92,205 / 93,233 / 93,050 (layout: leader=0 adm=1 pool=2-7 front=2) | 93,050 | 109,333 / 108,879 / 108,675 (nothing held, pool=0-7 front=4) | **108,879** | **+17.0%** |
| CPUs 0-5 (6 cores) | 129,772 / 131,122 / 130,275 (leader=0 adm=1 front=4) | 130,275 | 134,198 / 132,762 / 135,085 (leader=0 front=5) | 134,198 | +3.0%, within noise (N=3; a sub-4% claim needs N>=6 over 4 layouts) |

- Block p50 under the quota: 318-320 ms on main, 271-273 ms with the change; blocks finalized per run 315-321 against 348-349.
- At 8 CPUs without a quota the layout is the same before and after (leader=0 adm=1 front=6), so no row is claimed there; a 4-CPU cpuset holds no core on either arm. 7 cores were not measured.
- docs/TYPES_LEDGER.md "Perf: auto-saturate worker pools" has the rule and the earlier TL_ONLY rows.

## disk3 all-cold at 75 GiB (gas cost model's S1), two-box, Rust-replayed (2026-12-01)

*Scope: lone validator, WORKLOAD=cold (recipients uniform over the dump's holders) at 50k offered, one pipe, 120 s; docs/engine/gascost.md's S1 arm. Not a node-vs-node comparison.*

Box T (m4-metal-large FRA, EPYC 9254, clock gate 4,060 MHz on cores 0-7, nothing else on it) ran
scripts/engine/gascost/run.sh arms 3 S1 on bloat75gf with the disk3 bundle of main 2bb708b (after #934, at
TL_D3_R3_PROV=0, the default then, so not the PROV=3 configuration; CPUS=0-7 MEM_CAP=24G COLD=1, TXGEN_CPUS=8-15,32-39,
LOAD_ACCOUNTS=2000). Its disk3 import took 10 m 15 s. Each chain moved to the hosted Hand, then box T was deleted.
Box R (a second m4-metal-large) imported the dump into stock Rust 1.19.0 (80.9 min), passed
rust_replay.sh check-base --root (stored trie root equal to the import's root, 256 sampled leaves, 0 bad), and
replayed every chain with RR_INCR=1: Rust 1.19.0 (697ea978) + rr_patch 1a29b37a9babbef6, base_trie_ok root.

| run | included tx/s | block p50 / p99, ms | node CPU us/tx | device read B/tx | INVALID(mem) rescore | peak anon+shmem | Rust 1.19.0 + rr_patch replay |
|---|---|---|---|---|---|---|---|
| r1 | 4,507 | 373 / 623 | 495 | 42,818 | VALID (0 oom / oom_kill) | 13.03 GiB (54.3% of the cap) | all_ok, 426 of 426 blocks (566,220 txs) |
| r2 | 4,521 | 373 / 727 | 493 | 42,558 | VALID | 13.05 GiB (54.4%) | all_ok, 426 of 426 (571,077) |
| r3 | 4,518 | 374 / 709 | 493 | 42,546 | VALID | 12.98 GiB (54.1%) | all_ok, 426 of 426 (565,474) |

- **Median 4,518 tx/s [4,507-4,521], verified.** That is 236 Mgas/s, 26% of the 909 Mgas/s gas limit: one full
  all-cold block takes about 2.12 s against its 550 ms slot. r3 restarted 0 times (8 a run at 7c68681, which measured
  2,941 [2,933-3,020] unverified on the same harness); serial build 202 us/tx and root wait 115 us/tx.
- memory.max events (file cache only) 8,088-8,326 a run; refault_file 0.77-0.86M; pgmajfault 129.
- Each replay took 833-838 s, all three in parallel on box R.

## r3: proofs from the workers' tries and where r3's workers run (2026-11-30)

**eth_getProof no longer stops r3: with one proof a second at 50k offered the node keeps 48,106 tx/s (main 24,088), proof p50 1.4 ms (main 526 ms). r3's workers allowed on L's core (TL_FULL_R3_ONL=1, layout.tl's default) beat every other placement at 150k: off L's core -3.65% (N=8 over 4 pads), off L's CCD -5.5% (N=3).**

Proofs. One m4-metal-large (FRA, EPYC 9254), clock gate 4,059 MHz on CPUs 0-7 (server id not recorded).
Producer bundles pack.sh STATE_FILES=xe FULL_R3=1 at main+59d38cb9 (B) and the proofs commit before its port
(a9240422b, H; it later moved its batch word off a control word the sleep/wake commit uses). xe_box.sh run,
TPS=50000, DURATION=60, MEM_CAP=24G, TL_XE=3 TL_XE_SRC=1 TL_FULL_R3=1 TL_FULL_R3_W=4 TL_PAR=0 TL_WARM_BUILD=0
TL_XE_ACCTS=262144 TL_RPCW=8, bloat1gf, cold phase. The proof load: eth_getProof of a genesis TIP-20 token with
three storage keys at latest, once a second over the run. N=3 per cell, interleaved. VERIFY=0 for the timed runs;
H's third proof run replayed by xe_box.sh verify's tempolang verifier: all_ok, 263 blocks (no Rust replay).

| landed tx/s (median of 3) | no proofs | one proof a second | proof p50 / p99 | block p99 with proofs |
|---|---|---|---|---|
| B: proofs stop r3 and catch mpt_mem up on the node thread | 48,023 | 24,088 | 526 / 1,005 ms | 1,140 ms |
| H: proofs from the workers' resident tries | 48,157 (+0.28%, within noise) | 48,106 (2.00x) | 1.4 / 101 ms | 428 ms |

Placement. One m4-metal-large (FRA, server sv_g3PYaRzxJayoz, EPYC 9254), clock gate 4,060-4,061 MHz on CPUs
0-7 before every row; L on CPU 0, admission CPU 1, txgen on 8-23,32-47. One bundle (pack.sh STATE_FILES=xe
FULL_R3=1 of the sleep/wake, WSR and proofs commits before their port) for every arm, xe_box.sh run, TPS=150000,
MEM_CAP=24G, TL_XE=3 TL_XE_SRC=1 TL_FULL_R3=1 TL_FULL_R3_W=4 TL_PAR=0 TL_WARM_BUILD=0 TL_XE_ACCTS=262144
TL_RPCW=8. 25 rows, all valid (memory.events high/max/oom 0/0/0). A screen of 3 interleaved rounds at pad 0,
then A and B over K=4 text pads (TL_TEXT_PAD 0/16/32/48), 2 rounds. The arm-D CPU set came from a mask knob
on the box only (not in the tree). One A row (111,072 tx/s) Rust-replayed: all_ok, blocks 1..332.

| r3 workers on | median landed tx/s | vs A | rule |
|---|---|---|---|
| A: 0, 2-7 (may share L's core; the default) | 109,846 (N=8, K=4) | | |
| B: 2-7 (off L's core) | 105,832 (N=8, K=4) | -3.65% (pads -2.8 to -6.3%, lower in 8 of 8 pairs) | passes N >= 6 over 4 pads |
| D: 6-7, 30-31 (off L's CCD) | 103,895 (N=3) | -5.5%, block p50 +7 ms | >= 4% at N=3 |

Off L's core and its SMT sibling is B's CPU set on this box (L's sibling, CPU 24, is outside CPUS=0-7), so it
had no runs of its own. The deferred root (r3's workers hashing while L executes) is not measured: no
TL_XE_DEFER on main yet.
## xe over disk3: TL_X3_COV after the clean-ring token, a diagnostic A/B (2026-12-01): no default change

*Scope: one m4-metal-small (12 cores: CPUS=0-5, TXGEN_CPUS=6-11), shared with the gate runs for most of the A/B, lone validator, bloat1gf, 150k offered, 60 s cold. A diagnostic, not a row of record.*

**TL_X3_COV stays off by default: within 60 s coverage never completed, so the fill's node reads halved but its time and the included tx/s did not improve.** wip/x3-ring-cov 07f1bad (the token gate on coverage; the nonce tables minted the token by their builder's check on the bench dump: "token 1 0 0"), arms interleaved b1 c1 b2 c2 b3 c3, every chain replayed block by block by Rust 1.19.0 all_ok (270-291 blocks each).

| arm | included tx/s | fill reads / hot tx | fill us / hot tx | slots installed (of 3M) | x3r_cov |
|---|---|---|---|---|---|
| TL_X3_COV=0 b1 / b2 / b3 | 49,722 / 45,103 / 45,876 | 3.01 / 3.01 / 3.01 | 2.274 / 3.079 / 2.532 | - | - |
| TL_X3_COV=1 c1 / c2 / c3 | 45,738 / 43,542 / 42,857 | 1.48 / 1.56 / 1.61 | 2.128 / 1.795 / 1.850 | 2.09M / 1.89M / 1.79M | 0 |

The feeder answered a dump window only every 5-6 blocks (about 35 of 46 windows in ~185 blocks), so the run ended before every slot was held; the earlier row below reached coverage by block ~50 on a box running nothing else. Next: serve the windows faster (more indices a request, or several a block) and A/B again on an m4-metal-large with nothing else on it.

## xe over disk3: x3's ring loaded whole off L's reads (TL_X3_COV=1), a diagnostic A/B (2026-11-30)

*Scope: one f4-metal-small (not the scoreboard's m4-metal-large: none in stock), lone validator, bloat1gf, 150k offered, 60 s cold. A diagnostic, not a row of record; the default stays off until an m4-metal-large N=3 A/B.*

**With TL_X3_COV=1 x3's ring and seen fill on L falls from 1.17-1.32 to 0.22-0.24 us a hot transaction (-82%), its node reads from 2.88 to 0.30 a hot transaction, and block p50 from 342 to 293-300 ms; included tx/s is unchanged (52.5-52.8k: the box's intake bounds it).**
scripts/engine/xe_box.sh d3run, one bundle (pack.sh STATE_FILES=xe XE_COLD=disk3 FULL_R3=1, wip/x3-ring-cov bf0e18c1), run arguments TL_XE=3 TL_XE_SRC=1 TL_FULL_R3=1 TL_PAR=0 TL_WARM_BUILD=0 TL_XE_ACCTS=262144 TL_RPCW=8 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000, arms interleaved b1 c1 b2 c2 (gate 4,642-4,648 MHz). Every chain replayed block by block by Rust 1.19.0: all_ok (265-294 blocks, ~3.2M transactions each). Fill figures are the XP lines' sums over the run's hot transactions; x3r_us is L's time installing the feeder's windows (a one-time cost per epoch).

| arm | included tx/s | hot tx | fill us (us / hot tx) | fill reads (/ hot tx) | slots installed | L's install us | block p50 / p99 |
|---|---|---|---|---|---|---|---|
| TL_X3_COV=0 b1 / b2 | 52,714 / 52,536 | 3.20M / 3.20M | 4.22 s (1.318) / 3.76 s (1.174) | 9.21M (2.88) / 9.21M (2.88) | 0 | 0 | 342 / 428-436 ms |
| **TL_X3_COV=1 c1 / c2** | 52,767 / 52,528 | 3.20M / 3.20M | **0.75 s (0.235) / 0.71 s (0.222)** | **0.99M (0.31) / 0.95M (0.30)** | 2,995,904 / 2,998,289 | 0.25 s / 0.24 s | **293-300** / 423-427 ms |

The remaining fill is the blocks before coverage holds (the feeder's 46 windows, one a block; coverage from about block 50 on, x3r_cov=1 in 239-240 XP lines) and the slots between the tables' pointer and the tip each window reads on L. A correctness run (w14chk, 30 s, TL_X3_STRICT=1 TL_X3R_CHECK=1 TL_D3H_CHECK=1) read every one of 2,289,664 installed slots back from the node at the tip: all equal (x3r_bad=0), Rust all_ok over 125 blocks. The full validator's replay of these disk3 chains stops at block 1, the known block-0 header gap above.
## disk3 merge-I/O switches at 100 GiB on main with TL_V2_NRUN=1 (2026-12-01): the warm gain is gone, defaults stay off

**On main with the packed Nonce run on by default, off's warm tx/s is 57,955 and JOIN, RDCH and FADV together give 57,309, so the +25% below came from the per-page Nonce rewrite that TL_V2_NRUN=1 replaced. The switches still cut device reads ~65% (362 -> 127 B/tx cold) and the stager's warm finalize time 33% (29.5 -> 19.7 s). Cold tx/s is 56,012 against 58,294, within the run spread.** UNVERIFIED: no Rust replay was run. Rows are valid under the memory rule of de9119278 (no OOM, peak anon+shmem 74.4-77.1%). One m4-metal-large in AMS (EPYC 9254, server sv_owPOapy8K0B4x), clock gate 4,059-4,060 MHz. mio_ab.sh, one build at 14a526f7 (main 8c015f9b + the switches), bloat100gf, the same settings as below, N=3 interleaved. Medians, cold / warm:

| metric | off | JOIN+RDCH+FADV |
|---|---|---|
| tx/s | 58,294 / 57,955 (warm 50,350-58,734) | 56,012 / 57,309 (warm 46,071-57,559) |
| seal us/tx | 0.82 / 3.76 | 1.05 / 3.73 |
| stager warm: finalize s summed, longest entry ms | 29.5, 5,198 | 19.7, 2,248 |
| merge median ms | 2,981 / 3,288 | 2,952 / 3,298 |
| merge CPU us/tx (ms a merged layer over the run) | 6.87 / 5.83 (128-133) | 7.01 / 6.16 (125-135) |
| device read B/tx | 362 / 601 | 127 / 200 |
| device write B/tx | 2,873 / 2,702 | 2,916 / 2,642 |
| datadir after the phases (from 64.09 GB) | 81.3-82.0 GB | 81.1-81.6 GB |

## disk3 merge-I/O switches at 100 GiB before TL_V2_NRUN: all three on, then each alone, bloat100gf at 150k (2026-12-01; UNVERIFIED, superseded above)

**With JOIN, RDCH and FADV all on, warm included tx/s rose 46,058 -> 57,464 (+25%; every on run above every off run) and the stager's longest warm entry fell from 11.0 s to 0.55 s. Unverified: no Rust replay was run. These runs predate TL_V2_NRUN=1 (the packed Nonce run, now the default), so both arms rewrote the Nonce owner page by page.** Rows are valid under the memory rule of de9119278: no OOM, peak anon+shmem 74.8-77.6% of MEM_CAP. One m4-metal-large in AMS (EPYC 9254, server sv_dexA0qr88NlQV, performance governor), clock gate 4,060 MHz before every run. scripts/engine/mio_ab.sh, one build at 5d959ef6 (main ad30a07a + the switches), bloat100gf (64.09 GB imported), MEM_CAP=24G, CPUS=0-7, TXGEN_PIPES=4, TXGEN_CPUS=8-23, 90 s cold then 90 s warm, N=3 interleaved, TL_D3X_LOG=1. Medians, cold / warm.

| metric | off | all on |
|---|---|---|
| tx/s | 55,162 / 46,058 (warm 39,286-48,931) | 55,677 / 57,464 (warm 56,620-58,049) |
| seal us/tx | 1.39 / 5.98 | 1.24 / 3.87 |
| stager warm: finalize s summed, longest entry ms, gaps over 1 s, ring waits | 62.5, 11,022, 11, 3,621 | 21.8, 548, 3, 0 |
| merge median ms | 3,454 / 5,635 | 3,732 / 4,684 |
| merge CPU us/tx | 7.42 / 3.69 | 7.75 / 8.37 |
| device read B/tx | 468 / 1,406 | 143 / 282 |
| device write B/tx | 3,418 / 3,616 | 3,245 / 3,038 |
| refault_file (M) | 2.3-2.6 | 0.55-0.81 |
| datadir after the phases | 84.1-84.6 GB | 83.6-83.8 GB |

- Each switch alone, a second interleaved A/B on the same box and import right after the first (N=3, not interleaved with off): FADV 54,194 / 49,700 tx/s (device reads 180 / 732 B/tx, warm seal 10.09 us/tx); JOIN 56,003 / 52,114 (warm seal 7.86, ring waits 0). Neither alone reaches all three together. RDCH has no arm of its own.
- Merge CPU: warm us/tx doubles with all on (3.69 -> 8.37), but over each whole run it is 121-145 ms a merged layer off against 165-168 on, with 20% more layers merged (564-583 against 433-554). A layer carries more transactions at the higher rate (25-29 MB written a layer off, 31 on). So most of the warm jump is merges keeping up inside the window, which off's merges did not (its ring waits). Cold, where neither arm lags, merge CPU is +4% (7.42 -> 7.75). Per layer it is JOIN 131-140 ms and FADV 112-132.
- Before any default: the same arms on current main with TL_V2_NRUN=1 in both, and a Rust 1.19.0 replay of one chain per arm (the two-box method), or at 75 GiB if 100 GiB's import does not fit a box.

## disk3 merge-I/O switches, one at a time against off, bloat75gf at 150k (2026-12-01): no default changes

**At 75 GiB and 150k offered no switch moves included tx/s past the run-to-run spread (off's warm runs span 53.7-64.5k), so all three stay off. FADV (POSIX_FADV_RANDOM on state.v2) cuts device reads 55-65% and major faults ~10x. JOIN (page join under half full) cuts warm seal 52%, FS pages written per slot written 9-25% and the datadir's growth 7%, for 9-14% more merge CPU.** Rows are valid under the memory rule of de9119278: no OOM, peak anon+shmem 74.9-76.6% of MEM_CAP; file cache met memory.max. tx/s is UNVERIFIED: no Rust replay was run. One m4-metal-large in AMS (EPYC 9254, server sv_dmkONWdyo5jL1, performance governor), clock gate 4,059-4,060 MHz before every run. scripts/engine/mio_ab.sh used one build of the landed switches at 4826b3bb (main ad30a07a + JOIN, RDCH, FADV), bloat75gf, MEM_CAP=24G, CPUS=0-7, TXGEN_PIPES=4, TXGEN_CPUS=8-23, 90 s cold then 90 s warm, N=3 interleaved, TL_D3X_LOG=1. Medians, cold / warm.

| metric | off | TL_V2_JOIN=1 | TL_V2_FADV=1 |
|---|---|---|---|
| tx/s | 58,321 / 58,775 | 57,997 / 59,840 | 57,700 / 61,671 |
| seal us/tx | 0.98 / 3.54 | 0.84 / 1.69 | 0.98 / 7.85 |
| stager: finalize s summed, longest gap ms | 37.8, 9,138 / 41.9, 7,923 | 37.7, 8,379 / 41.8, 12,450 | 37.0, 9,113 / 24.0, 2,090 |
| merge median ms | 3,430 / 5,102 | 3,777 / 4,732 | 3,422 / 4,917 |
| merge CPU us/tx | 7.04 / 6.95 | 8.05 / 7.59 | 7.55 / 7.47 |
| merge bytes written / tx | 1,528 / 1,547 | 1,547 / 1,374 | 1,668 / 1,776 |
| FS pages written per slot written | 0.140 / 0.164 | 0.127 / 0.123 | 0.141 / 0.165 |
| device read B/tx | 269 / 1,931 | 239 / 981 | 122 / 682 |
| device write B/tx | 3,399 / 3,535 | 3,273 / 3,094 | 3,501 / 3,321 |
| major faults (run), refault_file (M) | 268-433, 3.4-3.7 | 80-96, 1.6-1.8 | 32, 1.6-2.1 |
| datadir after the phases (from 48.25 GB) | 80.7-81.5 GB | 78.7-79.0 GB | 79.6-80.1 GB |

- FADV's warm seal rose (3.54 -> 7.85 us/tx, one 37 ms seal) while the stager's warm finalize time fell 43% and its longest gap went from 7.9 s to 2.1 s. That needs a profile before FADV is a default.
- TL_V2_RDCH (readers keep unchanged index chunks) was not given its own arm: on the Hand it reads 38-62% fewer chunk pages per view advance. At 75 GiB a merge's ~175k random page rewrites touch ~67% of ~156k chunks, so the model expects at most ~33% fewer.
- An earlier box the same day (one m4-metal-large in FRA, server sv_dexA0qobz5lQV, wip/mio-all 362fb018, scored under the old memory rule and not re-scorable: no anon+shmem samples) ran all switches together with batched merge reads (TL_V2_MRB) and the warmer off. Warm tx/s fell 57,766 -> 50,892. Its N=2 split put that on MRB without the warmer (warm merges 7.5 s against 5.8 s): MRB's ring missed ~40% and the plan phase's reads were not batched, so MRB was parked and is not on main.
- Tiered or LSM merges were evaluated, not built: at this size a merge takes ~1.1M transactions and the Nonce owner's pages are saturated, so tiers gain nothing. The model and counts are on wip/mio-tier.

## xe at 400k asked: the baseline row of record at 401256e05, two-box, Rust-replayed (2026-11-30)

**xe includes 151,339 tx/s at 400k asked (7.2x Rust tempo, 2.9x the in-memory node): node-bound at ~266k offered, its leader busy 5.0 us per transaction (XP 4.1 + finalize 0.9).**
Main 401256e05 (TL_XE_FULL=2 the default). The row of record's method (the f5c1d1db8 section below): one
m4-metal-large node box in AMS, txgen on a second m4-metal-large (TXGEN_SSH, txgen_remote=1), bloat1gf, tip20 hot,
`--max-pending 0`, node CPUS=0-7, MEM_CAP=24G (memory.max 25.77 GB), cold phase 30 s, N=3 interleaved (rounds
rotating the arm order), gate_mhz 4,060 and valid in every tempolang run, memory.events 0 / 0 / 0 in all nine.
At 400k the generator runs 8 pipes over the txgen box's 48 CPUs with LOAD_ACCOUNTS=625 per pipe (load.sh refuses
2 x pipes x accounts over the dump's 10,000 funded senders); 150k-250k used 4 pipes of 1,250.

- Same bundles and node arguments as the f5c1d1db8 row: xe (STATE_FILES=xe FULL_R3=1, TL_XE=3 TL_XE_SRC=1
  TL_FULL_R3=1 TL_RPCW=8 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000 ...), the in-memory node (STATE_FILES=full
  FULL_R3=1), Rust tempo 1.19.0.
- **Verifier**: every tempolang chain replayed by Rust tempo 1.19.0 block by block (rust_import_ok=1 for every
  finalized block) and by a FULL_R3=0 mpt_mem validator (import_ok=1, import_self=0): 6 of 6, and both extra runs below.
- **CPU / tx** and **cores** here are load.sh's counted-window figures (cpu_us_tx, cpu_cores), not the lifetime
  formula of the rows below (which includes startup and drain and runs higher).
- **Leader**: the median over full blocks (> 20) of the XP line's sel_us + exe_us + seal_us + fin_us over its n,
  the leader's serial time per included transaction.
- **Non-reclaimable**: peak anon + shmem + kernel - slab_reclaimable of the node's cgroup, sampled every 0.5 s.

| 400k asked | Included tx/s (3 runs) | Median | Offered | Block p50 / p99 | CPU / tx | Cores | cgroup peak | Non-reclaimable | Chain import |
|---|---|---|---|---|---|---|---|---|---|
| **xe** | 150,607 / 151,339 / 151,693 | **151,339** | 265.3-267.2k | 188-191 / 402-423 ms | 39.2 us | 5.9 | 22.5-22.6 GB | 17.8-17.9 GB | Rust all_ok 3/3 |
| in-memory node | 51,330 / 50,161 / 52,224 | **51,330** | 55.4-55.7k | 364-366 / 459-469 ms | 57.7-58.4 us | 2.9-3.0 | 23.0-23.1 GB | 19.7 GB | Rust all_ok 3/3 |
| Rust tempo | 20,975 / 21,764 / 20,864 | **20,975** | 24.1-25.1k | 290-295 / 486-669 ms | 319-326 us | 6.8-6.9 | 13.2-13.6 GB | 9.6-10.0 GB | |

| xe leader, XP window us per tx (F finalize: next bullet) | XP total | select | execute | seal | xe_fin_poll |
|---|---|---|---|---|---|
| 400k (3 runs) | **4.06-4.12** | 0.014-0.015 | 3.49-3.51 | 0.50-0.55 | 0.008-0.009 |
| 250k, one run (cf250k-xe-r1: 149,863 tx/s) | 4.14 | 0.014 | 3.56 | 0.55 | 0.008 |
| 150k, one run (cf150k-xe-r1: 134,396 tx/s) | 3.46 | 0.014 | 2.88 | 0.55 | 0.008 |

- xe is node-bound: it refused 3.17-3.21M sends at 400k; 250k (one run) is within 1% of 400k, so ~150k is the
  lone-validator ceiling at this commit.
- **Correction (finalize):** the XP line's fin_us counts only xe_fin_poll. The leader's real finalize
  (node_finalized: vt_fin_ovl and the RPC store, the F line's fin_us) runs on its thread between proposals, outside
  the XP window: 0.92-0.93 us/tx in every run here (median over full blocks of F fin_us over the block's txs). The
  leader's serial path is XP + F: **4.98-5.06 us/tx at 400k** (5.12 at 250k, 4.48 at 150k), execution ~70% of it;
  ~160 ms of a ~188 ms block (5.0 us x ~31.9k txs), about 85% of the interval.
- Two-box at 150k includes 134,396 tx/s (one run) against 125,872 on-box at f5c1d1db8 (median of 3): the commits
  and the generator's box both differ, so this is not an A/B.
- The in-memory node and Rust took everything they were sent; their own intake paced the offer.

## xe milestone: the row of record at f5c1d1db8 (TL_XE_FULL=2): 150k on-box, 200k and 250k two-box, Rust-replayed (2026-11-30)

**xe includes 139,478 tx/s at 250k asked (6.45x Rust tempo, 2.64x the in-memory node), 135,692 at 200k and 125,872 at 150k; Rust tempo 1.19.0 replayed every tempolang chain, block by block.**
Main f5c1d1db8 (TL_XE_FULL=2 is xe's default there; not passed). One m4-metal-large node box in AMS (EPYC 9254,
performance governor, loopback NOTRACK), clock gate before every run (xe_box.sh gate_mhz 4,060 on cores 0-7 in every
tempolang run, all valid). xe_box.sh's method: bloat1gf, txgen tip20, `--max-pending 0`, node CPUS=0-7, MEM_CAP=24G
(memory.max 25.77 GB), COLD=1, cold phase **30 s** (X-M4 used 60 s; 30 s lets every run's Rust replay fit the box's
lifetime). Three rounds per offer rotating the arm order, 20 s apart; every load first, then every chain verified.

- **150k**: txgen on the node's box (TXGEN_PIPES=4, TXGEN_CPUS=8-23,32-47).
- **200k and 250k**: txgen on a second m4-metal-large in the same region (load.sh TXGEN_SSH, TXGEN_CPUS=0-31;
  txgen_remote=1 in every row), because one box's txgen tops out near 150k.
- **xe**: STATE_FILES=xe FULL_R3=1 bundle (xe_box.sh pack); TL_XE=3 TL_XE_SRC=1 TL_FULL_R3=1 TL_PAR=0 TL_WARM_BUILD=0
  TL_XE_ACCTS=262144 TL_RPCW=8 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000 (admission process, 4 r3 workers: defaults).
- **in-memory node**: STATE_FILES=full FULL_R3=1 bundle at the same commit, TL_FULL_R3=1 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000.
- **Rust tempo** 1.19.0, same load.
- **Verifier**: xe_box.sh verify on every tempolang chain: Rust tempo's block-by-block replay (rust_replay.sh) of
  every block the run finalized (rust_import_ok=1, rust_blocks = the finalized height), then a STATE_FILES=full
  bundle packed with FULL_R3=0 (mpt_mem roots, not the producer's r3) replaying the same store (import_ok=1,
  import_self=0). 18 of 18 chains pass both.

CPU per transaction is the node's CPU over its lifetime divided by the transactions it included (startup and drain
included). Non-reclaimable: the peak of anon + shmem + kernel - slab_reclaimable in the node's cgroup's memory.stat,
sampled every 0.5 s. memory.events high / max / oom were 0 / 0 / 0 in all 27 runs.

| 250k asked (two-box) | Included tx/s (3 runs) | Median | Offered | Block p50 / p99 | CPU / tx | cgroup peak | Non-reclaimable | Chain import |
|---|---|---|---|---|---|---|---|---|
| **xe** | 139,478 / 139,527 / 136,960 | **139,478** | 188.6-194.3k | 201-206 / 434-447 ms | 48 us | 22.1-22.2 GB | 19.5 GB | Rust all_ok 3/3 |
| in-memory node | 52,852 / 51,966 / 53,049 | **52,852** | 57.7-58.1k | 357-361 / 431-452 ms | 76 us | 23.1 GB | 20.4 GB | Rust all_ok 3/3 |
| Rust tempo | 21,626 / 21,599 / 22,006 | **21,626** | 23.6-23.9k | 291-294 / 476 ms | 338-341 us | 12.6-12.7 GB | 9.0-9.3 GB | |

| 200k asked (two-box) | Included tx/s (3 runs) | Median | Offered | Block p50 / p99 | CPU / tx | cgroup peak | Non-reclaimable | Chain import |
|---|---|---|---|---|---|---|---|---|
| **xe** | 135,692 / 136,627 / 134,631 | **135,692** (6.23x Rust, 2.56x in-memory) | 176.0-177.5k | 204-216 / 428-446 ms | 48-49 us | 22.1 GB | 19.4-19.5 GB | Rust all_ok 3/3 |
| in-memory node | 53,341 / 52,225 / 53,073 | **53,073** | 58.0-59.0k | 360-362 / 433-445 ms | 76-77 us | 23.1 GB | 20.4-20.5 GB | Rust all_ok 3/3 |
| Rust tempo | 22,073 / 21,687 / 21,786 | **21,786** | 23.6-23.8k | 291-294 / 475-476 ms | 338-342 us | 12.4-12.5 GB | 8.8-9.1 GB | |

| 150k asked (on-box) | Included tx/s (3 runs) | Median | Offered | Block p50 / p99 | CPU / tx | cgroup peak | Non-reclaimable | Chain import |
|---|---|---|---|---|---|---|---|---|
| **xe** | 128,417 / 125,872 / 124,843 | **125,872** (5.80x Rust, 2.46x in-memory) | 146.1-147.1k | 228-230 / 428-437 ms | 52-53 us | 21.8-21.9 GB | 19.2-19.3 GB | Rust all_ok 3/3 |
| in-memory node | 51,095 / 50,416 / 51,448 | **51,095** | 55.3-57.2k | 354-356 / 440-463 ms | 82-83 us | 23.0 GB | 20.3-20.4 GB | Rust all_ok 3/3 |
| Rust tempo | 21,720 / 21,291 / 21,832 | **21,720** | 23.8-24.2k | 289-290 / 475 ms | 338-344 us | 12.6-12.7 GB | 9.1-9.3 GB | |

- xe is node-bound at every offer: the generator could not hand it the full ask (146k, 177k and 191k reached it) and
  xe still refused 0.27-0.40M (150k), 0.87-0.94M (200k) and 1.20-1.31M (250k) sends. From 200k to 250k it gains 2.8%.
- The in-memory node and Rust took everything they were sent; their own RPC intake paced the offer (~57k and ~24k).
- Against X-M4 (29a20b37, 60 s cold, 104,642 at 150k on-box) xe gains +20% at 150k at 15% less CPU per
  transaction (52-53 against 62-63 us); the cold phase differs (30 against 60 s), so the comparison is indicative.
- xe is a lone-validator mode (multi-validator networks take TL_XE_MULTI's follower path).

## disk3: the speculative build in a persistent worker (TL_D3_PW=1) against the inline build, one validator (2026-11-30; landed off by default)

*Scope: lone validator, disk3 (STATE_FILES=disk3), txgen tip20, bloat10gf, 150k offered. Not a node-vs-node comparison; the chains were not replayed by Rust or by a follower (tests/node/tlnet/pipe_spec.sh's five validators verified every worker-built proposal on the Hand).*

m4-metal-large FRA2 (EPYC 9254, server sv_w8MVaoAwwN23g), governor performance, 48 busy loops 3,366-3,374 MHz (FRA had no stock).
scripts/storage/run.sh bloat10gf load, CPUS=0-7 COLD=1 (MEM_CAP not applied), TXGEN_CPUS=8-23 TXGEN_PIPES=4 LOAD_ACCOUNTS=1250
--max-pending 0, one binary, arms rotated: d3 TL_D3_FX=0, pw TL_SPEC_LONE=1 TL_D3_PW=1. P-line figures over blocks of 500+ txs.

| runs | d3 cold / warm tx/s, x us/tx | pw cold / warm tx/s, worker x us/tx |
|---|---|---|
| N=3 (wip a524b33) | 50,889, 52,067, 51,197 / 53,305, 53,229, 54,106; 10.60-10.74 | 35,159, 37,199, 38,358 / 40,113, 40,691, 40,060; 10.84-11.31 |
| N=2 (the landed code, 541a77d) | 50,727, 52,235 / 53,900, 54,025; 10.50-10.68 | 37,209, 37,888 / 41,054, 40,296; 10.84-10.91 |

The worker executes at 1.01-1.07x the inline rate (the forked child: 1.64-1.69x), with 0.03 minor faults a transaction (the
child: 2.25), but a lone validator loses 25-28%: the post (21 ms), the worker's job (191-198 ms) and the take (54-57 ms) are
serial on its critical path where the inline build took ~200 ms. Details, perf and the store-side asks: docs/engine/disk3.md
section 12, "The persistent build worker".

## xe over disk3 at 10 GiB: the validator's view parses its tries lean (TL_V2_RDLEAN on with xe intake, 2026-12-01)

**With the index banks serving every advance (TL_D3R_SXOWN), L's view advance at 10 GiB was the meta chain's parse, and
the parse was v2_trie_new's fresh-trie setup. A lean index-only reader (TL_V2_RDLEAN=1, now the default with
TL_XE_SRC=1) skips it: the parse on L falls from 0.42 s to 0.011 s a 30 s run (view advances 0.42-0.49 -> 0.012 s), and
included tx/s show no loss (medians 95,138 -> 95,707, +0.6%, within noise).**
Profile first: perf record -g on the node's CPUs 0-7 for 20 s mid-load (bloat10gf, 150k, main, default knobs; symbols from
the bundle's .syms by scripts/prof.sh's mapping). Of 229 samples under d3x_advance, 227 are in v2_parse and 225 of those in
v2_trie_new, which zeroes each trie's summaries and fills its TT pages (v2_parse writes every TT page right after);
v2_load_chain (the meta pages' reads) is 2. An index-only reader never reads summaries (only the root, commit and fix paths
do), so a lean reader skips both; store/v2.tl's v2_sp halts in a process that made a trie lean.
A/B: one m4-metal-large (AMS), clock gate 4,059-4,060 MHz on every row (msr module loaded), xe_box.sh d3run at a25b12e9
(main plus the knob), bloat10gf, 150k offered, the run arguments of the sections below, TL_V2_RDLEAN=0 or 1, three rounds
interleaved. memory.events 0/0/0, cgroup peak 19.5-20.0 GiB.

| arm | included tx/s (runs) | median | ldm_us (s) | view_us (s) | pre_us (s) |
|---|---|---|---|---|---|
| TL_V2_RDLEAN=0 | 94,413 / 95,138 / 96,983 | 95,138 | 0.42 | 0.42-0.49 | 0.12-0.34 |
| **TL_V2_RDLEAN=1** | 95,707 / 96,715 / 95,612 | **95,707** | **0.011-0.012** | **0.012-0.013** | 0.006-0.012 |

- Rust tempo 1.19.0 replayed the first lean chain block by block, 209 of 209 blocks, all_ok. The other chains were not
  replayed.
- With TL_D3X_VSCAN, TL_D3R_SXOWN and this, the block-begin view advance on L is ~0.004 us/tx at 10 GiB, from 1.05
  (docs/engine/xe_d3_budget.md). The saving here is ~0.14 us/tx, under what N=3 resolves: the row claims the mechanism and
  no loss.

## xe over disk3 at 10 GiB: the mempool process leaves the index banks (TL_D3R_SXOWN on with xe intake, 2026-12-01)

**At 10 GiB the mempool process's reader pinned old generations, so the stager had no free index bank for 7-8 of every ~11 generations and the validator loaded each of those indexes itself, on L. With TL_D3R_SXOWN=1 (now the default with TL_XE_SRC=1) every advance installs a bank: L's index time falls from 0.30-0.31 s to 0.001-0.11 s a 30 s run. Included tx/s show no loss (medians 93,151 -> 94,331, +1.3%, within noise).**
One m4-metal-large (AMS), clock gate 4,060-4,061 MHz on every row. xe_box.sh d3run at main 5a7756b7 (pack.sh STATE_FILES=xe
XE_COLD=disk3 FULL_R3=1, TL_D3X_VSCAN on by default), bloat10gf (SIZE_MIB=10240), 150k offered, TXGEN_PIPES=4
TXGEN_CPUS=8-23,32-47, CPUS=0-7, MEM_CAP=24G, cold phase 30 s, the run arguments of the TL_D3X_VSCAN section below, with
TL_D3R_SXOWN=0 or 1. Three rounds, interleaved (a b, b a, a b). memory.events 0/0/0 on every row, cgroup peak up to 21.5 GiB.

| arm | included tx/s (runs) | median | bank installs / fallbacks | ldi_us (s) | view_us (s) |
|---|---|---|---|---|---|
| TL_D3R_SXOWN=0 | 93,069 / 93,151 / 94,310 | 93,151 | 2 / 8 | 0.30-0.31 | 0.73-0.75 |
| **TL_D3R_SXOWN=1** | 95,754 / 94,331 / 94,292 | **94,331** | 8-10 / 0-2 | 0.001-0.11 | 0.43-0.54 |

- Rust tempo 1.19.0 replayed the first SXOWN=1 chain block by block, 206 of 206 blocks, all_ok. The other chains were not
  replayed.
- What remains of the view advance on L is the meta chain's parse (ldm_us 0.42-0.45 s a run, ~0.15 us/tx), the next cut.
- The saving on L is ~0.1 us/tx, under what N=3 resolves, so the row claims the bank mechanism and no loss, not a gain.
- xe_box.sh's clock gate reads Bzy_MHz through turbostat, which needs the msr module (sudo modprobe msr) and root. Without
  it the gate printed no MHz on two boxes, and show recorded 2,500.
- On xe over disk3 the build child (node/state_disk3_kid.tl d3c_arm) forks only under the shadow (state_disk3_sh.tl), so
  cb0f18586's kept view never runs there: the L line's kclaims stays 0.

## xe over disk3: the validator's view keeps no layer union (TL_D3X_VSCAN, 2026-11-30)

**With xe's intake the validator's v2 view keeps no union of the delta layers (TL_D3X_VSCAN, on by default with TL_XE_SRC=1 since the combined A/B below). A view advance then copies the layers' ids instead of merging every live layer back in at each new generation. The view advances' time on L falls from 1.44-1.89 s to 0.11 s over a 30 s run, and included tx/s rise from 94,622 to 101,191 (+6.9%, N=3 medians).**
One m4-metal-large (AMS, server sv_BDXM5EY8z5rpk, EPYC 9254), clock gate 4,060-4,061 MHz before every run.
scripts/engine/xe_box.sh d3run on one bundle (pack.sh STATE_FILES=xe XE_COLD=disk3 FULL_R3=1, at 371ea7a3), bloat1gf,
150k offered, TXGEN_PIPES=4 TXGEN_CPUS=8-23,32-47, CPUS=0-7, MEM_CAP=24G, COLD=1, cold phase 30 s. Run arguments:
TL_XE=3 TL_XE_SRC=1 TL_FULL_R3=1 TL_PAR=0 TL_WARM_BUILD=0 TL_XE_ACCTS=262144 TL_RPCW=8 TL_RPC_HOLD=110000
TL_POOL_PENDING=120000, with TL_D3X_VSCAN=0 or 1. The arms were interleaved over three rounds (a b, b a, a b). Every
row: memory.events high/max/oom 0/0/0, cgroup peak 18.7-19.7 GiB of 24. The stage times are the "state_disk3 L:" line's
totals over the run's 192 commits.

| arm | included tx/s (runs) | median | view_us (s) | pre_us (s) | commit_us (s) | block p50 / p99 |
|---|---|---|---|---|---|---|
| TL_D3X_VSCAN=0 | 94,622 / 95,830 / 92,872 | 94,622 | 1.89 / 1.56 / 1.44 | 1.06 / 1.56 / 1.14 | 2.21 / 1.40 / 1.72 | 291-301 / 523-579 ms |
| **TL_D3X_VSCAN=1** | 101,191 / 101,649 / 97,745 | **101,191 (+6.9%)** | **0.11 / 0.11 / 0.11** | **0.075 / 0.077 / 0.080** | 1.50 / 1.49 / 1.50 | 287-295 / 428-429 ms |

- Rust tempo 1.19.0 replayed w11-b-1's chain block by block, 207 of 207 blocks, checking every header, tx root, sender,
  gas, receipts root, bloom and state root: all_ok. The node's chain matched the block store (import_chain_ok=1). The
  other five chains were not replayed. The tempolang full validator's import stopped at block 1 with code 0 ("block
  store replay stopped at 1"), a harness gap that is not a state mismatch.
- By the arm's means, view_us per included transaction is ~0.55 -> 0.04 us and pre_us ~0.44 -> 0.03 us (over 30 s at
  each run's tx/s). With the union gone, the advance's remainder is the meta chain (ldm_us 33-48 ms a run) and the
  index (ldi_us ~76 ms, mostly banks).
- With cb0f18586's kept child view (it keeps the validator's view only when that view has a union, so with the knob on
  the child takes the newest view as before), main 44da217aa, the same settings on one m4-metal-large (AMS, 4,060 MHz
  gate every run), three interleaved rounds: TL_D3X_VSCAN=0 92,530 / 92,713 / 94,138 (median 92,713), =1 97,329 /
  96,380 / 97,645 (median 97,329, +5.0%). view_us 1.56-1.75 -> 0.11-0.12 s a run, pre_us 1.14-1.40 -> 0.04-0.10 s,
  commit_us 1.69-1.86 -> 1.51-1.55 s, p99 block 542-607 -> 421-428 ms; memory.events 0/0/0, cgroup peak 18.7-19.3 GiB.
  Rust 1.19.0 replayed the first =1 chain block by block, 204 of 204, all_ok. So the default is on with xe's intake.
- p99 block time drops from 523-579 ms to 428-429 ms. The advances that each re-merged the layers were the long blocks.

## xe over disk3: the store-off-L landing by its knobs on one binary (main bfae3922), and three disk3 knobs (2026-11-30)

**On one binary, the landing's knobs (stager ring resident, fused commit walk, the index banks) take L's page faults from 0.294 to 0.009 a transaction and L from 10.10 to 9.08 us/tx, and included tx/s from 85,469 to 93,182 (+9.0%, N=3). TL_D3X_RING=1024, TL_V3_RT_POP=2 and TL_D3R_SXOWN=1 are within noise (+0.9%, +0.3%, +1.3%); no default changed.**
One m4-metal-large (FRA2, server sv_w8MVaoAwwN23g, EPYC 9254, performance governor, loopback NOTRACK), clock gate
4,060-4,061 MHz before every run. scripts/engine/xe_box.sh d3run at bfae3922 (after f5c1d1db, TL_XE_FULL=2 xe's
default), one bundle (pack.sh STATE_FILES=xe XE_COLD=disk3 FULL_R3=1) for every arm, bloat1gf, 150k offered,
TXGEN_PIPES=4 TXGEN_CPUS=8-23,32-47, CPUS=0-7, MEM_CAP=24G, COLD=1, cold phase 30 s, VERIFY=0; run arguments TL_XE=3
TL_XE_SRC=1 TL_FULL_R3=1 TL_PAR=0 TL_WARM_BUILD=0 TL_XE_ACCTS=262144 TL_RPCW=8 TL_RPC_HOLD=110000
TL_POOL_PENDING=120000. Five arms interleaved, three rounds, the order rotated each round. Every row: memory.events
high/max/oom 0/0/0, no OOM, cgroup peak 17.5-21.1 GiB of 24. L us/tx: the validator's main thread's CPU (/proc, 0.5 s
samples) over the busy blocks' transactions; L faults: that thread's minor faults over the same window; tx/s is
load.sh's (show). "Before" is TL_D3X_RING=0 TL_D3_CFUSE=0 TL_V2_SHX=0 (the ring's punch and populate window, the old
commit walk, no index banks).

| arm | included tx/s (runs) | median | L us/tx (runs) | L faults / tx | block p50 / p99 |
|---|---|---|---|---|---|
| before | 85,394 / 85,469 / 85,595 | 85,469 | 10.10 / 10.14 / 10.08 | 0.293-0.296 | 329-332 / 512-534 ms |
| **after (defaults)** | 93,182 / 94,173 / 92,943 | **93,182 (+9.0%)** | **9.02 / 9.08 / 9.10** | **0.009-0.010** | 297-298 / 520-554 ms |
| defaults + TL_D3X_RING=1024 | 93,998 / 94,029 / 94,167 | 94,029 (+0.9%) | 9.14 / 9.13 / 9.06 | 0.008-0.010 | 294-298 / 511-551 ms |
| defaults + TL_V3_RT_POP=2 | 93,462 / 94,820 / 93,233 | 93,462 (+0.3%) | 9.15 / 9.03 / 9.17 | 0.008 | 295-298 / 518-539 ms |
| defaults + TL_D3R_SXOWN=1 | 94,380 / 94,439 / 92,867 | 94,380 (+1.3%) | 9.04 / 9.04 / 9.29 | 0.007-0.008 | 295-302 / 514-544 ms |

- Rust tempo 1.19.0 replayed the first after-arm chain (w80c-a-1) block by block: 195 of 195 blocks, every header, root, gas and receipts check, all_ok. The other chains were not replayed (the box's lifetime), so their tx/s are UNVERIFIED in show.
- The knob arms' gains are under 2%, below the 3-4% a node-level A/B at N=3 resolves (noise ~2%, layout ~1.4%), so
  they read as within noise; none was run at N>=6 over K=4 layout pads.
- The L line's stages before -> after, us per included transaction over the whole run: d3x_build 0.87 -> 0.17,
  d3x_reclaim 0.24-0.26 -> 0, d3s_commit1 0.36 -> 0.19, d3_commit_to 1.00-1.23 -> 0.44-0.49, d3x_pre 0.07-0.26 ->
  0.44-0.53 (view advances 0.41-0.44 -> 0.51-0.55: with the banks an advance after an adoption waits for the stager's
  bank, up to 250 ms); the five sum 2.80-2.86 -> 1.34-1.38, -1.4 us/tx as expected. hf_us 0.21 either way.
  Over commits 64..128 or 192 (after the open's faults) the L line's minflt is 0.289-0.295 -> 0.0064-0.0071 a
  transaction, and 0.0024 with TL_D3R_SXOWN=1 (its tx/s and L unchanged).
- TL_V3_RT_POP=2 populates 4,881-4,888 MiB at the open (pop_mib; 2,578-2,611 at the default) for +2.2 GiB of cgroup
  peak and no change on L. TL_D3X_RING=1024 adds 0.5 GiB of peak and no change on L.
- The stager ring takes 1,181-1,186 bytes a transaction (stx bytes= over the included transactions): the default at
  bloat1gf's 4,096 MiB record budget, 512 MiB, holds about 15 blocks of 30k transactions (640 MiB at 10 GiB: ~19).
- An earlier N=3 on the same box compared bundles of main 8202b934 and 2fbca997 (72,670 -> 90,512 tx/s, L 11.91 ->
  9.07 us/tx, faults 0.307 -> 0.009 a transaction; both chains Rust-replayed all_ok, 190 and 183 blocks). That base
  predates f5c1d1db, so its tx/s and L are not comparable with this table.

## disk3 against xe over disk3, intake off and on, N=3, Rust-replayed (main 09dcae73, 2026-11-30)

**At 10 GiB and 150k offered, xe over disk3 includes 88,347 tx/s with xe's intake (TL_XE_SRC=1) and 56,296 without it, against disk3's 48,619 (medians of 3); Rust tempo 1.19.0 replayed all nine chains.**
Main 09dcae73, before TL_XE_FULL=2 (f5c1d1db8) became xe's default: xe rows here predate it. One m4-metal-large in AMS
(EPYC 9254, performance governor, loopback NOTRACK), clock gate before every run (cores 0-7: 4,050-4,075 MHz;
xe_box.sh gate_mhz 4,060-4,061, every row valid). scripts/engine/xe_box.sh d3run, bloat10gf, txgen tip20 on the node's
box (4 pipes, TXGEN_CPUS=8-23), 150k offered, CPUS=0-7, MEM_CAP=24G, COLD=1, cold phase 30 s (DURATION=30, so nine
Rust replays fit the box's lifetime). Three rounds rotating the arm order, 20 s apart; every load first, every chain
verified after them.

- **d3**: STATE_FILES=disk3 bundle at its defaults.
- **xd0**: xe over disk3 (pack.sh STATE_FILES=xe XE_COLD=disk3) at its defaults (TL_XE_SRC=0).
- **xd1**: the same bundle with TL_XE_SRC=1 (admission in its own process, the default).
- **Verifier**: xe_box.sh verify: Rust's block-by-block replay (rust_replay.sh) of every block the run finalized, then
  disk3's own validator on a copy of the run's datadir v2 import (VERIFY_STATE=disk3). That second check uses the same
  root engine as the producer, so it ran as VERIFY_SELF=1 (import_self=1): a self-check, not a verification. Rust's
  replay is what verifies these rows.

CPU per transaction is the node's CPU over its lifetime divided by the transactions it included (startup and drain
included).

| bloat10gf, 150k | Included tx/s (3 runs) | Median | Offered | Block p50 / p99 | CPU / tx | cgroup peak | Rust replay |
|---|---|---|---|---|---|---|---|
| d3 | 46,000 / 48,799 / 48,619 | **48,619** | 50.1-54.7k | 285-294 / 437-442 ms | 91-92 us | 17.8-18.2 GB | all_ok 3/3 |
| **xd0** | 57,412 / 55,581 / 56,296 | **56,296** (+15.8%) | 61.3-61.7k | 264-270 / 443-457 ms | 79-80 us | 18.7-18.8 GB | all_ok 3/3 |
| **xd1** | 88,272 / 88,347 / 90,155 | **88,347** (+81.7% over d3, +56.9% over xd0) | 143.7-145.4k | 288-289 / 616-634 ms | 72-74 us | 21.3 GB | all_ok 3/3 |

- memory.max 24 GiB in every run; memory.events high / max / oom 0 / 0 / 0 in all nine.
- d3 and xd0 are bound by the node's own RPC intake: the generator's offer was paced to 50-62k of the 150k asked,
  with no failed sends. xd1 took the offer (144k) and is node-bound (1.45-1.51M sends refused).
- Against X2b's partial run (2d749dc7, N=1-2): d3 45,262, xd0 55,496, xd1 83,019; here 09dcae73 runs 1-7% higher.

## disk3 against xe over disk3, xe's intake off and on: 10 GiB, 150k offered, Rust-replayed (main 2d749dc7, 2026-11-30)

**xe over disk3 includes 83,019 tx/s with xe's intake (TL_XE_SRC=1) and 55,496 without it, against disk3's 45,262, on bloat10gf at 150k offered; every xe-over-disk3 chain replayed by Rust tempo 1.19.0.**
One m4-metal-large in AMS (EPYC 9254, performance governor, loopback NOTRACK), clock gate before every run (cores 0-7:
4,049-4,073 MHz). scripts/engine/xe_box.sh d3run, bloat10gf (SIZE_MIB=10240), txgen tip20 on the node's box, 150k
offered, CPUS=0-7, MEM_CAP=24G, COLD=1, cold phase **30 s** (DURATION=30) so that the Rust replay of every chain
(15-18 min each) fit the box's lifetime. Rounds rotated the arm order, 20 s apart.

- **d3**: STATE_FILES=disk3 bundle at its defaults, VERIFY=0 (not replayed).
- **xd0**: xe over disk3 (pack.sh STATE_FILES=xe XE_COLD=disk3) at its defaults (TL_XE_SRC=0).
- **xd1**: the same bundle with TL_XE_SRC=1 (admission in its own process, the default).

CPU per transaction is the node's CPU over its lifetime divided by the transactions it included (startup and drain
included, so it runs high against a counted window).

| bloat10gf, 150k | Included tx/s | Offered tx/s | Block p50 / p99 | CPU / tx | cgroup peak | Rust replay |
|---|---|---|---|---|---|---|
| d3 (N=1) | 45,262 | 49,799 | 277 / 447 ms | 94 us | 16.8 GB | not run |
| **xd0** (N=2) | 55,862 / 55,130 (mean 55,496, +22.6%) | 60,240 / 60,119 | 272-273 / 452-458 ms | 80-81 us | 17.9 GB | all_ok 2/2 (187 blocks each) |
| **xd1** (N=1) | **83,019** (+83% over d3, +50% over xd0) | 144,379 | 320 / 742 ms | 76 us | 19.6 GB | all_ok 1/1 (186 blocks) |

- d3 and xd0 are bound by the node's own RPC intake: the generator's offer was paced to 50-60k of the 150k asked, with
  no failed sends. xd1 took the full offer (144k) and is node-bound (1.67M sends refused); its block p99 rises to 742 ms.
- No OOM and no node exit in the counted runs.
- N is small: the box expired after the second round (one xd1 and one d3 run per arm missing), and node-level noise
  here is about 2% per run, so read the xd0-d3 gap as roughly 20-25% and xd1's as a single run.
- The first round (d3 46,681, xd0 54,500, xd1 exit 139 at block 11 before any transaction) ran at a commit since
  reverted on main and is excluded; both bundles were rebuilt at 2d749dc7 before round two.
- xe_box.sh verify's tempolang second check reported import_ok=0 (stopped at block 1) on every xe-over-disk3 chain:
  it ran without VERIFY_STATE=disk3, so the full validator saw a different block 0. The Rust replay is the check
  for these rows; a rerun should set VERIFY_STATE=disk3.

## Review finding: admission's balance refresh from the kernel's cache (2026-11-30; measured, not landed)

The finding: at each finalization the leader read each finalized sender's pathUSD balance again from the state
for admission's balance cell (xe_in.tl xin_lref -> xe_seam_node.tl xsn_bal_read: the account, a keccak and a slot
read), right after the kernel had written that balance. Real: on the bench box the refresh (xsa_flush, inclusive)
was 1.16% of L's samples, 0.16 µs/tx at 13.7 µs/tx. Measured on one m4-metal-large (FRA), base bfebaec0 and that
base + the change (both trees from its tarball), xe in memory, TL_XE_SRC=1 TL_RPCW=8 TL_XE=3 TL_FULL_R3=1
TL_FULL_R3_W=4 TL_PAR=0 TL_WARM_BUILD=0 TL_BS_W=1, MEM_CAP=24G, tip20 150k offered on bloat1gf, cold phase 60 s,
xe_box.sh run; tx/s landed from the P lines, L µs/tx from loadprof breakdown.py serial_us_tx, shares from perf -g
on L's thread (25 s a run, every arm). All 21 runs' chains were replayed all_ok, every root checked, by a
STATE_FILES=full verifier packed at the base with FULL_R3=0 and run without TL_FULL_R3. None of its logs has
'state_full: r3 roots'.

| arm (interleaved with base on the same box) | landed tx/s (runs) | L µs/tx (runs) | refresh share of L | refreshes from the cache |
|---|---|---|---|---|
| base bfebaec0 (9 runs) | 71,831 [69,026..72,947] | 13.74 [13.51..14.36] | 1.16% (0.16 µs/tx) | none |
| as proposed: the cache's value taken as refs go back (3) | 71,426 [70,426, 71,564, 72,289] | 13.80 [13.64..13.98] | 1.16% | 0.1% of refs (x3_pubt 4.3M of 4.3M missed) |
| seal-time snapshot per ref (3) | 73,093 [72,430..73,539] | 13.48 [13.38..13.60] | 0.90% (snapshot 0.72%) | 96-98% |
| seal-time snapshot once a seal a sender (3) | 70,265 [67,951, 73,479, 69,366] | 14.09 [13.42, 14.26, 14.59] | 0.33% (0.05 µs/tx) | 96-99% |

- The finding as proposed doesn't work under load. When a block's refs go back (the next proposal's
  xe_fin_poll), the finalized tip is behind the block the cache reflects, so the cache's value is not the
  committed one that xsn_bal_read reads at the finalized tip (voter.tl vt_rewind_rec) for 99.9% of refs. It only
  held on the small lone tests (tests/xe/in.sh).
- The change (branch xe-rv-bal, d2e42da0): at each seal, right after x3_sealed while the cache is that block's post-state (xin_lsealed), the
  leader keeps each sender's balance from its pathUSD cell (once a seal a sender) when the cell is the state's:
  filled this epoch and kept since, with the general segment's writes refreshed by x3_inv; no code, under 2^128, and
  not a fixed account or the fee manager (xe_x3.tl x3_bal_pub). xin_lref publishes that balance when the ref's
  block is the finalized tip (x3_ser_tip, by digest), and otherwise reads the state as before. That leaves
  xsn_bal_read off the refresh path: refresh plus snapshot fell from 1.16% to 0.33% of L (-0.11 µs/tx).
- End to end, the effect is below this box's run-to-run spread. Base L µs/tx spanned 13.51-14.36 over 9 runs, and
  the deduped arm's three runs were 13.42, 14.26 and 14.59, so no tx/s or L µs/tx gain is claimed; the perf share
  is the measurement that resolves it.
- Correctness: TL_XE3_PUBCHK=1 compares every published balance with xsn_bal_read at the refresh and counts any
  difference on the XP line (x3_pbad). The check-mode run of each arm compared 593,873 (per-ref) and 617,208
  (deduped) refreshes; on the box that build still halted on a difference, and no run halted. As the refs go back
  while the cache is the tip's, it also checks the cache against the state in the offline builder:
  tests/node/xe_x3's mix, t15mix, noacct, decoy, cap, evm and r3mix compared 772-1,556 senders each, with 0
  differences. tests/xe/in.sh passed with the check on.
- Not landed: main's 72e6685d (#824) has since taken the keccak and the index lookup out of the same refresh (the record's XR_IDX and xi's XA_BKEY) and removed the leader's seal pass (xin_lsealed) that the snapshot used. Rebasing would add a per-seal pass over the block's refs back onto L, to save only the remaining two state reads. That remainder needs its own A/B against #824 before it is worth the code.

## xe over disk3 against xe in memory at X-M4's settings: the disk tier costs L 4.7 µs/tx (2026-11-30)

One m4-metal-large (AMS, EPYC 9254; clock gate 4,059-4,060 MHz before every run), main 8202b934, scripts/engine/xe_box.sh
defaults (bloat1gf, 150k offered, TXGEN_PIPES=4, TXGEN_CPUS=8-23,32-47, CPUS=0-7, MEM_CAP=24G, cold 60 s), run arguments
TL_XE=3 TL_XE_SRC=1 TL_FULL_R3=1 TL_PAR=0 TL_WARM_BUILD=0 TL_XE_ACCTS=262144 TL_RPCW=8 TL_RPC_HOLD=110000
TL_POOL_PENDING=120000 (admission in its own process by default). xe in memory packed with FULL_R3=1 (its r3 root
workers: an earlier in-memory row of mine, ~70.5k, was packed without them and rooted on L); xe over disk3 packed
STATE_FILES=xe XE_COLD=disk3. Interleaved M D | D M | M D.

| | included tx/s | per block (~28-31k tx): interval, build (exec / root / seal) | verify |
|---|---|---|---|
| xe in memory | **109,204 [103,277, 109,204, 110,054]** | 236-242 ms; 132-134 ms (99-102 / 46-50, r3 wait 23-26 / 25-26) | full validator all_ok 3 of 3; again with an r3-free full validator all_ok 3 of 3 |
| xe over disk3 | **78,987 [78,695, 78,987, 79,060]** (-27.7%) | 322-326 ms; 194-202 ms (150-156 / 25-27 / 38-42) | disk3's replayer all_ok 3 of 3: a self-check (same root engine, VERIFY_SELF=1), not a verification |
| xe over disk3, bloat75gf, cold / warm 60 s each | 69,994 / **71,023** | | (below) |

- A full validator cannot replay disk3 chains until the v0 importer's block-0 header matches v2's (and Rust's); until
  then disk3 rows carry only the self-check.
- bloat75gf: no OOM, cgroup at the 24 GiB cap (page cache), 131 / 438 device bytes per transaction cold / warm, block
  p99 831 / 1,141 ms, L's store reads 0.0007 per transaction: the warm-phase drop of f049e15b (23.8k) is gone.
- L, perf with call chains for 30 s in one more run of each arm (107,346 in memory, 75,808 over disk3): 7.36 against
  12.07 µs/tx. Over disk3 L spends, beyond memory's: the ring and seen fill +1.61 (the same 3 reads per transaction,
  ~70 ns each from xe's cache against ~1 µs through a record-table miss, the nonce tables' lookup and a fill), seal +1.06
  (d3x_build staging the block for the stager, 1.52), block begin +1.05 (the v2 view's advance), finalize and commit
  +1.03 (d3_commit_to 1.21), the general segment +1.06 and x3's nonce and balance puts +0.79 through the record table's
  version chains (d3_slot 2.30, bk_state_sstore 1.36 across those rows), d3_idle 0.85.
- Page faults on L (perf -e page-faults, 30 s): 684,951 over disk3 against 1,745 in memory; 99% in d3x_build writing the
  stager's staging ring (the copy in d3x_put_at 353k, d3x_stage_s 312k): about 0.29 a transaction, most of L's 1.55 µs/tx
  of kernel time.

## xe over disk3 with xe's intake (TL_XE_SRC=1, admission in its own process): no store reads on L, 76.5k at bloat1gf 150k (2026-11-30)

One m4-metal-large (EPYC 9254, clock gate passed: 8 busy cores at 4,060 MHz). Env for every xe arm: TL_XE=3 TL_XE_SRC=1
TL_FULL_R3=1 TL_PAR=0 TL_WARM_BUILD=0 TL_XE_ACCTS=262144 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000 TL_RPCW=6
TL_XE_ADM_PROC=1; 150k offered, 4 pipes, TXGEN_CPUS=8-23,32-47, CPUS=0-7, MEM_CAP=24G, cold phase 60 s. xe in memory:
scripts/engine/xe_box.sh run; xe over disk3: xe_box.sh d3run. Every xe-over-disk3 chain replayed all_ok by disk3's
replayer (xe_box.sh verify VERIFY_STATE=disk3); the full validator cannot take disk3 chains until the v0 importer's
block-0 header is fixed. L's store reads: the XP lines' l_ss / l_sus (386fc444).

| bloat1gf, 150k | included tx/s (runs) | store reads on L per tx, µs/tx | build per block (exec / seal) | verify |
|---|---|---|---|---|
| xe in memory, main 29a20b37 | 70,544 [67,089, 70,544, 71,535] | none | 267-285 ms (235-252 / 26) | full validator, all_ok 3 of 3 |
| xe in memory, main fa3e71b5 | 71,370, 65,635 | none | 268-291 ms (235-256 / 25-29) | not run |
| xe over disk3, 29a20b37 (ce507cee: the nonce tables adopted) | 63,841 [63,841, 66,429, 62,790] | 0.31-0.44, 1.9-2.6 | 254-289 ms (215-249 / 39) | all_ok 3 of 3 |
| xe over disk3, fa3e71b5 (base) | 62,242 [62,242, 62,174, 63,065, 62,518, 61,851] | 0.44-0.47, 2.6-2.8 | 297-300 ms (257-259 / 38-39) | |
| **xe over disk3, cce78930 (x3's ring reads carry their index)** | **76,541 [76,670, 76,416, 76,541]** (+23.0%) | **0.001, 0.01-0.02** | **189-191 ms (147-149 / 39-40)** | all_ok 3 of 3 |

- bloat10gf, xe over disk3: 60,548 [59,844, 60,613, 60,548] at 29a20b37 (all_ok 3 of 3); 73,524 with cce78930 (N=1,
  all_ok). xe in memory does not start there under 24G (OOM at startup).
- The cause: x3's ring fill reads a whole block's ring slots ahead of the committed pointer, often past the nonce-ring
  feeder's window, and disk3's miss answer knew only the committed pointer, so each such ring read went to the store
  (434,156 of 434,157 traced store reads on L were ring slots). Before ce507cee the tables were never adopted at all
  with xe's intake (no "nonce ring" line in the log).
- TL_D3H_CHECK=1 runs (every nonce-table answer read from the store too, a difference halts): ran clean at 29a20b37 and
  with cce78930 (both replayed all_ok); the check halves the rate, so they are not throughput rows.
- No OOM or node exit. The in-memory arm's state root takes 186-204 ms of its build (x3_root) against 20-24 ms over
  disk3's r3; xe over disk3 now builds its block in 190 ms against 268-291 ms in memory on this box.

## xe milestone X-M4 (29a20b37): the verified 100k row (2026-11-29)

*Rust cross-check (VERIFICATION.md): tip20 hot shape, lone validator, bloat1gf, 60 s cold only; the in-memory arms OOM in the warm phase at 24G and xe cannot run public-mix. Not rerun at 29a20b37; the neighbouring trees replay all_ok in Rust. CPU / tx here is the lifetime formula, ~45% high.*

**xe includes 104,642 tx/s at 150k offered, every chain imported by a full validator that computes its roots without r3.**
Main 29a20b37 (admission in a process of its own by default, past the r3 fix 1812e072). One m4-metal-large in AMS
(EPYC 9254, performance governor, loopback NOTRACK), clock gate before every run (cores 0-7: 4,049-4,074 MHz, none
dropped). xe_box.sh's method: bloat1gf, txgen tip20 on the node's box (TXGEN_PIPES=4, TXGEN_CPUS=8-23,32-47),
cold phase 60 s, `--max-pending 0`, node CPUS=0-7, MEM_CAP=24G (memory.max 25.77 GB), COLD=1. Three rounds rotating
the arm order.

- **xe**: `FULL_R3=1 STATE_FILES=xe` bundle; TL_XE=3 TL_XE_SRC=1 TL_FULL_R3=1 TL_PAR=0 TL_WARM_BUILD=0 TL_XE_ACCTS=262144
  TL_RPCW=8 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000 (4 r3 workers, the default; the admission process, the default).
- **in-memory node**: `STATE_FILES=full` at the same commit, its defaults plus TL_RPC_HOLD=110000 TL_POOL_PENDING=120000.
- **Rust tempo** 1.19.0.
- **Verifier**: every tempolang run's block store (LOAD_STORE) replayed block by block, every root checked, twice: by
  xe_box.sh run's own verify (the run's STATE_FILES=full bundle, TL_FULL_R3 only a run argument), and again after the
  load by a STATE_FILES=full bundle packed with FULL_R3=0 (store/state_r3_none.tl: r3 not linked) at 29a20b37 under
  TL_FULL_R3=0. Both: all_ok in 12 of 12 runs, and no verify log contains 'state_full: r3 roots'.

CPU per transaction is the node's CPU over the run divided by (tx/s x 60 s).

| 150k offered | Included tx/s (3 runs) | Median | Block p50 / p99 | CPU / tx | cgroup peak | Chain import |
|---|---|---|---|---|---|---|
| **xe** | 104,082 / 104,642 / 105,022 | **104,642** (2.80x in-memory, 5.03x Rust) | 246-249 / 415-424 ms | 62-63 us | 25.77 GB (memory.max) | all_ok 3/3 |
| in-memory node | 37,324 / 37,352 / 37,449 | **37,352** | 318-319 / 428 ms | 98 us | 25.77 GB (memory.max) | all_ok 3/3 |
| Rust tempo | 20,697 / 20,823 / 21,223 | **20,823** | 290-291 / 475-476 ms | 370-379 us | 14.5-14.7 GB | |

| 50k offered | Included tx/s (3 runs) | Median | Block p50 / p99 | CPU / tx | cgroup peak | Chain import |
|---|---|---|---|---|---|---|
| **xe** | 48,243 / 48,280 / 48,373 | **48,280** | 343-346 / 428-429 ms | 55-60 us | 24.0-24.3 GB | all_ok 3/3 |
| in-memory node | 37,792 / 37,827 / 37,907 | **37,827** | 315-319 / 428 ms | 93 us | 25.77 GB (memory.max) | all_ok 3/3 |
| Rust tempo | 20,650 / 21,184 / 21,824 | **21,184** | 287-290 / 475-512 ms | 357-384 us | 14.7-14.8 GB | |

- No OOM and no node exit in any of the 18 runs.
- Over X-M3b (688a339e, 81,498) xe gains +28% at 150k at 40% less CPU per transaction (62 against 102-108 us); its block
  p50 falls from ~341 to ~248 ms. The 50k row is bound by what one 50k offer delivers.
- xe is a lone-validator mode (multi-validator networks fall back to the current propose path).
- The r3-free re-verify first failed at block 1 (validator exit 8, empty log) in every other run: replays started
  back to back, before the previous replay's validator had released its port. Spaced 20 s apart, all six passed.

### Two-box load: txgen off the node's box (xe at bfebaec0) (2026-11-29)

scripts/storage/load.sh can run txgen on a second box (TXGEN_SSH, bfebaec0): the node binds its RPC and metrics on
every address and each pipeline runs on the txgen box over ssh against the node's address, with the results marked
load.txgen_remote. Two m4-metal-large boxes in AMS on the provider's public network (10 GbE, no private network between
them), the txgen box's sshd key-only and reachable only from the node box, the node's RPC and metrics ports open only to
the txgen box, conntrack off on those ports at both ends (and on loopback), clock gate before every run (cores 0-7:
4,054-4,071 MHz). The same xe run as X-M4: `FULL_R3=1 STATE_FILES=xe` at bfebaec0 (before the 2ec3a3c7 codegen), TL_XE=3
TL_XE_SRC=1 TL_FULL_R3=1 TL_PAR=0 TL_WARM_BUILD=0 TL_XE_ACCTS=262144 TL_RPCW=8 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000,
bloat1gf, 150k offered, 4 pipelines, cold 60 s, node CPUS=0-7, MEM_CAP=24G. On-box: txgen on TXGEN_CPUS=8-23,32-47 of the
node's box; off-box: txgen on CPUs 0-31 of the txgen box. Three rounds alternating. Every chain imported by a
STATE_FILES=full validator packed with FULL_R3=0 and run under TL_FULL_R3=0: all_ok 6/6, no r3 log line.

| 150k offered | Included tx/s (3 runs) | Median | Offered (RPC answered) | Block p50 / p99 | Node CPU / tx | cgroup peak | txgen_remote |
|---|---|---|---|---|---|---|---|
| txgen on the node's box | 103,356 / 104,135 / 104,381 | **104,135** | 145.9-146.8k tx/s | 248-266 / 405-429 ms | 62-63 us | 24.75-24.81 GB | 0 |
| txgen on a second box | 97,111 / 102,704 / 103,683 | **102,704** | 149.1-149.4k tx/s | 302-311 / 419-428 ms | 56-60 us | 24.41-24.86 GB | 1 |

- At 150k both arms are bound by the node, not by txgen: each refuses 2.3-2.8M sends a run at its RPC hold. Off-box
  txgen gets 2% closer to its 150k offer (149.4k against 146.6k), the node spends 7-10% less CPU per transaction without
  txgen on its box, and included tx/s is within run-to-run spread (102.7k against 104.1k; the first off-box run, 97.1k,
  is the outlier). Block p50 rises from ~255 to ~308 ms with txgen off-box.
- So off-box txgen is usable for the rows that need more offer than one box's spare cores generate (the 200k and up
  milestones); at 150k it changes included tx/s by less than its spread.

## Review finding: the general segment's RLP round-trip and strike re-runs cost nothing measurable (2026-11-30; rejected, no change)

Scope: a lone validator, tip20 hot shape, bloat1gf, 60 s cold phase at 150k offered.

Finding (SCHED): `xpp_exec_once` (src-tl/xe/xe_pipe.tl) RLP-encodes the general segment into `xpp_buf` and `vt_decode`s it on every round, even when the segment is empty, and a struck round re-runs from `vt_at`. Proposed: feed `imp_execute` the refs' raw spans, skip when `b == xpp_n`, re-run from a journal mark. Rejected:

- **Skipping an empty segment is not possible.** With `b == xpp_n` the import still runs the block: `xe_hot_put` (src-tl/xe/xe_x3.tl) writes the hot segment's state, receipts and gas inside `imp_execute` and sets the journal mark, and `x3_arm_on` arms it for a segment of 0 too. The encode writes only the bytes it needs (the header and the general items), not 8 MB.
- **Strikes never happen on the bench.** 0 blocks with rounds > 1 and struck = 0 on all 2,091 XP lines of 6 runs, so the `vt_at` re-run path costs nothing here.
- **The round-trip is ~13 us a block.** Measured with a diagnostic bundle that repeats `xpp_block` + `vt_decode` 1,000 more times a round (not committed).

Box: m4-metal-large LON (FRA and FRA2 out of stock), EPYC 9254, 4,059 MHz all-core on CPUs 0-7 (gate). `xe_box.sh run`, MEM_CAP=24G TL_XE_SRC=1 TL_RPCW=8 TL_XE=3 TL_FULL_R3=1 TL_FULL_R3_W=4 TL_PAR=0 TL_WARM_BUILD=0 TL_BS_W=1, bundle `FULL_R3=1 STATE_FILES=xe` at main 9f2bd1fe. Runs w1 (warm-up), b1-b3 (base) and a1-a2 (amplified), with VERIFY=0 because no chain was changed. XP sums are over blocks of 5,000+ txs. L CPU is breakdown.py serial_us_tx.

| run | landed tx/s (show) | tx a block | general a block | exe_us a block | x3_asm_us a block | x3_rest_us a block | L CPU us/tx |
|---|---|---|---|---|---|---|---|
| base b1 / b2 / b3 | 102,383 / 103,533 / 111,116 | 29,270 / 29,139 / 27,422 | 30.3 / 29.2 / 28.2 | 98,683 / 101,367 / 98,294 | 39.8 / 39.3 / 38.5 | 1,000 / 971 / 930 | 7.04 / 7.08 / 7.49 |
| amplified x1,001 a1 / a2 | 106,890 / 105,703 | 27,244 / 27,316 | 27.7 / 27.8 | 109,045 / 108,651 | 13,326 / 13,358 | 14,232 / 14,238 | 7.89 / 7.94 |

One encode and decode costs (13,342 - 39) / 1,000 = **13.3 us a block** of ~28 general txs (~0.48 us a general tx, the header's keccak included). That is 0.0005 us per landed tx: 0.013% of the exe window (~100 ms a block, 3.4-3.6 us/tx), and ~0.0007 of L's 7.0-7.5 us/tx by the CPU delta. The whole stretch from `x3_hot`'s end to the import (`xpp_fp`, assembly, decode and hints: x3_asm_us) is 39-41 us a block (0.0014 us/tx). Feeding `imp_execute` raw spans would need a second, decode-free entry into node/import.tl, for at most that saving.

## Review finding: one hot receipt encoder for x3, x4 and xe_seal (A/B, 2026-11-30)

**Run.** m4-metal-large LON (EPYC 9254), 4,060 MHz all-core on CPUs 0-7 (xe_box.sh gate before every run). Both arms
built on the box from the same tree (main 47b1a659), differing only by the encoder change (wip/xe-rv-rcpt 67b003e9:
x3_tail, x4_zhot and xsl_block's receipts through xe_seal.tl xsl_hhead/xsl_hbase/xsl_htail, before the warm path).
Bundles `FULL_R3=1 STATE_FILES=xe`, scripts/engine/xe_box.sh run with MEM_CAP=24G TL_XE_SRC=1 TL_RPCW=8 TL_XE=3
TL_FULL_R3=1 TL_FULL_R3_W=4 TL_PAR=0 TL_WARM_BUILD=0 TL_BS_W=1, tip20 at 150k offered, bloat1gf, order a1 b1 b2 a2 a3 b3.
Every chain replayed by a STATE_FILES=full validator, every root checked (xe_box.sh verify). Landed tx/s from the P
lines of the busy phase, L's CPU from psamp (breakdown.py serial_us_tx), L's receipts per transaction from the XP
lines' x3_rcpt_ns weighted by n over blocks of 1,000+ transactions.

| arm | load.sh tx/s | landed (P) tx/s | L serial_us_tx | x3_rcpt_ns | import |
|---|---|---|---|---|---|
| A (main) | 105,215 / 102,662 / 112,429 | 109,484 / 106,683 / 116,030 | 7.21 / 6.97 / 7.43 | 287.8 / 297.5 / 298.6 | all_ok 3/3 (342, 327, 366 blocks) |
| B (one encoder, cold) | 117,201 / 111,312 / 111,594 | 121,021 / 114,952 / 115,257 | 7.06 / 7.48 / 7.48 | 326.8 / 338.4 / 319.2 | all_ok 3/3 (357, 363, 365 blocks) |

- Throughput moves with the run, not the arm (A spans 102.7-112.4k); the one cost that follows the arm is L's
  receipts: medians 297.5 -> 326.8 ns/tx (+29 ns/tx, about 0.4% of L's ~7.2 us/tx), the shared encoder writing whole
  logs where x3_tail filled a template.
- The landed change adds xsl_htail's warm path (warm 1: only the per-transaction fields into a buffer that holds a
  tail of the same shape, as x3_tail's template did), which x3_tail uses after its first receipt of each shape.
  Its box rows (a4 c1 c2 ...) were cut off when the box was deleted at 06:47 UTC for the quota and are not reported;
  an interleaved offline builder run on a shared-vCPU Hand (scripts/node-build/bench.sh TXG=1, 80k hot transactions,
  A C C A A C C A) gave x3_rcpt_ns medians 388 (main) and 374 (warm), inside that host's noise.

## xe milestone X-M3b (688a339e) on the bench: import-verified (2026-11-29)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees, bloat1gf, 60 s cold (other settings as below). Not a node-vs-node comparison: xe has not run with peers.*

Every tempolang run's chain imported by a full validator: scripts/engine/xe_box.sh run keeps the node's block store
(LOAD_STORE) and verify replays it block by block in a STATE_FILES=full validator, every root checked. 12 of 12
tempolang runs: all_ok. Main 688a339e (past the r3 fix 1812e072 and the verifier a1b957b51).
Verifier: the STATE_FILES=full bundle of 688a339e (after 9dfdcc94; r3 linked but off: TL_FULL_R3 reached only the load as an xe_box.sh run argument, never the verifier's environment), and no verify log of the 12 contains 'state_full: r3 roots': the roots were computed without r3. Bench box 48: m4-metal-large
AMS, EPYC 9254, performance governor, loopback NOTRACK, clock gate before every run (cores 0-7: 4,049-4,074 MHz, none
dropped). xe_box.sh's method: bloat1gf, txgen tip20, cold phase 60 s, TXGEN_PIPES=4, txgen on the node's box
(TXGEN_CPUS=8-23,32-47), `--max-pending 0`, node CPUS=0-7, MEM_CAP=24G, COLD=1. Three rounds rotating the arm order.

- **xe**: `FULL_R3=1 STATE_FILES=xe` bundle; TL_XE=3 TL_XE_SRC=1 TL_FULL_R3=1 TL_PAR=0 TL_WARM_BUILD=0 TL_XE_ACCTS=262144
  TL_RPCW=8 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000 (4 r3 workers, the default).
- **in-memory node**: `STATE_FILES=full` at the same commit, its defaults plus TL_RPC_HOLD=110000 TL_POOL_PENDING=120000.
- **Rust tempo** 1.19.0 (same load, no chain check: not tempolang).

CPU per transaction is the node's CPU over the run divided by (tx/s x 60 s).

| 150k offered | Included tx/s (3 runs) | Median | Block p50 / p99 | CPU / tx | cgroup peak | Chain import |
|---|---|---|---|---|---|---|
| **xe** | 81,282 / 81,498 / 81,615 | **81,498** (2.16x in-memory, 3.76x Rust) | 339-343 / 428-448 ms | 102-108 us | 25.8 GB (the cap) | all_ok 3/3 |
| in-memory node | 37,706 / 37,810 / 38,280 | **37,810** | 317-321 / 428 ms | 121 us | 25.8 GB (the cap) | all_ok 3/3 |
| Rust tempo | 20,130 / 21,678 / 22,089 | **21,678** | 289-291 / 474-708 ms | 398-432 us | 15.0-15.5 GB | |

| 50k offered | Included tx/s (3 runs) | Median | Block p50 / p99 | CPU / tx | cgroup peak | Chain import |
|---|---|---|---|---|---|---|
| **xe** | 44,810 / 45,266 / 45,425 | **45,266** | 376-377 / 428 ms | 98-99 us | 23.8-23.9 GB | all_ok 3/3 |
| in-memory node | 38,015 / 38,144 / 38,432 | **38,144** | 315-317 / 428 ms | 112-119 us | 25.8 GB (the cap) | all_ok 3/3 |
| Rust tempo | 20,807 / 20,885 / 21,541 | **20,885** | 288-294 / 475-692 ms | 410-419 us | 15.3-15.4 GB | |

- No OOM and no node exit in any of the 18 runs.
- This replaces X-M3a's withdrawn xe rows (below): verified, on a binary past the r3 fix, against the in-memory node at
  the same commit. The 150k median matches the integrator's own verified box run (81,291 against 37,531).
- xe is a lone-validator mode (multi-validator networks fall back to the current propose path); with TL_XE_SRC=1 only
  RPC-submitted and mempool transactions are proposed through xe's source.

## xe over disk3 with xe's intake and admission in its own process, against xe in memory: the disk tier's cost (2026-11-30; DIAGNOSTIC box)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees; xe over disk3 on the dataset and phases given below. Not a node-vs-node comparison: xe has not run with peers.*

DIAGNOSTIC, not a scoreboard row: the only box free (ASH m4-metal-large) ran 2,500 MHz all-core under load with the
performance governor (a BIOS power limit, scaling_max_freq 2.9 GHz, package ~64 W), below the 3,900 MHz rule. Both arms
on that box, same commit (wip/shard-v dfacc0b0: main 94ac7eb2 with TL_XE_ADM_PROC), same env: TL_XE=3 TL_XE_SRC=1
TL_FULL_R3=1 TL_PAR=0 TL_WARM_BUILD=0 TL_XE_ACCTS=262144 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000 TL_RPCW=6
TL_XE_ADM_PROC=1, 150k offered, 4 pipes, TXGEN_CPUS=8-23,32-47, CPUS=0-7, MEM_CAP=24G, cold phase 60 s, interleaved
(mem, d3, d3, mem). xe in memory: scripts/engine/xe_box.sh run; xe over disk3: xe_box.sh d3run (the bundle's TL_V3_PF=4).
L: per-block XP/P lines over the whole run.

| bloat1gf, 150k | xe in memory | xe over disk3 | |
|---|---|---|---|
| included tx/s | 51,499 / 51,258 | 46,512 / 46,610 | **-9.6%** |
| block interval, tx per block (medians) | 483 ms, 26.7k | 505 ms, 26.3k | |
| build per block (execution / seal) | 339 ms (300 / 30) | 333 ms (284 / 45) | |
| L outside the build per block | 144 ms | 174 ms | +30 ms (finalize, commit, block begin) |
| store reads on L (l_ss) | none | 0.49-0.50 slots per tx, 3.66-3.69 µs/tx | inside execution |
| cgroup peak | 23.9 GB | 22.1 GB | |
| verify | all_ok, blocks 1..944 (full validator) | all_ok, blocks 1..292 (disk3 replayer, VERIFY_STATE=disk3) | |

- bloat10gf: xe in memory is OOM-killed at startup under 24G (status 137); xe over disk3 ran 44,906 (511 blocks,
  replayed all_ok by the disk3 replayer).
- Admission in its own process works over disk3: 2.93M admitted, no exit.
- A full validator cannot replay a disk3 chain on the bloat datasets: the v0 import's regenesis builds block 0 with
  state root 7afc5fbe (hash 6bdace00), the v2 import's with 29c39c63 (hash 93e22e3c), from the same node input (G lines
  alike) and the same pre-genesis state root 0e5f58bc. Until the importers agree, disk3 rows are verified by disk3's
  own replayer (every block re-executed through imp_execute, every root checked), which checks x3 against disk3's
  general path but not disk3's store or r3 against the full node's.
  Since fixed: v2's block 0 is Rust tempo 1.19.0's (regenesis writes the new genesis's own header, whose state root is
  that genesis's alloc-only root, over the datadir's state), and v0's took the root of its state alloc instead. v0's
  node input now names the header root in an N line (tests/node/regenesis/run.sh: both importers, both validators and
  Rust agree on block 0's hash and the state root, and the full validator imports a chain built on that block 0).
- The gap's two parts: ~0.5 slot reads per transaction on L that go to the store (in memory nothing misses), and ~30 ms
  a block of disk3's commit, finalize and view advance on L. With TL_XE_SRC=0 the same reads were 0.11-0.16 per
  transaction (386fc444's counters, same box).

## xe node on main ad30a07a: the leader after the prune lane, and where the rest of the node's CPU goes (2026-12-01)

*Scope: lone validator, tip20 hot shape, bloat1gf, 150k offered with txgen on the node's box (CPUs 8-47), TL_XE_FULL=1, 60 s cold. Not a node-vs-node comparison.*

m4-metal-large AMS (EPYC 9254, sv_LqG158BVd0BOg), gate 4,060 MHz; two runs, both chains replayed all_ok by a STATE_FILES=full validator: landed 139,410 / 140,395, node CPU 42.8 / 42.2 us/tx over 5.97 / 5.92 of CPUS=0-7, L 3.77 / 3.72 us/tx (61-63% busy).

**The leader (perf on L, 11.1k samples, 3.77 us/tx).** Nothing left above 0.2 us/tx is repeated work: execution 1.67 (the receipts root xsl_mpt_root 0.41 and the tx root xpp_txroot 0.21, both at keccak's bound since #965; the nonce write x3_put_nonce 0.35: the node state's sstores plus the r3 stream, each written once), finalize 0.82 (rpc_after_block 0.36: kernel 0.08 is first touch of the never-wrapping 6 GiB RPC ring, owned by the static-allocation lane), seal 0.57 (ovl_seal 0.20 after #983's prefetch), broadcast 0.11. keccak256_many 0.65 in all.

**The whole node (perf -a on CPUS=0-7, 76.5k samples, 42.2 us/tx):** eight front workers ~31 us/tx (2.7-4.5 each), admission's process 3.7, L ~3.5, four r3 workers ~4.4 (1.1 each), the rest under 1. In each front worker: ~24-32% sender recovery (ec_recover_batch and its JIT, once per transaction, batches of eight), ~25-33% kernel under fw_send and ~5% under fw_read (loopback TCP to txgen on the same box), parse, hex and keccaks ~10%. strace -c over 6 s per front: ~52-59k sendto and as many recvfrom against ~350-560 epoll_waits, i.e. one send and one receive per connection per loop (fw_dirty, io_uring batching on by default), ~0.5 sends per landed transaction: already the minimum for one answer per request. Admission: xe_adm_one 18%, xai_find_r 8%, xsn_kv_get 6%, kernel ~25% (its loop's waits and the fronts' eventfd wakes, written only when a worker sleeps). r3 workers: futex waits, ~650 a second each, nearly all EAGAIN.

**Where the next node-CPU cut is:** not in pruning repeated work, which the profile no longer shows above 0.5 us/tx of node CPU. The fronts' cost is per request (a send and a receive per connection per loop, and TCP's own cost on loopback) and per signature (recovery once): many transactions per request (JSON-RPC batches or a framed binary ingress, docs/EXEC_ENGINE.md's intake row) is a protocol change, outside this lane.

## xe leader on main 7bf82568: the prune lane's total and the profile (2026-12-01)

*Scope: lone validator, tip20 hot shape, bloat1gf, 150k offered, TL_XE_FULL=1, 60 s cold. Not a node-vs-node comparison.*

m4-metal-large AMS (EPYC 9254, sv_zZOo0lK6OaKQY), gate 4,059-4,060 MHz before every run; a2d472ce against 7bf82568 at text pads 0/1024/2048, interleaved; every chain replayed all_ok by a STATE_FILES=full validator. L CPU 5.20-5.22 -> 4.15-4.19 us/tx (-20%), L busy 81-82% -> 66-67%, landed 138.6-139.4k -> 140.6-141.0k.

**Where L's 4.16 us/tx goes (perf, 12.3k samples; JIT given to its caller):** execution 1.91 (x3_hot 0.83: x3_prep 0.35, of it x3_walk 0.17 and keccak 0.10; x3_keys 0.18; x3_ring_need 0.11 since #967; xe_block_begin -> x3_put_nonce 0.34: its sstores 0.18, the early r3 stream 0.09, its slot-table prefetch 0.12; the receipts root xsl_mpt_root 0.40), finalize 0.95 (rpc_after_block 0.49: receipt-log encoding 0.23, kernel 0.07; vt_at/ovl_open 0.17; mp_seen_n 0.14; ovl_commit 0.09), seal 0.59 (ovl_seal 0.23 self, xpp_txroot 0.20, the block's candidate copy kept on disk before the vote ppc_keep 0.08 kernel), broadcast np_build/pp_cpy 0.11, admission's drain 0.10. keccak256_many under all of it 0.73. Syscalls on L in 8 s: 23,641 clock_gettime, 1,910 futex, 1,844 nanosleep, 1,550 getrusage, 1,542 poll, 377 write (125 us each: ppc_keep's appends).

## xe leader on main 44364cf0: the three cuts stacked, and the profile (2026-11-30)

*Scope: lone validator, tip20 hot shape, bloat1gf, 150k offered, TL_XE_FULL=1, 60 s cold. Not a node-vs-node comparison.*

m4-metal-large AMS (EPYC 9254, sv_gXQvNeYJENzpb), gate 4,060 MHz before every run; a2d472ce (before #873, #878, #895) against 44364cf0, each at text pads 0/1024/2048, order rotated; every chain replayed all_ok by a STATE_FILES=full validator. L CPU 5.18-5.24 -> 4.56-4.65 us/tx (-11 to -12%), landed 135.8-138.0k -> 137.1-138.2k: at 150k offered L is 72-74% busy and no longer the bound.

**Where L's 4.65 us/tx goes (perf, 13.6k samples; JIT samples given to their caller):** execution 2.17 (x3_hot 1.03: x3_prep 0.36, x3_put_nonce 0.32, x3_ring_need 0.31; the receipts root, now xsl_mpt_root, 0.46), finalize 1.06 (rpc_after_block 0.60: receipt-log encoding 0.18, kernel 0.08, the fee-payer field walk rs_txl_fp 0.06, rs_tx_put 0.03, rpool_on_block 0.03; ovl_commit and the rest), seal 0.61 (xpp_txroot 0.26, ovl_seal 0.18), the next block's open 0.18, admission's drain 0.27 (xin_lref 0.22: its balance read puts the lazy head back, bk_state_home_s -> sf_position, 518 of the gate's 538 samples), keccak256_many under all of it 0.76. Syscalls on L in 8 s: 15,089 clock_gettime, 1,984 futex, 1,434 nanosleep, 859 getrusage, 852 poll, 634 madvise.

## xe leader: kept hashes and receipts survive the next seal (2026-11-30)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees, bloat1gf, 150k offered, 60 s cold. Not a node-vs-node comparison.*

**Run.** m4-metal-large FRA (EPYC 9254), 4,051-4,060 MHz all-core on CPUs 0-7 by
xe_box.sh gate (gate_mhz=4060 on every row). Bundles `FULL_R3=1 STATE_FILES=xe`: main bfae3922 (TL_XE_FULL=2 the
default, the refill from sealed records in) against the same commit plus the change (576af97f; landed rebased as
271e0fac). xe_box.sh run with TL_RPC_HOLD=110000 TL_POOL_PENDING=120000 TL_FULL_R3=1 TL_XE=3 TL_XE_SRC=1 TL_PAR=0
TL_WARM_BUILD=0 TL_XE_ACCTS=262144 TL_RPCW=8, arms interleaved (base new x3). Every chain replayed by a
STATE_FILES=full validator, every root checked: all_ok in all 6 runs (381-385 blocks each), memory events 0/0/0.
Rust's replay ran on new1 alone (all_ok, 382 blocks, 1,855 s); the other runs skipped it (VERIFY_TL_ONLY=1), so the rows read TL_ONLY.
L's finalize is the F line's fin_us per transaction over full blocks (XP n >= 1000, block > 20).

**What changed.** mempool.tl's mp_hx kept one block's transaction hashes: sealing block N+1 before N finalized
overwrote N's, so N's finalization refilled them from its sealed records (xe_fin_hx) or decoded and hashed again,
and the RPC store's rs_hx_has missed. mp_hx is now 8 slots keyed by digest, freed after the block's finalization
and RPC store took them; over admission the seal marks which transactions came from the mempool, so finalization
skips an included-set insert and a pool probe for the hot ones. voter.tl's receipts ring grows from 4 to 32 entries
keyed by digest.

| arm | landed tx/s (TL_ONLY) | L finalize us/tx | refills (fhx) | rx / rxhit / hxhit |
|---|---|---|---|---|
| main bfae3922 | 136,866 / 135,851 / 136,737 | 1.039 / 0.970 / 1.004 | 243 / 229 / 226 | (not counted) |
| + kept slots | 136,426 / 135,924 / 136,276 | 0.825 / 0.842 / 0.841 | 0 / 0 / 0 | 0 / 381 / 381 each |

- Finalize on L drops 0.13-0.21 us/tx (-17%) in every pair; landed tx/s within noise (medians 136,737 and 136,276).
  With blocks proposed at once (TL_XE_FULL=2) the next seal lands before most blocks finalize: main's refill ran
  for ~60% of blocks, the ring for none.
- No finalized block was executed again for its receipts (rx=0) and every block's kept hashes were found.
- Earlier A/Bs at main 6abe7071 (before TL_XE_FULL=2) and 24f49b62 (before the refill) read 0.740-0.757 against
  0.598-0.600 and 0.817-0.830 against 0.616-0.629.

## xe leader: finalize takes a sealed block's hashes from its refs (2026-11-30)

*Scope: lone validator, tip20 hot shape, bloat1gf, 150k offered, TL_XE_FULL=1 (blocks proposed at once when full), 60 s cold. Not a node-vs-node comparison.*

A counter build of main (finalize decodes, kept-hash hits and clock reads on the F line) found the pool's one-block
hash slot (mp_hx) missing for 249 of 371 finalizations with TL_XE_FULL=1 (42 of 329 at the default cadence): the next
seal (xe_seal_keep) takes the slot before the previous block finalizes, so vt_fin_ovl decoded the block and mp_txh
hashed every transaction again (6.8M rehashes over the run). 3dea43ab (#783) fills the slot from the sealed block's refs
(XR_HASH), still held until the next xe_fin_poll; the XP line's fhx= counts it (257-263 of 374 per run).

m4-metal-large AMS (EPYC 9254, server sv_zrPm0d4860KOw), gate 4,060 MHz before every run; xe_box.sh run with the
settings of "the RPC store's finalize work pruned" plus TL_XE_FULL=1; main 4b98620e (before #783) against 3c8f3561, the same mechanism with a per-ref ownership check (closed as #815 once #783 landed), each arm at
text pads 0, 1024 and 2048 (one per round), rounds interleaved; every chain replayed all_ok by a STATE_FILES=full
validator.

| round (pad) | main: landed / L CPU / finalize us/tx | head: landed / L CPU / finalize us/tx |
|---|---|---|
| 1 (0) | 115,495 / 5.76 / 1.66 | 115,689 / 5.33 / 1.16 |
| 2 (1024) | 115,371 / 5.71 / 1.64 | 116,098 / 5.34 / 1.16 |
| 3 (2048) | 115,518 / 5.74 / 1.61 | 116,254 / 5.29 / 1.15 |

L does 0.4 us/tx less (-7%); landed is flat to +0.6% because L is 70-75% busy and no longer the bound at 150k.

**The same run's profile of L (perf, main at TL_XE_FULL=1, 5.77 us/tx, JIT samples given to their caller):** execution
2.68 (x3_hot 1.31 of it: x3_ring_need 0.64, x3_put_nonce 0.34, x3_prep 0.34, x3_keys 0.10), finalize 1.42
(rpc_after_block 0.64, receipt-log encoding lz_pend_step 0.43 since there is no idle loop at this pace, the decode and
rehash above 0.39, ovl_commit 0.12), seal 0.85 (receipts root mpt_root 0.65 is in execution; xpp_txroot 0.29,
vt_rewind_to/ovl_home 0.24), the next block's open (vt_at 0.16), admission's drain 0.13 (xin_lref 0.11),
xin_lsealed 0.09. Syscalls on L in 8 s (strace -c): 18,317 clock_gettime (~520 a block, ~0.002 us/tx), 1,171
getrusage, 1,164 poll, 944 futex, 542 madvise, 105 fdatasync.

## disk3: the seal decodes only the header of the block it built (2026-11-30)

*Scope: lone validator, disk3 (STATE_FILES=disk3), txgen tip20, bloat1gf, 150k offered, cold phase. Not a node-vs-node comparison.*

m4-metal-large AMS (EPYC 9254, server sv_w8MVao18eN23g), clock gate 4,060 MHz on CPUs 0-7 before every run.
scripts/engine/xe_box.sh d3run with TL_RPCW=6 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000, main 083e5c20 against the
change on it, each arm built at text pads 0, 1024 and 2048 (one pad per round), rounds interleaved (base/head,
head/base, base/head). P-line figures over the busy phase (P t >= 1000). Each chain replayed all_ok, every root
checked, by disk3's replayer built from the other arm (xe_box.sh verify VERIFY_STATE=disk3 VERIFY_SELF=1: disk3's
replayer roots with r3 like the producer, so the harness labels it a self-check; d3-head-3's first replay exited
at start-up, code 8, before block 1, and passed on a rerun with each build).

| round (pad) | main: landed / seal / build us/tx | head: landed / seal / build us/tx |
|---|---|---|
| 1 (0) | 47,049 / 1.93 / 15.49 | 49,873 / 1.60 / 14.87 |
| 2 (1024) | 48,086 / 1.94 / 15.30 | 48,633 / 1.63 / 15.18 |
| 3 (2048) | 48,301 / 1.94 / 15.35 | 48,278 / 1.61 / 15.13 |

The seal is 0.31-0.34 us/tx cheaper in every round (-17%) and the build 0.17-0.62; landed tx/s is within noise
(medians 48,086 against 48,633). The serial thread's psamp samples did not match the disk3 run's thread, so there is
no L-CPU figure for these runs.

## xe leader: the RPC store's finalize work pruned (2026-11-30)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees, bloat1gf, 150k offered, 60 s cold. Not a node-vs-node comparison.*

**Run.** m4-metal-large FRA (EPYC 9254, server sv_ewOM5GjbnNp8E), 4,059-4,060 MHz all-core on CPUs 0-7 by
xe_box.sh gate before each run (the first two runs' gates were not recorded), txgen on the same box
(TXGEN_CPUS=8-23,32-47). Bundles `FULL_R3=1 STATE_FILES=xe`: main dc9da2e0 against the two commits on it
(hash once: 2fd13409; hash once and read lazily: 6cb0d587; landed squashed as 2735524c). xe_box.sh run with MEM_CAP=24G
TL_XE_SRC=1 TL_RPCW=8 TL_XE=3 TL_FULL_R3=1 TL_FULL_R3_W=4 TL_PAR=0 TL_WARM_BUILD=0 TL_XE_ACCTS=262144 TL_BS_W=1
TL_RPC_HOLD=110000 TL_POOL_PENDING=120000 (admission in its own process, the default), rounds rotating the arm
order, N=3 each. Every chain replayed by a STATE_FILES=full validator, every root checked: all_ok in all 16 runs.
L's figures over the busy phase (P lines with t >= 1000): finalize = F fin_us per tx, CPU = psamp's serial thread.

**What was redundant (counted).** node/rpc.tl rpc_after_block decoded the finalized block, copied it into its ring
and decoded the copy again, then re-encoded every transaction and keccaked it for its hash, though xe_seal_keep
(pr_hx_seal, pp_hx_arm on the other paths) had already left those hashes in the pool's mp_hx keyed to the digest.
Counters on a lone xe validator with the env above (tests/node/pipe_devnet, tests/xe/lat_send.sh, 350
transactions): per block 2 decodes and 350 of 350 hashes recomputed; after, 1 lazy decode (transactions kept as
their bytes, a 0x76 one decoded only when its fee payer field is not empty) and 0 hashes (350 copied).

| default cadence | landed tx/s (load.sh) | L CPU us/tx | L busy | L finalize us/tx | txs/block |
|---|---|---|---|---|---|
| main dc9da2e0 | 114,878 / 102,392 / 111,768 | 7.18-7.53 | 80-91% | 2.80-3.20 | 27.2-29.1k |
| hash once | 104,911 / 102,558 / 102,906 | 5.52-5.55 | 63-65% | 1.10-1.12 | 30.7-30.9k |
| hash once, lazy decode | 105,295 / 102,920 / 102,886 | 5.25-5.35 | 60-62% | 0.81-0.84 | 30.7-30.9k |

| TL_XE_FULL=1 (cut when full) | landed tx/s (load.sh) | L CPU us/tx | L busy | L finalize us/tx | txs/block |
|---|---|---|---|---|---|
| main dc9da2e0 | 111,722 / 112,526 / 111,450 | 7.44-7.56 | 90-92% | 3.20-3.25 | 27.3k |
| hash once, lazy decode | 116,810 / 116,019 / 116,843 (+4.6%) | 5.71-5.76 | 74-75% | 1.67-1.73 | 27.4-27.6k |

- L does 1.8-2.2 us less CPU per transaction (-24 to -29%); finalize goes from ~3 to under 1 us/tx at the default
  cadence.
- At the default cadence the faster leader lands no more: its blocks reach the 8 MiB cap (31,890 tip20
  transactions) and the pacer (node/val_glue.tl vg_pace_wait: due = parent timestamp + 400 ms - min(last build,
  200 ms)) then waits up to ~150 ms, so its busy-phase interval is ~288 ms against main's ~235 ms, where the slower
  leader is never paced. A faster leader is paced longer: every cut on L measures as no gain at the default
  cadence until blocks are proposed at once when full (TL_XE_FULL=1, 4a86801d, opt-in), where the same change lands
  +4.6% and L is no longer the bound (74-75% busy).
- With TL_XE_FULL=1 finalize reads 1.7 us/tx rather than 0.8: b6154f5e encodes the receipts' logs from the idle
  loop, and with no pacing there is no idle time, so the next rpc_after_block finishes them (lz_pend_finish)
  inside the F line's time (not checked by a profile).

## xe leader at ~105k: build vs finalize (main 386fc444 + 4619a824, 2026-11-30)

*Rust cross-check (VERIFICATION.md): the same tree measures 116,265 / 112,148 / 112,147 by load.sh (N=3, 422257c8 box); quote 112k, not the busy-window 113.7k. Chains replay all_ok in Rust 1.19.0.*

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees, bloat1gf, 60 s cold (other settings as below). Not a node-vs-node comparison: xe has not run with peers.*

**Run.** m4-metal-large FRA (EPYC 9254), 4,060 MHz all-core on CPUs 0-7 (xe_box.sh gate, before and after), txgen on the same box
(TXGEN_CPUS=8-23,32-47). Tree: main 386fc444 (past 1812e072's r3 fix) merged with 4619a824 (TL_XE_ADM_PROC=1, not
on main yet; a clean merge). Bundle `FULL_R3=1 STATE_FILES=xe`, scripts/engine/xe_box.sh run with MEM_CAP=24G
TL_XE_SRC=1 TL_XE_ADM_PROC=1 TL_RPCW=8 TL_XE=3 TL_FULL_R3=1 TL_FULL_R3_W=4 TL_PAR=0 TL_WARM_BUILD=0 TL_BS_W=1
TL_RPC_HOLD=110000 TL_POOL_PENDING=120000, tip20 at 150k offered, bloat1gf, DRAIN_TIMEOUT=20 (after the phase only).
Three runs s1 s2 s3, each with perf record of L's thread only (`perf record -e cycles -g -F 999 -t <validator main
thread>`, 25-27 s from 20 s after the RPC answers, inside the busy phase) and psamp. Per-tx stage figures from the
P, XP and F lines of the busy phase (the run of consecutive blocks with 1,000+ txs and b >= 20 ms, ~60 s); L's CPU
from psamp's serial thread (breakdown.py's serial_us_tx, same window) and, for the table, over the perf window.
Functions from the bundle's syms (`^[0-9a-f]{8,} ` lines; budget lines skipped), callchains by frame pointer (2.6%
of samples end in JIT code without a caller; counted as other). us/tx of an item = its share of L's samples x L's
CPU per landed tx over the perf window.

| run | landed tx/s (P, busy phase) | load.sh tps | txs/block | L CPU us/tx (busy / perf window) | L R state | import |
|---|---|---|---|---|---|---|
| s1 | 113,096 | 109,266 | 28,492 | 7.27 / 7.75 | 86% | all_ok, 861 blocks |
| s2 | 114,267 | 110,522 | 27,364 | 7.52 / 7.69 | 91% | all_ok, 870 blocks |
| s3 | 113,668 | 110,064 | 27,347 | 7.57 / 7.74 | 90% | all_ok, 896 blocks |

Import: xe_box.sh verify after each run, the chain replayed by a STATE_FILES=full validator (r3 off, packed from the same tree) with every root checked.

L is the bound: R 86-91% of the phase, the rest r3's root wait (futex, 7-9%) and poll; P pace_ms 0.12-1.5 us/tx.

**Per block (ms) and per tx (us), medians of s1-s3.**

| stage (field) | ms/block | us/tx |
|---|---|---|
| build window (P b), of it: | 134.2 | 4.91 |
| - exec window (XP exe_us) | 101.1 | 3.67 |
| -- x3 records prep (x3_prep_ns) | 10.6 | 0.38 |
| -- x3 fill without prep (x3_fill_ns - prep; ring fill x3_rfill_us 0.43) | 13.1 | 0.48 |
| -- kernel + keys (x3_k_ns) | 9.2 | 0.33 |
| -- emit (x3_emit_ns, receipts x3_rcpt_ns 0.30 in it) | 21.5 | 0.77 |
| -- roots (P root_us): receipts root on L, r3 wait (x3_r3w_us) | 45.7 | 1.67 (wait 0.87) |
| - seal (P seal_us) | 26.8 | 0.98 |
| broadcast (P send_us) | 2.5 | 0.09 |
| finalize (F fin_us) | 88.3 | 3.23 |

**Where L's CPU goes (perf, 22.4k samples a run).** BUILD (under node_propose) 52.3-52.6% = 4.05 us/tx, FINALIZE
(under node_finalized) 41.6-41.8% = 3.23 us/tx, admission's drain on L (node_intake) 2.2% = 0.17, consensus, poll
and unwound 3.5-3.6% = 0.27. Items, medians (us/tx, share of L's samples; per run in brackets):

| # | item | phase | us/tx | share | owner |
|---|---|---|---|---|---|
| 1 | receipts root: trie_root over the block's receipts (mpt_root, keccak) | build | 0.69 (0.69/0.67/0.68) | 8.8% | node/import.tl, store/mpt.tl |
| 2 | RPC store: the finalized block decoded twice (rpc_after_block, rs_decode) | finalize | 0.68 (0.68/0.67/0.68) | 8.8% | node/rpc.tl |
| 3 | x3 ring and seen fill (x3_ring_need) | build | 0.52 (0.53/0.52/0.52) | 6.8% | SCHED (xe_x3) |
| 4 | RPC store: each tx's hash (rs_tx_hash keccak) | finalize | 0.48 (0.50/0.46/0.48) | 6.2% | node/rpc.tl |
| 5 | RPC store: each tx re-encoded to hash it (enc_tx_2718, enc_field) | finalize | 0.47 (0.46/0.47/0.49) | 6.1% | node/rpc.tl, node/codec.tl |
| 6 | x3 emit: nonce, seen, ring and balance writes (x3_put_nonce, x3_put_bal, x3_tail) | build | 0.44 (0.44/0.43/0.44) | 5.7% | SCHED (xe_x3; store/state.tl writes) |
| 7 | RPC store: the receipts' logs staged (lz_stage_block) | finalize | 0.41 (0.41/0.41/0.41) | 5.3% | node/rpc_logz.tl |
| 8 | x3 records prep (x3_prep: walk, t76 decode, keccak) | build | 0.36 (0.35/0.36/0.36) | 4.6% | SCHED (xe_x3) |
| 9 | block decoded again for the mempool's removal (vt_decode_s) | finalize | 0.34 (0.35/0.34/0.34) | 4.5% | node/voter.tl |
| 10 | state back to the committed head at seal (vt_rewind_to: ovl_home, sf_position, sf_put) | build | 0.32 (0.32/0.31/0.32) | 4.1% | node/voter.tl, node/state_full.tl |
| 11 | tx root (xpp_txroot, xsl_hash keccak) | build | 0.32 (0.32/0.31/0.32) | 4.1% | ADMIT (xe_pipe, xe_seal) |
| 12 | mempool removal (mp_seen_n/mp_include, mp_txh keccak) | finalize | 0.27 (0.27/0.27/0.27) | 3.5% | node/mempool.tl |
| 13 | RPC store: record copies and tx index (rpc_after_block, rs_tx_put) | finalize | 0.26 (0.26/0.27/0.26) | 3.4% | node/rpc.tl, node/rpc_store.tl |
| 14 | overlay seal (ovl_seal) | build | 0.19 (0.19/0.19/0.19) | 2.5% | node/state_full.tl |
| 15 | admission's drain on L (xin_drain: xsa_pump, xsn_bal_fill) | intake | 0.17 (0.17/0.17/0.17) | 2.2% | ADMIT (xe_in, xe_src_adm, xe_seam_node) |
| 16 | overlay commit (ovl_commit: sf_compact, sfh_file) | finalize | 0.17 (0.17/0.17/0.17) | 2.2% | node/state_full.tl |
| 17 | x3 keys (x3_keys keccak) | build | 0.15 | 1.9% | SCHED (xe_x3) |
| 18 | receipts (imp_receipt_tail, imp_keep_tx) | build | 0.14 | 1.9% | node/import.tl |
| 19 | block assembly (xpp_block) | build | 0.12 | 1.6% | ADMIT (xe_pipe) |
| 20 | broadcast (np_bcast_skip, rv_store) | build | 0.12 | 1.6% | net/peers.tl, net/resolver.tl |
| 21 | overlay open at the parent (pr_at_parent: ovl_open, sf_position) | build | 0.11 | 1.5% | node/propose.tl, node/state_full.tl |
| 22 | sealed block kept for admission (xe_fin_keep: xin_lsealed, xsn_kv_put) | build | 0.10 | 1.3% | ADMIT (xe_in, xe_seam_node) |
| 23 | kernel (xe_tx) | build | 0.09 | 1.1% | SCHED (xe_kern) |
| 24 | r3 stream at emit (sr3_early) | build | 0.08 | 1.1% | ROOTS (state_r3) |
| 25 | overlay open at finalize (vt_at) | finalize | 0.08 | 1.0% | node/voter.tl, node/state_full.tl |

**FINALIZE (88 ms a ~27.4k-tx block, 3.23 us/tx) is:** the RPC store's keep of the block (node/rpc.tl
rpc_after_block, 2.30 us/tx, 30% of L): it decodes the block, copies it into its ring and decodes the copy again
(0.68), re-encodes every transaction and keccaks it for its hash (0.95), stages the receipts' logs (0.41) and writes
the tx index (0.26); the mempool's removal (0.61): mp_seen_kept finds no kept hashes under xe, so vt_fin_ovl decodes
the block once more (0.34) and hashes every transaction again (mp_txh, 0.13) before mp_include (0.14); the overlay's
commit (ovl_commit 0.17) and open (vt_at 0.08). The block store's write is not on L (TL_BS_W=1: bs_put 0.4% of L's
samples, under the vote's persist) and consensus bookkeeping inside finalize is under 0.05 us/tx. The same block is
decoded three times on L at finalize and every transaction's hash is computed three times (tx root, RPC store,
mempool), besides admission's.

**BUILD (4.05 us/tx of CPU, plus the r3 wait 0.87 off CPU):** x3 (records prep, fill, kernel, keys, emit, r3 stream) 1.64,
the receipts root 0.69, seal 0.95 (state back to the committed head
0.32, tx root 0.32, overlay seal 0.19, block assembly 0.12), receipts 0.14, the open at the parent 0.11, admission's
keep of the sealed block 0.10, broadcast 0.12, the rest (x3_hot's own code, selection, small items) ~0.3.

What this shows for L's ~1 us/tx goal: about 2.9 us/tx of finalize (the RPC store's keep and the mempool's
removal) recompute what L or admission already had (the decoded block, the tx hashes, the receipts' logs); moved off
L (the RPC writer, TL_RPCW) or fed from what the build kept, L's CPU would be ~4.8 us/tx. Not measured here: an arm
without perf (each run had perf attached; the busy-phase CPU 7.3-7.6 us/tx is in line with SHARD's 7.9).

## TigerBeetle's ideas against xe's kernel: the prefetch phase rejected, one core kept (2026-11-30)

*Scope: offline kernel benches, and node rows as a lone validator, tip20 hot shape, two tokens, pathUSD fees, bloat1gf, 60 s cold. Not a node-vs-node comparison: xe has not run with peers.*

Analysis and the TigerBeetle source references: docs/engine/xe_tigerbeetle.md. Scripts: scripts/engine/xe_tb.sh (kern, par, node, tb). Box C: m4-metal-large FRA (EPYC 9254), performance governor, 4.035 GHz all-core / 4.134 GHz one core (memlat freq), 2 MiB pages, tree main 386fc444 (past 1812e072's r3 fix) plus this change's bench driver and scripts (no src-tl change outside src-tl/xe/drivers). Every config interleaved round by round, N=3, medians, ranges within 3% unless noted. Superseded first runs on main 0d54265 (before 1812e072; none of these binaries links r3): box A (FRA, 4.03 / 4.14 GHz) agreed within 2% in the kernel, 5% for the shards and 3% in the node; box B (FRA2, the same CPU held at 2.49 GHz by its firmware: acpi-cpufreq, scaling_max_freq 2.9 GHz) at 1.5-1.6x the times, every conclusion the same. TigerBeetle ran on box A (its binary does not depend on the tempolang base) and on box B.

**Kernel: xe_batch's rolling prefetch (pf 8) against TigerBeetle's prefetch phase** (xe_kernbench ALGO 1: each window prefetched whole, then run; ALGO 2: the next window's phase before the current one runs), CPU 2, 1,000,000 transfers, ns/tx, box C [box B, 0d54265]:

| accounts | pf 8 | pf 16 | phase 32 | phase 256 | phase 8,192 | phase 20,480 | phase 102,400 | overlapped 256 |
|---|---|---|---|---|---|---|---|---|
| 20,000 | 84.9 [138.8] | 85.8 [146.8] | 149.1 [209.4] | 150.0 [209.1] | 185.6 [251.8] | 200.7 [265.5] | 206.5 [278.0] | 148.8 [209.7] |
| 1,000,000 | 109.5 [167.5] | 110.7 [174.4] | 196.9 [266.4] | 195.4 [262.3] | 222.6 [290.4] | 225.6 [287.3] | 231.8 [306.7] | 195.2 [261.5] |
| 10,000,000 (2^24 layout) | 157.8 [224.6] | 157.6 [227.1] | 237.7 [311.5] | 236.1 [307.2] | 256.8 [317.4] | 263.1 [323.0] | 272.4 [356.9] | 235.9 [308.4] |

Same outcomes in every config (1,000,000 OK). User instructions per transfer at 20,000 accounts (deterministic, the same on every box): 1,563.7 with pf 8 or 16, 1,567.8-1,572.4 with a phase. DRAM on box A: 115.2 ns a dependent load, 126.5 ns with 16 chains in flight, 195.9 with 32 (memlat chase, 4 GiB, 2 MiB pages).

**TL_XE=3 in the offline builder** (scripts/node-build/bench.sh XE_PIPE=1 XE=3 TXG=1 on CPU 4; TL_XE3_KB=W from scripts/engine/xe_tb_x3.py's patch of a copy of the tree), x3_k_ns (kernel loop and keys, ns per hot transfer; per-round values for the 20,000-transfer blocks), box C [box B, 0d54265]:

| blocks | main | patched, off | W=256 | W=4,096 | W = the block |
|---|---|---|---|---|---|
| 4,000 (1,000 accounts x 48) | 218 [368] | 218 [369] | 216 [367] | 219 [372] | 219 [372] |
| 20,000 (2,000 accounts x 50) | 225: 220, 225, 225 [377] | 225: 223, 225, 226 [376] | 222: 221, 222, 222 [382] | 228: 227, 228, 228 [386] | 230: 228, 230, 230 [386] |

x3_fill_ns 8,218-8,263 [13,782-13,987] in every arm (7.9 [13.1] us of it the v0 records' sender recovery); builder tx/s 80.5-81.8k [41.7-45.5k]; every arm's chain byte-identical to main's, all_ok=1 on the full validator's import.

**Sharded kernel** (xe_par_block, contiguous ranges, CPUs 0-11, 0-5 one CCD; xe_ser_block on the same blocks; 20 timed blocks after 3; no block flagged), wall ns/tx (speedup; core ns/tx = wall x P), box C:

| accounts | block | serial | P=1 | P=2 | P=4 | P=6 | P=8 | P=12 |
|---|---|---|---|---|---|---|---|---|
| 20,000 | 8,192 | 112.1 | 224.8 | 134.0 | 69.9 | 50.0 (2.24x; 300) | 78.4 | 54.7 (2.05x; 656) |
| 20,000 | 20,000 | 99.4 | 217.8 | 126.1 | 67.0 | 45.8 (2.17x; 275) | 67.3 | 46.7 (2.13x; 560) |
| 20,000 | 32,768 | 92.4 | 210.4 | 126.5 | 66.5 | 45.1 (2.05x; 271) | 63.6 | 42.4 (2.18x; 509) |
| 1,000,000 | 8,192 | 134.5 | 333.0 | 167.2 | 91.6 | 62.7 (2.15x; 376) | 80.0 | 58.3 (2.31x; 700) |
| 1,000,000 | 20,000 | 115.7 | 315.1 | 164.4 | 86.2 | 60.9 (1.90x; 365) | 84.3 | 55.1 (2.10x; 661) |
| 1,000,000 | 32,768 | 115.2 | 341.4 | 186.7 | 93.3 | 67.0 (1.72x; 402) | 73.9 | 53.5 (2.15x; 642) |
| 10,000,000 | 8,192 | 176.4 | 436.4 | 236.3 | 127.9 | 90.0 (1.96x; 540) | 98.7 | 72.1 (2.45x; 865) |
| 10,000,000 | 20,000 | 166.5 | 467.8 | 243.4 | 125.6 | 88.1 (1.89x; 528) | 95.9 | 68.9 (2.42x; 827) |
| 10,000,000 | 32,768 | 159.2 | 496.3 | 269.9 | 133.6 | 92.3 (1.73x; 554) | 98.0 | 68.5 (2.33x; 822) |

Box B (0d54265): the same shape at 1.5-1.6x the times (P=6 at 20,000-transfer blocks: 2.19x, 2.07x, 1.93x at 20k, 1M and 10M accounts; P=12: 2.00x, 2.15x, 2.26x).

**TigerBeetle 0.17.9** (tigerbeetle benchmark's defaults: one client, batches of 8,189, 10,000,000 transfers; the replica pinned to CPU 4, the load on CPUs 8-15, its data file on a spare NVMe [box B: a spare RAID-controller volume], a fresh file each run; replica CPU per transfer from the run less a one-transfer run):

| accounts | box A: transfers/s | p50 / p99 batch ms | replica CPU a transfer (busy) | box B: transfers/s | replica CPU a transfer (busy) |
|---|---|---|---|---|---|
| 10,000 | 470,961 | 12 / 35 | 1.90 us (89%) | 296,677 | 2.93 us (87%) |
| 1,000,000 | 349,565 | 17 / 49 | 2.52 us (88%) | 235,966 | 3.75 us (88%) |
| 10,000,000 | 248,554 | 26 / 70 | 3.28 us (81%) | 177,830 | 4.87 us (87%) |

On box A's root RAID1 (resyncing), before the move to a spare disk, the 10,000-account default ran 156,608 transfers/s at 31% replica busy (IO-bound): not a result.

Reading: the kernel's own prefetch stays (TigerBeetle's prefetch phase costs 1.5-2.4x in the kernel at the same instructions, and in TL_XE=3 nothing better than the rounds' spread, +2.2% for whole blocks); one core executes the hot shape at 6.3-11.8M tx/s, while sharding it buys 1.7-2.45x for 2.8-5.7x the core time; TigerBeetle's whole single-threaded replica costs 1.9-3.3 us of CPU a transfer on the same CPU. docs/engine/xe_tigerbeetle.md has the analysis and the projection.

## Stager timings and the streamed settle: A0 and A1 of docs/EXEC_ENGINE.md idea 6, 977fc18c + the timing change (2026-11-30)

One m4-metal-large (clock gate passed: 8 busy cores at 4,050 MHz), stage100, CPUS=0-7, MEM_CAP=24G, COLD=1. Bundles
built from 977fc18c with the stager timing change applied (default behaviour unchanged, TL_D3X_LOG=1 for the X
lines). 150k rows: TPS=150000 TXGEN_PIPES=4 TXGEN_CPUS=8-23 LOAD_ACCOUNTS=1250 --max-pending 0, DURATION=90 per
phase. Cold-heavy: WORKLOAD=cold PHASES=cold LOAD_ACCOUNTS=1000 DURATION=300 at 50k offered. N=1 per cell (the box
was shared; xe over disk3 at 75 GiB and the N=2-3 repeats were not run). The X columns cover the node's whole log
(setup, funding and every phase); tx/s and block p99 are the phase's.

**A0 (default disk3 and xe over disk3):**

| run | tx/s cold / warm | block p99 ms cold / warm | merges, longest | merge KB written per tx | adoption ms p50 / max | longest finalize gap while entries waited | pin waits of 10 ms+ |
|---|---|---|---|---|---|---|---|
| disk3, bloat10gf 150k | 49,481 / 49,190 | 372 / 697 | 67, 8.8 s | 1.75 | 110 / 276 | 6.6 s | 0 |
| disk3, bloat75gf 150k | 46,841 / 46,317 | 527 / 802 | 58, 24.2 s | 1.9 | 501 / 780 | 22.2 s | 0 |
| xe over disk3, bloat10gf 150k | 61,080 / 61,494 | 456 / 760 | 87, 13.7 s | 1.07 | 117 / 304 | 12.9 s | 0 |
| disk3, cold-heavy (bloat10gf) | 9,605 | 568 | 34, 9.1 s | 12.6 | 226 / 419 | 0.8 s | 0 |

- The cold-heavy run's 7 r3 restarts settled (`d3x_r3_settle`: the merge in flight waited for, then every layer
  merged in-line) in 2.8-7.7 s (p50 5.7 s), and their blocks rooted in 4.0-9.5 s (52 s of root time in all).
- The long gaps at 150k are `v2m_after`'s stall wait on a merge still running, not adoption.
- d3x_pin_wait never waited (the split mempool process's rd line: waits=0, pinwait_ms=0).

**A1, TL_D3X_SETTLE=stream against merge (fails; merge stays the default):**

| run | settle | tx/s cold (warm) | r3 restarts | restart block root p50 / max | restart root sum | block p99 ms |
|---|---|---|---|---|---|---|
| cold-heavy, bloat10gf | merge | 9,605 | 7 | 7.3 s / 9.5 s | 52 s | 568 |
| | stream | 8,406 (-12%) | 8 | 8.2 s / 11.3 s | 64 s | 7,126 |
| bloat75gf 150k, TL_D3_R3_MIB=512 | merge | 2,187 (2,025) | 48 | 2.0 s / 4.7 s | 103 s | 2,243 |
| | stream | 442 (543) | 80 | 2.1 s / 2.3 s | 150 s | 2,211 |

- Streaming cuts the settle (cold-heavy 2.8-7.7 s to 0.05-0.39 s; 75 GiB 0.8-4.0 s to 0.003-0.63 s) but not the
  restart block's root: what is left is the catch-up and the new workers' rewarm.
- At 512 MiB the catch-up puts up to K finalized layers (14-49 at the restarts) into fresh pools, which pass the
  budget at once: r3 restarts every block and merges stop finishing (9 against 50).
- Neither mode gets a restart block's root under 1 s; that needs r3 bounded without restarts.

## xe over disk3 at its defaults (TL_XE_SRC=0 TL_V3_PF=4), main 68ca7088: 10 and 75 GiB, cold-heavy, TL_RPCW=6, the chain's import (2026-11-30)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees; xe over disk3 on the dataset and phases given below. Not a node-vs-node comparison: xe has not run with peers.*

One m4-metal-large (EPYC 9254, clock gate passed: 8 busy cores at 4,060 MHz), stage100 load, CPUS=0-7, MEM_CAP=24G,
COLD=1; 150k offered with TXGEN_PIPES=4 TXGEN_CPUS=8-23 LOAD_ACCOUNTS=1250 --max-pending 0. The xe bundle ran at its
front defaults (read back from the node's environ). L's per-stage table from these runs is
[docs/engine/xe_d3_budget.md](engine/xe_d3_budget.md).

| run | xe over disk3 | disk3 default | |
|---|---|---|---|
| bloat10gf 150k, cold phase (60 s) | **54,103 [52,680, 54,440, 54,103]**, blocks of ~16.5k every 293 ms | 45,003 (N=1) | +20% |
| same, TL_RPCW=6 | 54,241, 54,663 | | no gain |
| bloat75gf 150k, cold / warm phase (90 s each, N=1) | 52,418 / **35,321** | 43,697 / 44,814 | +20% cold, **-21% warm** |
| bloat75gf WORKLOAD=cold 50k (N=1) | 1,841 cold (84.9 KB device read per tx); the warm phase reported no rate | (2,454 / 2,129 at 8ca14e00, f049e15b's box) | |

- No OOM and no node exit in any run; every cgroup peak is the 24 GiB cap (page cache included).
- The chain's import by a full validator (scripts/engine/xe_box.sh verify over a tempolang@mem import of bloat10gf, the
  load's LOAD_CHAIN of blocks 1..695): exit 62 at block 0, as xe in memory's chains (its synthesis of block 0). No
  xe-over-disk3 throughput is verified until that passes.
- At 150k the leader is busy ~40%: a 120 ms build (execution 91, root 19, seal 26) then ~160 ms of pacing per block;
  the senders' answered rate caps the run, not L.
- 75 GiB warm and the cold-heavy load regress against disk3; with the verify failure and xe's pipeline proposing only on
  a lone validator (xe/xe_glue.tl: more validators keep the old path), disk3's default stays disk3's own validator.

## xe, verified: every block imported by a full validator (2026-11-30)

*Rust cross-check (VERIFICATION.md): rerun at main 422257c8, xe 80,323 and full 37,010 (N=3), every chain replayed all_ok by Rust 1.19.0; tip20 hot shape and 60 s cold only.*

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees, bloat1gf, 60 s cold (other settings as below). Not a node-vs-node comparison: xe has not run with peers.*

**Superseded, pending a rerun:** these runs used binaries from before 1812e072, which fixed r3's dirty-leaf block tag
(it aliased every 256 blocks, so long-lived r3 workers could miss dirty leaves). Runs on older binaries do not count.
Correction (audit): the verifying validator was a `STATE_FILES=full` bundle, and scripts/node-devnet/build-validator.sh
exports FULL_R3=1 for full builds, so it linked r3 (store/state_r3.tl); r3 was off at run time only because its
default at this commit (809f5648, after 9dfdcc94) is TL_FULL_R3=0 and the verify step (`bash xe_box.sh verify TAG`,
which does not pass run's VAR=value arguments) had no TL_FULL_R3 in its environment. The replay logs are gone with the
box, so 'r3 off in the verifier' rests on the code and the run script, not on a log line. The row is rerun at
1812e072 or later with the fixed verifier (same arms, N=3) before it counts.

m4-metal-large FRA (EPYC 9254, 4,060 MHz all-core on CPUs 0-7 under load, performance governor, loopback NOTRACK),
main 809f5648 plus the verifier fix (a1b957b51), scripts/engine/xe_box.sh run (load.sh tempolang@mem, bloat1gf, txgen
tip20 at 150k offered, TXGEN_PIPES=4, TXGEN_CPUS=8-23,32-47, `--max-pending 0`, CPUS=0-7, MEM_CAP=24G, cold phase 60 s,
TL_RPC_HOLD=110000 TL_POOL_PENDING=120000 on both arms), N=3 interleaved. After each load, xe_box.sh verify replayed
the run's block store in a `STATE_FILES=full` validator, every root checked: all six chains all_ok.

| Arm | Landed tx/s (runs) | Median | Block p50 / p99 | Imported (all_ok) | cgroup peak |
|---|---|---|---|---|---|
| **xe**: `FULL_R3=1 STATE_FILES=xe`, TL_XE=3 TL_XE_SRC=1 TL_FULL_R3=1 (4 r3 workers) TL_PAR=0 TL_WARM_BUILD=0 TL_XE_ACCTS=262144 TL_RPCW=8 | 80,551 / 81,291 / 81,301 | **81,291** | 337-342 / 418-429 ms | 671 / 659 / 645 blocks | at the cap (25.77 GB), no OOM |
| in-memory node, `STATE_FILES=full`, defaults | 36,784 / 37,531 / 37,550 | **37,531** | 314-318 / 428 ms | 577 / 545 / 552 blocks | at the cap, no OOM |

xe lands **2.17x** the in-memory node on the same commit, every block verified. This replaces the invalid X-M3a row
below (its first hot block failed E_GAS_SUM; fixed in 8208c413).

## Where xe over disk3 beats disk3, and x3 in disk3's validator with disk3's intake: +20.5% at 150k (2026-11-29)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees; xe over disk3 on the dataset and phases given below. Not a node-vs-node comparison: xe has not run with peers.*

**Profile** (main 335d47ea, one m4-metal-large at 4,060 MHz, bloat10gf, cold phase, DURATION=60, CPUS=0-7,
MEM_CAP=24G, 150k offered with TXGEN_PIPES=4 TXGEN_CPUS=8-23 LOAD_ACCOUNTS=1250 --max-pending 0, N=3 interleaved).
disk3's default bundle against the xe-over-disk3 bundle at its defaults (TL_XE=3 TL_XE_SRC=1 TL_V3_PF=1 TL_PAR=0
TL_WARM_BUILD=0; TL_XE_SRC=1 rows UNVERIFIED until xe's intake fix lands). Included tx/s: disk3 42,022 [41,713,
42,947, 42,022], xe 47,263 [47,278, 46,875, 47,263] (+12.5%). Over the whole run the node's blocks hold 44.4k against
49.8k tx/s: the first 5 s (13-22k against 38-43k) are about half of that gap, the steady state (~47k against ~50k) the
rest. Every node process was sampled with perf (cpu-clock, 499 Hz, 30 s from 25 s after the RPC answered); each
function is assigned to its source file's area. Medians, CPU µs per included transaction:

| process: area | disk3 | xe | xe - disk3 |
|---|---|---|---|
| **L (the serial thread): total** | 17.78 | 18.01 | +0.23 |
| L: execution (handler, exec/, tempo; x3's kernel) | 5.57 | 0.88 | **-4.68** |
| L: decode | 1.81 | 1.37 | -0.43 |
| L: build/seal, roots | 1.06 | 0.56 | -0.50 |
| L: state reads from the store (v2, pages, prefetch) | 1.19 | 4.83 | +3.64 |
| L: keccak (jit), kernel | 3.47 | 5.31 | +1.84 |
| **admission process** (disk3's split mempool: pre-execution 4.8, state reads 6.1, keccak 2.2, pool 2.1, decode 1.7) | 17.48 | 0 (xe admits on L: ~0.8, its prefetch ~0.9) | **-17.48** |
| build and verify workers (TL_PAR, warm builds; off in xe) | 4.12 | 0.34 | -3.78 |
| front workers (xe_fe's one parse against rpc_json + decode, more kernel and jit) | 24.39 | 23.97 | -0.41 |
| forked readers, r3 workers, stager | 20.89 | 20.11 | -0.78 |
| **all processes** | 87.0 | 65.1 | -21.9 |

What xe does cheaper, in µs/tx: admission without pre-execution (-17.5, off L), the kernel's execution on L (-4.7),
no build/verify workers (-3.8, off L), the front end's parse (-0.4 net), decode once on L (-0.4). L costs the same in
both, since xe's L pays +3.6 for the store reads its ring fill made itself: the gain is the intake chain (disk3's
admission process runs at ~0.8 core at this offer) and the start.

**The port: x3 in disk3's validator, with disk3's own intake.** The biggest piece on the serial thread, execution, is
x3's kernel over disk3's state interface. Run with disk3's intake (TL_XE_SRC=0) it gave 21,818 tx/s at TL_V3_PF=1
(disk3's admission prefetch in the split mempool process scanned the delta layers: 14 µs/tx in v2l_slo) and 43,866 at
TL_V3_PF=0, where L's time went to x3's ring fill: 8.1 µs/tx of wall time reading ring and seen slots from the store.
8f4f3866 answers those from disk3's nonce-ring tables (state_disk3_hot.tl: x3 notes each candidate's seen slot,
xn_pf skips the precompile's keys while the tables are held), as disk3's handler path does; TL_V3_PF=4 keeps L's
block prefetch for the rest without the admission prefetch. A/B on one m4-metal-large at 4,060 MHz, main f4f76c41
with 8f4f3866's change, same load as above (50k: TXGEN_PIPES=1 TXGEN_CPUS=8-15 LOAD_ACCOUNTS=2000), N=3 interleaved:

| | disk3 default | xe over disk3, TL_XE_SRC=0 TL_V3_PF=4 |
|---|---|---|
| 150k: included tx/s | 41,754 [41,754, 41,419, 41,834] | **50,325 [50,408, 50,325, 50,293] (+20.5%)** |
| 150k: L, µs/tx (execution, decode) | 18.07 (5.75, 1.83) | **10.74** (0.96, 0.29) |
| 150k: x3's ring fill, L's wall µs/tx | | 1.44 (7.81 without 8f4f3866: 43,499 tx/s) |
| 150k: block p50, CPU µs/tx (load cgroup) | 288 ms, 129 | 299 ms, 123 |
| 50k: included tx/s | 40,038 [39,952, 40,103, 40,038] | **41,868 [42,036, 41,141, 41,868] (+4.6%)** |
| 50k: L, µs/tx; CPU µs/tx | 16.01; 119 | 10.14; 111 |

- No OOM or node exit. A 150k run with TL_D3H_CHECK=1 (every answer the nonce-ring tables give read from the store too,
  a difference halts) ran to the end; pipe_devnet xe_d3 with it verifies every root against the full node.
- At 50k both arms take nearly all one sender pipe offers (43.0k against 44.4-45.1k offered), so the 50k row measures
  the intake more than the node.
- disk3 with TL_PAR=0 TL_WARM_BUILD=0 alone (one run at 335d47ea): 42,809 against 42,022, inside the noise.

## xe over disk3, scoreboard X1 at f049e15b: 10 and 75 GiB, 50k and 150k, N=3 (2026-11-29; xe rows UNVERIFIED)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees; xe over disk3 on the dataset and phases given below. Not a node-vs-node comparison: xe has not run with peers.*

**UNVERIFIED.** The bundle runs xe's intake (TL_XE=3 TL_XE_SRC=1), whose first block of hot transactions failed a
full validator's import at be06ba86 (E_GAS_SUM, see X-M3a below); load.sh does not import the chain, so these rows
stand until the intake fix lands and each run's chain is imported (scripts/engine/xe_box.sh verify).

Bundle: main f049e15b, `STATE_FILES=xe XE_COLD=disk3 sh scripts/harness/pack.sh` (0.1.0-tempolang+f049e15bf2a0), run as
tempolang@disk3 with no TL_* set (the bundle's marker sets TL_XE=3 TL_XE_SRC=1 TL_V3_PF=1 TL_PAR=0 TL_WARM_BUILD=0),
against Rust 1.19.0. Method as M2f (both phases, DURATION=90, CPUS=0-7, MEM_CAP=24G, COLD=1; 50k with
LOAD_ACCOUNTS=2000; 150k with TXGEN_PIPES=4 TXGEN_CPUS=8-23 LOAD_ACCOUNTS=1250 `--max-pending 0`). 10 GiB: bench box 40,
xe and Rust alternating, N=3. 75 GiB: xe on bench box 41 (N=3); Rust on bench boxes 38 (50k, N=3) and 44 (150k,
N=2, the box's 2 h ran out during the third), so the 75 GiB ratio is across boxes of the same plan. Every box passed
the clock gate. No OOM and no node exit in any run.

| Cell | Rust cold / warm | **xe over disk3 cold / warm** | disk3 M2f 630a535a cold / warm |
|---|---|---|---|
| 10 GiB, 50k | 22,274 / 22,546 | **31,934 / 32,620** (1.43x / 1.45x Rust) | 39,407 / 39,713 |
| 10 GiB, 150k | 18,597 / 19,197 | **44,266 / 37,482** (2.38x / 1.95x) | 39,774 / 43,402 |
| 75 GiB, 50k | 21,276 / 21,692 | **31,126 / 31,514** (1.46x / 1.45x) | 37,660 / 36,948 |
| 75 GiB, 150k | 15,864 / 15,848 (N=2) | **41,759 / 21,539** (2.63x / 1.36x) | 38,119 / 37,803 |

| xe over disk3 (median) | 10 GiB 50k | 10 GiB 150k | 75 GiB 50k | 75 GiB 150k |
|---|---|---|---|---|
| Block p50 / p99, cold | 344 / 446 ms | 335 / 442 ms | 345 / 624 ms | 337 / 571 ms |
| Block p50 / p99, warm | 345 / 429 ms | 352 / 543 ms | 347 / 649 ms | 375 / 685 ms |
| Device read per tx, cold / warm | 19 / 47 B | 34 / 1,057 B | 71 / 205 B | 287 / 3,771 B |
| Node CPU per tx (budget.py) | 86 us | 90 us | 90 us | 102 us |
| Sends refused per phase | 0 | 97-103k | 0 | 75-117k |
| Load memory peak (cgroup, incl. page cache) | 25.8 GB (at MEM_CAP) | 25.8 GB | 25.8 GB | 25.8 GB |

Rust at the same cells: 342 / 451 us per transaction at 10 GiB 50k / 150k, 347 / 526 us at 75 GiB; at 150k it
refuses 0.44-0.56M sends a phase at 10 GiB and 1.0-1.1M at 75 GiB.

- At 150k xe's cold phase is the highest of any build: 44,266 at 10 GiB, 41,759 at 75 GiB.
- **The 75 GiB warm drop reproduces:** 41,759 cold to 21,539 warm at 150k, with warm device reads at 3.8 KB per
  transaction against 0.3 KB cold; at 10 GiB the same row loses 15% (44,266 to 37,482). Open in xe's intake.
- At 50k xe trails disk3 M2f by 19-17% (31,934 against 39,407 at 10 GiB): xe's blocks run at a p50 of ~345 ms
  against disk3's ~259 ms. Its CPU per transaction is the lowest measured (86 us against disk3's 112).
- Import at 10 GiB: Rust 684 s, xe 72 s; at 75 GiB xe 609 s. Startup to ready: Rust 0.27 s, xe 4.77 s (75 GiB 5.60 s).

## xe milestone X-M3a (be06ba86) on the bench: xe vs the in-memory full node vs Rust tempo, lone validators, N=3 interleaved, bloat1gf (2026-11-29)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees, bloat1gf, 60 s cold (other settings as below). Not a node-vs-node comparison: xe has not run with peers.*

**INVALID pending a rerun (the xe rows).** At be06ba86 under TL_XE_SRC=1 TL_XE=3 the first block of hot transactions
fails a full validator's import (E_GAS_SUM: the intake published its facts before its gas table was set), and load.sh
never imports the chain, so the xe throughput below is not a valid chain's. The in-memory baseline (36c6148c) also
predates the warm-build fix (c6412a3a), after which the in-memory node measured ~43.7k at 24G on another box. The rerun
uses the intake fix or later, imports each xe run's chain with a full validator (pass/fail per row), and compares
against the in-memory node at the same commit. The Rust rows and the CPU-per-transaction column stand.

Bench box 39 (m4-metal-large FRA, EPYC 9254; clock gate 4,150 MHz one core, 4,053 MHz median of CPUs 0-7 busy;
performance governor, loopback NOTRACK). xe_box.sh's method through scripts/storage/run.sh: bloat1gf, txgen tip20,
cold phase 60 s, TXGEN_PIPES=4, TXGEN_CPUS=8-23,32-47, `--max-pending 0`, CPUS=0-7, MEM_CAP=24G, COLD=1; three
rounds rotating the arm order, 150k offered then 50k offered. Arms:

- **xe**: main be06ba86, `FULL_R3=1 STATE_FILES=xe TL_SYMS=1 sh scripts/harness/pack.sh`, node env TL_XE=3 TL_XE_SRC=1
  TL_FULL_R3=1 TL_FULL_R3_W=2 TL_PAR=0 TL_WARM_BUILD=0 TL_XE_ACCTS=262144 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000.
- **in-memory node**: 36c6148c, `STATE_FILES=full`, its defaults plus TL_RPC_HOLD=110000 TL_POOL_PENDING=120000
  (main's full bundle is OOM-killed at 24G, see "xe milestone" below).
- **Rust tempo** 1.19.0.

CPU per transaction is the node's CPU over the run divided by (tx/s x 60 s).

| 150k offered | Included tx/s (3 runs) | Median | Block p50 / p99 | Sends refused / run | cgroup peak | CPU / tx |
|---|---|---|---|---|---|---|
| xe be06ba86 (INVALID) | 46,994 / 47,066 / 47,356 | 47,066 | 337-341 / 431-444 ms | 0 | 23.8 GB | 62 us |
| in-memory 36c6148c | 34,849 / 34,921 / 35,256 | **34,921** | 323-326 / 428 ms | 1.70-1.74M | 25.8 GB (the cap) | 135 us |
| Rust tempo | 20,583 / 20,863 / 21,162 | **20,863** | 289-290 / 474-475 ms | 22-96k | 15.2 GB | 417-427 us |

| 50k offered | Included tx/s (3 runs) | Median | Block p50 / p99 | Sends refused / run | cgroup peak | CPU / tx |
|---|---|---|---|---|---|---|
| xe be06ba86 (INVALID) | 37,915 / 37,979 / 38,521 | 37,979 | 341-342 / 428-429 ms | 0 | 22.8 GB | 68 us |
| in-memory 36c6148c | 35,310 / 35,372 / 35,624 | **35,372** | 317-319 / 428-429 ms | 616-647k | 25.8 GB (the cap) | 122 us |
| Rust tempo | 20,055 / 20,866 / 21,790 | **20,866** | 289-294 / 474-476 ms | 0-129k | 14.8-15.2 GB | 405-435 us |

- No OOM and no node exit in any of the 18 runs.
- xe refuses no sends; the in-memory node refuses ~1.7M a run at its RPC hold. (The +34.8% this section first
  claimed, 47,066 against 34,921, is withdrawn with the xe rows.)
- At 50k offered txgen's senders deliver only ~39.2-39.7k/s to the xe node (no failed sends) and xe includes 97% of
  that, so the 50k row is bound by what the senders offer, not by xe.
- Scope: xe is a lone-validator mode (multi-validator networks fall back to the current propose path), and with
  TL_XE_SRC=1 only RPC-submitted and mempool transactions are proposed through xe's source.
- The in-memory node sits at the 24 GiB cap (25.8 GB including page cache) without being killed; xe stays under it.

## xe over disk3 bundle (pack.sh STATE_FILES=xe XE_COLD=disk3) at 75 GiB and under the cold-heavy load (2026-11-29)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees; xe over disk3 on the dataset and phases given below. Not a node-vs-node comparison: xe has not run with peers.*

The scoreboard-ready bundle of 424b6ca0 (`STATE_FILES=xe XE_COLD=disk3 sh scripts/harness/pack.sh OUT`; the front
runs it with TL_XE=3 TL_XE_SRC=1 TL_V3_PF=1 TL_PAR=0 TL_WARM_BUILD=0, read back from the node's /proc environ)
built from tree 8ca14e00, against the disk3 bundle of the same tree, one m4-metal-large (EPYC 9254; clock gate
passed: 8 busy cores at 4,060 MHz). stage100 load, both phases, DURATION=90, CPUS=0-7, MEM_CAP=24G, COLD=1;
hot: 150k offered, TXGEN_PIPES=4 TXGEN_CPUS=8-23 LOAD_ACCOUNTS=1250 --max-pending 0; cold-heavy:
WORKLOAD=cold at 50k (one pipe, default senders). One run per cell (two for xe hot at 75 GiB). Non-file memory is
the load cgroup's anon + shmem (memory.stat, sampled each second); the cgroup peak is the 24 GiB cap in every
run (page cache included), as for disk3 before.

| run | cold tx/s | warm tx/s | block p50 / p99 cold, warm | OOM / node exit | non-file memory peak |
|---|---|---|---|---|---|
| **xe bundle, bloat75gf hot** | **38,753 / 39,075** | **23,810 / 24,101** | 334-350 / 543-604, 365-371 / 667-670 ms | 0 / none | 22.1 GB (anon 15.7, shmem 6.4) |
| disk3 bundle, bloat75gf hot | 37,394 | 35,263 | 277 / 595, 289 / 1,003 ms | 0 / none | 22.1 GB (anon 16.9, shmem 5.2) |
| xe bundle with TL_XE_SRC=0, bloat75gf hot | 27,645 | 26,407 | 322 / 445, 322 / 518 ms | 0 / none | |
| xe bundle, bloat10gf hot | 40,791 | 36,846 | 326 / 437, 353 / 594 ms | 0 / none | |
| **xe bundle, bloat75gf WORKLOAD=cold** | **2,873** | **2,085** | 356 / 5,449, 381 / 13,640 ms | 0 / none | 14.0 GB (sampled from mid cold phase) |
| disk3 bundle, bloat75gf WORKLOAD=cold | 2,454 | 2,129 | 339 / 5,585, 320 / 5,910 ms | 0 / none | 14.9 GB |

- Memory: the xe bundle fits the scoreboard's 24G at 75 GiB, hot and cold-heavy: no OOM, no node exit, and its
  non-file peak is disk3's (22.1 GB hot).
- xe's warm phase at 75 GiB: 24.0k against disk3's 35.3k. The senders offered only ~24.8k (no failed sends), so
  the intake answered them slower; blocks were small (median 6.6k transactions against 16.9k cold) with the same
  exec per transaction (6.9 against 5.9 us). Without xe's intake (TL_XE_SRC=0) warm holds (26.4k against 27.6k
  cold), and at 10 GiB xe's intake loses 10% cold to warm (40.8k -> 36.8k). Device reads per transaction rise in
  every warm phase at 75 GiB (2.8-3.8 KB against 1.0 KB for disk3), so that alone is not the cause. Open.
- Cold-heavy at 75 GiB both are device-bound (~36 KB read per transfer) at ~2-3k tx/s; xe's warm phase answered
  1.14M sends "txpool is full" (-32003), its admission pool full behind the slow blocks.

## xe milestone: xe in memory, a lone validator, under load.sh at the scoreboard's 24G, with its own intake (2026-11-29)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees, bloat1gf, 60 s cold (other settings as below). Not a node-vs-node comparison: xe has not run with peers.*

**INVALID, pending a rerun (found after it landed):** under TL_XE_SRC=1 TL_XE=3 the first block of hot transactions
was invalid (a full validator rejects it with E_GAS_SUM): xe_in.tl published the chain's facts to the front workers
before the gas table was set, so they staged transactions with only the expiring nonce's intrinsic gas, and TL_XE=3
trusted the admitted records' gas. These runs ran exactly that mode and their chains were not imported by a full
validator, so the xe row below does not count. It is rerun on the fixed commit with a full-validator import of the
run's chain, and the in-memory node at the same commit (which, since r3 roots by default and the lone-node
speculative-build fix, lands ~43.7-43.9k at 24G at c6412a3a) is the baseline.

m4-metal-large FRA (EPYC 9254, 4,058 MHz all-core on CPUs 0-7 under load, performance governor, loopback NOTRACK),
scripts/engine/xe_box.sh setup/pack/run (scripts/storage/load.sh tempolang@mem, bloat1gf, txgen tip20 at 150k offered,
TXGEN_PIPES=4, TXGEN_CPUS=8-23,32-47, `--max-pending 0`, CPUS=0-7, MEM_CAP=24G, COLD=1, cold phase 60 s),
TL_RPC_HOLD=110000 TL_POOL_PENDING=120000 on every arm. Landed tx/s is load.sh's own figure.

| Arm | Commit | Landed tx/s (runs) | Median | Block p50 / p99 | cgroup peak |
|---|---|---|---|---|---|
| **xe**: `FULL_R3=1 STATE_FILES=xe`, TL_XE=3 TL_XE_SRC=1 TL_FULL_R3=1 TL_FULL_R3_W=2 TL_PAR=0 TL_WARM_BUILD=0 TL_XE_ACCTS=262144 | 8ca14e00 | 45,035 / 45,587 / 45,322 | **45,322** | 316-325 / 443-448 ms | 23.57-23.61 GB |
| xe, TL_XE=1 (kernel through the builder hook) instead of TL_XE=3 | 8ca14e00 | 41,270 (N=1) | | 325 / 428 ms | 23.08 GB |
| in-memory node (`STATE_FILES=full`, its defaults) | 36c6148c (the last full bundle that runs at 24G) | 34,771 / 34,963 / 34,747 | **34,771** | 325-328 / 428-429 ms | at the cap, no OOM |
| in-memory node (`STATE_FILES=full`, its defaults: r3 roots since 2211b723) | 8ca14e00, and 687bfccf | OOM-killed 6 of 6 | | | at the cap |

xe lands **+30.3%** over the last in-memory node that fits 24G (45,322 vs 34,771), on less memory: the full node holds
its state twice (the validator and its mempool process's mirror) and since 2211b723 also in two r3 workers, and at 24G
it is OOM-killed; xe holds it once (no mempool process: its intake admits in the consensus process). Same xe arm at
36c6148c, before the RPC fix 1aff915a, by its node's P lines (load.sh could not read blocks over ~25k txs back then):
48.8-48.9k against the full node's 36.2-36.5k P-line rate (load.sh/P-line ratio 0.958 on the full runs).

What runs in the xe arm: front workers decode, hash and recover each tx once into a 256-byte record (src-tl/xe/xe_fe.tl)
on per-worker rings; admission in the consensus process (xe_adm.tl, xe_in.tl); the leader pops refs, runs the block's
hot segment on SCHED's kernel over persistent arenas (TL_XE=3) and the rest on today's exec, seals from the kept raw
bytes (xe_pipe.tl), with ROOTS' r3 workers computing the state root. Memory at ~75 s (smaps): consensus process Rss 16.9 GB
(the r3 node pool memfd 7.7 GB, state.tl's tables 4.7 GB), two r3 workers 4.0 GB Rss / 2.4 GB Pss each; cgroup anon
10.95 GB, file 10.07 GB of which shmem 8.13 GB.

## xe over disk3 with xe's own intake (TL_XE_SRC=1) against disk3's default, and the RPC fix it needed (2026-11-29)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees; xe over disk3 on the dataset and phases given below. Not a node-vs-node comparison: xe has not run with peers.*

xe over disk3 (STATE_FILES=xe XE_COLD=disk3, packed as disk3) with xe's intake taking the RPC's transactions
(TL_XE_SRC=1: front workers stage and recover them, admission runs in the consensus process, no mempool
process), TL_XE=3 TL_PAR=0 TL_WARM_BUILD=0 TL_V3_PF=1, against disk3's default (its split mempool process).
One 48-core bench box (clock gate passed: 8 busy cores at 4,068 MHz), tree d31c6a21, bloat10gf imported once,
cold phase, DURATION=60, node on CPUS=0-7, MEM_CAP=24G, TXGEN_SEND_ARGS='--max-pending 0'; 150k offered with
TXGEN_PIPES=4 TXGEN_CPUS=8-23 LOAD_ACCOUNTS=1250, 50k with TXGEN_PIPES=1 TXGEN_CPUS=8-15. N=3 per arm,
interleaved; a fourth disk3 run at 150k after all the others checked for drift (37,101). Included tx/s are
load_sum's; node tx/s from the P lines; medians [runs]; CPU us/tx the load cgroup's cpu_ms over the node's
included transactions (bench's receipt reads included); serial us/tx per included transaction.

| 150k offered | included tx/s | node tx/s | block p50 / p99 | CPU us/tx | serial: build / exec us/tx |
|---|---|---|---|---|---|
| disk3 default | 37,020 [37,139, 37,020, 35,713] | 39,712 | 271 / 555 ms | 131.9 | 17.35 / 11.51 |
| xe intake, d31c6a21 | none: bench's receipt collection failed in 3 of 3 | 44,876 [44,923, 44,829; the third exited 99] | 324-351 / 661-662 ms | 74.7 (no receipt reads) | 7.2 / 5.4 |
| **xe intake with the RPC fix (1aff915a)** | **39,955 [39,971, 39,857, 39,955] (+7.9%)** | **42,513 [42,727, 42,460, 42,513] (+7.1%)** | 341 / 612 ms | **91.5 (-31%)** | **7.51 / 5.60** |

- Why the first xe arm had no number: its blocks hold 22k to 32k transactions (disk3's stay under ~25k), and the
  RPC lost them. The block store decodes each committed block into the codec pool, whose 1,048,576 slots
  (~40 a transfer) hold no block past ~25k beside the one already decoded, so those blocks were never stored
  (eth_getBlockByNumber and eth_getBlockReceipts null: 16 of the 59 blocks with transactions up to height 71 of one run, each of 24,869 to 31,890 transactions); and the first read
  of a stored block whose receipts outgrew the 64 MiB response halted the node in rjc_fill (exit 99, located
  with a perf record of the exit syscall: rjc_fill <- rjc_get <- rjc_receipts <- m_block_receipts). 1aff915a
  sizes the pool for IMP_MAX_TX, stops rjc_fill at a full response and raises the response cap to reth's 160 MiB.
  A build with only the pool change still exited 99 at 150k (3 runs checked).
- xe's intake lands more with less: the build window per transaction falls from 17.35 to 7.51 us (exec 11.51 to
  5.60) and the node's CPU per
  transaction by 31%. Its blocks are larger and slower (p50 341 vs 271 ms). At 150k its admission pool filled:
  63k-69k sends answered "txpool is full" (-32003) in runs 2 and 3, none against disk3.
- The senders reached ~39k against disk3 and ~42-43k against xe's intake: both are near what the node takes,
  so these are the nodes' limits at this offer, not the generator's.

| 50k offered (one sender pipe) | included tx/s | offered tx/s | CPU us/tx |
|---|---|---|---|
| disk3 default | 39,940 [32,419, 40,201, 39,940] | 41,200 | 115.5 |
| xe intake, d31c6a21 | 33,066 [33,058, 33,074; the third's receipts failed] | 34,183 | 88.9 |
| xe intake, pool change only | 33,166 [33,166, 33,009, 33,260] | 34,161 | 87.5 |

- At 50k both arms include what they are offered (node tx/s within 2% of offered): one pipe sent ~34.2k a second
  to xe's intake and ~41.2k to disk3's, so this rate measures each intake's answer time to one sender, not the
  node. xe's intake answers one sender's requests more slowly.

## In-memory node: state roots through r3 (TL_FULL_R3), load (2026-11-29)

m4-metal-large FRA (EPYC 9254), 4,060 MHz busy (turbostat), tree ec892527 (branch roots/fullr3), the STATE_FILES=full validator built with FULL_R3=1, scripts/storage/load.sh bloat1gf at 150k offered, MEM_CAP=24G, CPUS=0-7, N=3. Serial root: the state root's time on the validator's thread per included transaction.

| arm | tx/s | serial root, us/tx | block p50 / p99, ms | OOM |
|---|---|---|---|---|
| TL_FULL_R3=0 (mpt_mem roots on the validator's thread) | 31,486 / 32,107 / 31,799 | 8.93 / 10.50 / 6.90 | 339-342 / 442-459 | 0 of 3 |
| **TL_FULL_R3=1, TL_FULL_R3_W=2** | **37,314 / 37,975 / 37,490** (+17.9% median) | **1.92 / 1.48 / 2.97** | 325-329 / 428-429 | 0 of 3 |
| TL_FULL_R3=1, TL_FULL_R3_W=4 | 40,009 (1 run) | | | 3 of 4 |

- 2 workers became the default for STATE_FILES=full validator builds (scripts/node-devnet/build-validator.sh FULL_R3=1, TL_FULL_R3 default 1, TL_FULL_R3_W default 2); TL_FULL_R3=0 turns it off at run time, FULL_R3=0 builds the stub. The xe and disk3 bundles are unchanged.
- 4 workers: each worker holds ~0.67 GB of its own (r3's resident revealed trie in the 16 GiB BSS node pool r3_pw) and the node already sits near the 24G cap, so 3 of 4 runs were OOM-killed.
- **Off by default again (2026-11-29, later).** On main past ec892527 the full node with r3 at 2 workers no longer fits 24G: with speculative builds off (TL_SPEC=0, the tip20 starvation of 87be2bab aside) it peaked at 27.8 GB under a 32G cap (44,292 tx/s, N=1), and full bundles with r3 on were OOM-killed in 6 of 6 runs at 24G. So TL_FULL_R3 defaults to 0 again (FULL_R3=1 builds still link r3; TL_FULL_R3=1 turns it on). It comes back on by default once the memory cuts bring the full node under 24G with r3 on, re-measured N=3 then. The xe node keeps r3 roots with FULL_R3=1 at 2 workers (45,131 / 44,680 tx/s at 24G, N=2; 3 and 4 workers were OOM-killed 2 of 2 each).

## xe over disk3, rerun with the on-demand ring fill: TL_XE=3 holds, m4-metal-large at aa63aee5 (2026-11-29)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees; xe over disk3 on the dataset and phases given below. Not a node-vs-node comparison: xe has not run with peers.*

The rerun of the first xe-over-disk3 box run (below) on main aa63aee5, after xe's scheduler replaced
TL_XE=3's whole-ring fill with an on-demand fill per block (fc6f985c): the ring slots a block reaches, the
seen entries of the hashes they evict and each candidate's own seen entry, in prefetch rounds. One
m4-metal-large (EPYC 9254, clock gate passed: 8 busy cores at 4,070 MHz before the runs, 4,060 after;
two earlier boxes failed it, at 2,075 and 2,500 MHz, and their runs were thrown away), bloat10gf imported
once, cold phase, DURATION=60, node on CPUS=0-7, MEM_CAP=24G, TXGEN_SEND_ARGS='--max-pending 0'; 150k
offered with TXGEN_PIPES=4 TXGEN_CPUS=8-23 LOAD_ACCOUNTS=1250, 50k with TXGEN_PIPES=1 TXGEN_CPUS=8-15.
N=3 per arm, the four arms interleaved with their order rotated each round; disk3's default (its split
mempool process) once per rate after them. xe's arms run TL_SPLITVAL=0 (its v0 feed takes the mempool in
the consensus process); TL_XE=3 with TL_PAR=0 TL_WARM_BUILD=0, and with disk3's prefetch for x3 (TL_V3_PF=1).
Included tx/s are load_sum's (every run completed); medians [runs]; CPU us/tx the load cgroup's cpu_ms
over the node's included transactions.

| 150k offered | included tx/s | block p50 / p99 | CPU us/tx | serial: exec / build us/tx |
|---|---|---|---|---|
| disk3, TL_SPLITVAL=0 | 21,759 [22,026, 21,759, 21,512] | 294 / 611 ms | 156.3 | 11.63 / 14.74 |
| xe TL_XE=1 | 23,920 [24,204, 23,920, 23,782] (+9.9%) | 325 / 554 ms | 142.5 | 10.65 / 12.41 |
| xe TL_XE=3 | 26,783 [26,857, 26,783, 26,716] (+23.1%) | 321 / 506 ms | 130.8 | 7.58 / 9.73 |
| xe TL_XE=3, TL_V3_PF=1 | **27,327** [27,502, 27,228, 27,327] (+25.6%) | 322 / 562 ms | 130.1 | 7.47 / 9.57 |
| disk3 default (N=1) | 35,936 | 265 / 540 ms | 135.5 | 11.98 / 16.91 |

| 50k offered | included tx/s | block p50 / p99 | CPU us/tx | serial: exec / build us/tx |
|---|---|---|---|---|
| disk3, TL_SPLITVAL=0 | 24,036 [24,036, 24,069, 23,887] | 327 / 572 ms | 134.8 | 9.05 / 11.51 |
| xe TL_XE=1 | 26,620 [26,363, 26,938, 26,620] (+10.8%) | 332 / 542 ms | 119.2 | 8.17 / 9.76 |
| xe TL_XE=3 | 28,490 [28,468, 28,490, 28,631] (+18.5%) | 356 / 481 ms | 113.9 | 5.72 / 7.44 |
| xe TL_XE=3, TL_V3_PF=1 | **29,110** [28,807, 29,110, 29,180] (+21.1%) | 356 / 495 ms | 114.0 | 5.76 / 7.45 |
| disk3 default (N=1) | 39,602 | 231 / 593 ms | 122.5 | 9.30 / 13.24 |

TL_XE=3's counters (medians over the 3 runs; per hot transaction where so stated):

| | 150k | 150k, TL_V3_PF=1 | 50k | 50k, TL_V3_PF=1 |
|---|---|---|---|---|
| hot share (x3_hot / n) | 99.92% (1,680,982 / 1,682,293) | 99.92% | 99.90% | 99.90% |
| first hot block's exec | 161 ms | 64 ms | 164 ms | 89 ms |
| x3_once_us | 0 | 0 (224 in one run) | 0 | 0 |
| ring/seen values read (x3_rfill_n) per hot tx | 3.0 | 3.0 | 3.01 | 3.01 |
| their time (x3_rfill_us) per hot tx | 1.01 us | 1.19 us | 0.98 us | 1.15 us |
| hot exec us/tx | 7.61 | 7.48 | 5.73 | 5.76 |
| x3_fill_ns / x3_emit_ns a hot tx | 2,042 / 2,502 | 2,179 / 2,344 | 1,921 / 1,710 | 2,052 / 1,607 |
| x3_why | 104 (an XE_SLOW case): 1,320 | 104: 1,344 | 104: 1,778 | 104: 1,794 |

- **TL_XE=3 now holds over disk3 in every run**: the first hot block takes 64-164 ms (11.2-26.8 s with
  the whole-ring fill), x3_once_us is 0, and 99.9% of the transactions run hot. **Like for like
  (TL_SPLITVAL=0) it includes +23% at 150k and +19% at 50k over disk3 (+26% / +21% with the prefetch),
  at 16% less CPU a transaction**, with the serial thread's execution at 7.5 / 5.7 us/tx against disk3's
  11.6 / 9.1.
- In the ring's first lap every hot transaction reads 3.0 cold values (its ring slot, the evicted hash's
  seen entry, its own seen entry), about 1 us of L's time a transaction over disk3. disk3's prefetch for
  x3 batches them: +2.0-2.2% included, the first block 2x faster, rfill per tx a little higher (the batch
  is counted in it).
- disk3's default, with its split mempool process, is still ahead (35,936 / 39,602): xe's v0 feed can't
  use that process; xe's admission replaces the feed.
- This box runs every arm 10-20% below the first box run's (its disk3 TL_SPLITVAL=0 at 150k 21,759 vs
  27,505 there; disk3's default 35,936 vs 34,722): compare arms within a run.

## xe over disk3: first box run, m4-metal-large at af4f4aec (2026-11-29)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees; xe over disk3 on the dataset and phases given below. Not a node-vs-node comparison: xe has not run with peers.*

The first end-to-end run of the execution engine xe over disk3's state (STATE_FILES=xe XE_COLD=disk3,
docs/engine/state_iface.md section 7, phase 1: disk3's overlay the one source of truth, xe's arenas a
cache), against main's STATE_FILES=disk3 on the same box. Main af4f4aec; one m4-metal-large (EPYC 9254,
2x PM9A3, performance governor, loopback conntrack off); bloat10gf (173.8M slots) imported once; cold
phase only, DURATION=60, node on CPUS=0-7, MEM_CAP=24G, COLD=1, TXGEN_SEND_ARGS='--max-pending 0'; 150k
offered with TXGEN_PIPES=4 TXGEN_CPUS=8-23 LOAD_ACCOUNTS=1250, 50k with TXGEN_PIPES=1 TXGEN_CPUS=8-15;
N=3 per arm, the four arms interleaved with their order rotated each round. xe's v0 feed takes the
mempool in the consensus process, so its arms run with TL_SPLITVAL=0, and disk3 runs both ways (its
default splits the mempool into its own process).

Included tx/s are load_sum's over RPC where it ran; "node" is the same rule (drop to the first block with
a transaction, then 5 blocks, trailing empties; transactions over the first-to-last span) over the node's
own P/XP lines, because over xe's pipeline load_sum and txgen stop at a block the RPC cannot read
(eth_getBlockByNumber null past its head: 2 of 3 xe TL_XE=1 runs at 150k). Medians [runs]. CPU us/tx is
the load cgroup's cpu_ms over the node's included transactions.

| 150k offered | included tx/s (load_sum) | node | block p50 / p99 (node) | CPU us/tx |
|---|---|---|---|---|
| disk3 (default) | **34,722** [35,296, 34,526, 34,722] | 37,255 | 300 / 579 ms | 138.5 |
| disk3 TL_SPLITVAL=0 | 27,505 [27,322, 27,505, 27,562] | 29,428 | 319 / 657 ms | 134.8 |
| xe TL_XE=1 (TL_SPLITVAL=0) | 29,237 [one run; two stopped at an unreadable block] | **31,022** [32,626, 31,022, 27,509] | 273 / 693 ms | 117.7 |
| xe TL_XE=3 (TL_SPLITVAL=0) | 112 [112, 120, 99] | 208 | 427 / 678 ms | - |

| 50k offered | included tx/s (load_sum) | node | block p50 / p99 (node) | CPU us/tx |
|---|---|---|---|---|
| disk3 (default) | **39,430** [39,430, 39,761, 38,863] | 41,744 | 244 / 558 ms | 127.2 |
| disk3 TL_SPLITVAL=0 | 25,504 [24,956, 25,504, 25,565] | 26,674 | 323 / 606 ms | 114.7 |
| xe TL_XE=1 (TL_SPLITVAL=0) | **28,610** [28,544, 28,752, 28,610] | 29,712 | 325 / 593 ms | 104.8 |
| xe TL_XE=3 (TL_SPLITVAL=0) | 235 [26,247, 235, 126] | 227 [33,903, 165, 227] | 417 / 669 ms | - |

The serial thread per included transaction (median over full blocks past 20, from the P and XP lines; us):

| arm | selection | execution | root | seal | build |
|---|---|---|---|---|---|
| disk3 150k / 50k | 2.40 / 2.26 | 13.27 / 10.01 | 1.32 / 1.17 | 2.21 / 1.87 | 18.83 / 14.79 |
| disk3 TL_SPLITVAL=0 150k / 50k | 1.32 / 0.93 | 12.44 / 9.49 | 1.17 / 1.06 | 2.27 / 1.93 | 16.76 / 12.91 |
| xe TL_XE=1 150k / 50k | 0.00 / 0.00 | 12.57 / 7.77 | 1.62 / 1.25 | 2.35 / 1.93 | 15.39 / 10.31 |
| xe TL_XE=3 50k (the run that held) | 0.00 | **4.37** | 1.16 | 2.16 | 6.77 |

- **Like for like (both TL_SPLITVAL=0), xe TL_XE=1 over disk3 includes +6% at 150k (29,237 vs 27,505;
  node 31,022 vs 29,428) and +12% at 50k (28,610 vs 25,504), at 13-9% less CPU a transaction.** Its
  kernel takes 99.9% of the transactions (xe_tx 1,841,166, xe_pass 1,438, all xe_why 34). disk3's default
  (the split mempool process) is still ahead of both, because xe's v0 feed cannot use it; xe's admission
  (ADMIT) replaces that feed.
- **TL_XE=3 over disk3 runs the hot segment at 4.37 us/tx of execution** (disk3 10.01, xe TL_XE=1 7.77),
  1.6M transactions hot (x3_hot 1,615,055 of 1,616,681), when it gets going. It did not get going in 5 of
  6 runs: its first hot proposal fills the NonceManager's 3M-slot ring through the state, cold from disk3
  on the serial path (exe_us 11.2-11.4 s for one block), after which the selection learned that block's
  ns/tx and capped every block at 87 transactions (x3_why 54: the expiring transfers time out behind it).
- Rerun with the scheduler's fixes (main 3ed3dc5: x3's one-time cost kept out of what the selection
  learns) and disk3's prefetch for x3 (ae63ae42, TL_V3_PF=1): one run each at 150k. TL_XE=3 then holds
  (x3_hot 1,423,356 of 1,424,478; node 29,884 tx/s, execution 6.73 us/tx), and the ring fill is the one
  cost left: 11.2 s without the prefetch, 26.8 s with it (x3_rfill_us), so batching the ring's 3M keys
  through d3_prefetch is slower than reading them one by one. TL_XE=1 on that tree gave 24,062 (one run;
  main moved in between). The ring fill belongs before the first proposal, or in a forked reader's
  prefetch: next for xe's scheduler and the seam.

## xe end to end on the node: load.sh, TL_XE=1 vs the in-memory node (2026-11-29; DIAGNOSTIC, not a scoreboard row)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees, bloat1gf, 60 s cold (other settings as below). Not a node-vs-node comparison: xe has not run with peers.*

Not a scoreboard result: at the scoreboard's MEM_CAP=24G the xe arm is OOM-killed (3 of 3 runs), so these
rows ran both arms at MEM_CAP=32G. m4-metal-large FRA (EPYC 9254, 4,057 MHz all-core on CPUs 0-7 under load,
performance governor, loopback NOTRACK), main 7994e090, scripts/storage/load.sh tempolang@mem bloat1gf, tip20
at 150k offered (TXGEN_PIPES=4, TXGEN_CPUS=8-23,32-47, `--max-pending 0`), CPUS=0-7, COLD=1, cold phase 60 s,
TL_RPC_HOLD=110000 TL_POOL_PENDING=120000 on every arm, arms interleaved, N=3 (scripts/engine/xe_box.sh run).
xe = `STATE_FILES=xe` (pipeline v0: selection from the xe source, today's exec behind the seam with the
kernel through X-M1's hook, seal from the kept raw bytes) with TL_XE=1 TL_PAR=0 TL_WARM_BUILD=0; full =
`STATE_FILES=full` of the same commit.

| Arm | Landed tx/s (runs) | Median | Block p50 / p99 | tx / block |
|---|---|---|---|---|
| full | 33,384 / 32,621 / 33,574 | 33,384 | 334-337 / 428-429 ms | ~11.1k |
| xe, TL_XE=1 | 39,481 / 40,055 / 39,637 | **39,637 (+18.7%)** | 312-314 / 429 ms | ~12.7k |
| xe, TL_XE=3 (hot segment on ~9% of txs at this commit) | 29,456 / 28,939 / 29,118 | 29,118 | 345-355 / 429-453 ms | |

The leader's serial thread per landed tx (scripts/engine/loadprof/breakdown.py, full vs xe TL_XE=1, an earlier
N=3 at ae651198 with the same settings, xe 38,544 / 35,975 / 39,176 vs full 32,842 / 32,648 / 32,656): 28.3 vs
23.5 us: selection 1.6 vs 0, execution less the root 10.5 vs 7.1 (the kernel ran 2.41M txs, 0.1% passed as
self-transfers; per tx gather 2.0, kernel 0.2, write-back 1.0 us), state root 10.6 vs 10.4, seal 1.2 vs 1.5,
finalize 1.6 vs 1.55. Node CPU 99.6 vs 84.7 us/tx; intake is still today's (front workers ~21 + 21, mempool
process ~10, recovery workers ~7.8 us/tx).

Why 24G fails: the in-memory node's state grows ~1.5-1.8 KB per landed tx in each of the two processes that
hold it (the validator, and the mempool process's mirror, node/spv.tl): 12.9 -> 18 GB each over the phase. The
full node lands ~3.0M transactions in the phase and ends at the cgroup cap; xe lands ~3.6M and crosses it.
SCHED's trim (94343de) and a 512-byte raw cell in xe_src (applied locally) did not change that. xe's own
intake (front workers -> admission, no mirrored state) removes the second copy; the scoreboard row waits for it.

## xe leader (L): the root wait, the hot segment streamed to r3 in chunks, and r3's worker count (dev, 2026-11-29)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees, bloat1gf, 60 s cold (other settings as below). Not a node-vs-node comparison: xe has not run with peers.*

**Bench box (2026-11-29, later).** m4-metal-large FRA2, 4,059 MHz busy (turbostat), main at 20:57 UTC (with b5f9b071), FULL_R3=1 STATE_FILES=xe bundle, scripts/engine/xe_box.sh, tip20 at 150k offered, bloat1gf, CPUS=0-7, TL_XE=3 TL_XE_SRC=1 TL_FULL_R3=1 TL_PAR=0 TL_WARM_BUILD=0 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000. Root wait: the XP lines' x3_r3w_us per transaction over blocks of 1,000+ transactions; tx/s from load.sh.

| arm | cap | tx/s | root wait, us/tx | leader exec window, us/tx | cgroup peak |
|---|---|---|---|---|---|
| 2 workers, one stream at the end (TL_XE3_R3E_N=99999999) | 24G | 46,684 / 47,202 / 47,138 | 2.51 / 2.61 / 2.59 | 4.79-4.89 | 23.7 GB |
| 2 workers, chunked every 4,096 writes (default) | 24G | 47,982 / 47,278 / 48,041 | 2.24 / 2.37 / 2.27 | 4.55-4.73 | 23.7 GB |
| 3 workers | 24G / 32G | 49,570 / 50,123 | 1.34 / 1.31 | 3.66-3.67 | 23.8-23.9 GB |
| **4 workers** | 24G | **51,828 / 51,236 / 51,918** | **0.71 / 0.67 / 0.69** | 3.07 | 23.9-24.0 GB, no OOM |
| 4 workers | 32G | 51,814 | 0.67 | 3.07 | 24.0 GB |

With xe's intake (TL_XE_SRC=1: no mirrored mempool process) 4 workers fit at 24G, +8.1% over 2 (medians); the remaining ~0.7 us/tx is the close's own hashing, which only the deferred root (docs/engine/xe_x3.md) removes. xe builds default to TL_FULL_R3_W=4 (node/sources.sh writes SR3_WDEF at build time); the full node stays at 2, whose mirror leaves no room.

At the scoreboard's 24G with TL_XE_SRC=1 (section below) the roots are L's largest exec item: 3.1 us/tx, of it
r3's wait 2.4-2.5. The leader waits in store/state_r3.tl sr3_root: the root's stream of what is still dirty,
r3_close(N), then r3_root(N) (r3.tl r3_wait_p3: 20,000 polls, then futex sleeps). Since ba4fcf3 the hot
segment's records went to r3 once, right after all of its writes (xe_hot_put), so the workers had the receipts,
the general segment and the receipts root to apply and hash a block's ~4 records a transaction; with two workers
that is less than their work, and the rest is the wait. Now xe_hot_put also streams every TL_XE3_R3E_N writes
(default 4,096) while it writes the segment (xe_x3.tl x3_r3_tick), so the workers start during the writes.

Dev Hand (5 vCPUs, shared), offline builder: scripts/node-build/bench.sh with XE_PIPE=1 XE=3 FULL_R3=1 TXG=1
VALID=25 TL_FULL_R3=1 TL_FULL_R3_STATS=1 VERBOSE=1, blocks of 20,000 transactions, means over blocks 3 and later;
the wait and close-to-root from the "r3:" lines, root_us from the nb lines. Two rounds each, arms interleaved.
Input "big": ACCOUNTS=400000 PER=1 (20 blocks), which puts the dev run in the box's regime (main's wait 2.6-3.0
us/tx); input "small": the default 40,000 accounts, PER=4 (7 blocks).

| big input | r3 wait us/tx | close-to-root ms a block | root_us us/tx | workers' CPU ms a block |
|---|---|---|---|---|
| W=2, streamed once after the writes (main; TL_XE3_R3E_N=99999999) | 2.98 / 2.56 | 63.2 / 54.5 | 4.42 / 3.86 | 202 / 182 |
| W=2, every 4,096 writes | **1.39 / 1.17** | 29.4 / 24.9 | 2.68 / 2.42 | 206 / 191 |
| W=3, every 4,096 writes | **0.46 / 0.44** | 9.8 / 9.5 | 1.48 / 1.51 | 196 / 197 |
| W=4, every 4,096 writes | **0.21 / 0.20** | 4.5 / 4.3 | 1.10 / 1.12 | 215 / 206 |
| W=4, streamed once | 0.65 / 0.74 | 13.8 / 15.7 | 1.76 / 1.89 | 210 / 208 |

The chunks halve the wait at two workers; three and four workers take it to the close's own work (~4 ms a block:
the last chunk's paths and the levels above the hash-ahead cutoff). The workers' CPU is unchanged (the work moves,
it does not grow), and on these inputs so is their memory: private dirty memory of all workers, the largest
sample over the big run, 424 MB at W=2 and 427 MB at W=4 (not so on the box at 24G: below). On the small input at W=2 the
wait goes from 0.77-1.04 to 0.17-0.21 us/tx; chunks of 512 to 8,192 writes give 0.16-0.34, and TL_FULL_R3_FLUSH
8,192 against 4,096 doubles the close (p1 10 ms) while 1,024 or 2,048 is within noise, so both defaults stay.
Streaming costs what it did (a block's stream ~5-7 ms on this Hand, once or in ~20 chunks); emit's own time
is within the Hand's noise (2,103 vs 2,015 ns/tx in one pair).

What this does not show: the dev Hand's emit is ~2-3 us/tx against the box's 0.69, so on the box the chunks add
less time to the workers' window (the writes take ~0.4 us/tx there): the box's wait should drop by less than half
at W=2. More workers would carry the rest, but at the scoreboard's 24G the box OOM-killed the xe node at 3 and 4
workers (2 of 2 each, "In-memory node: state roots through r3" above: each worker's own revealed trie is ~0.67 GB
at bloat1gf, where the dev inputs' is ~0.1-0.2 GB), so there they wait on memory cuts; the rest of the wait goes
only with the root off the leader (docs/engine/xe_x3.md "The state root off the leader"). The box A/B to run:
W=2 with and without the chunks (TL_XE3_R3E_N=99999999 for the old order) at 24G, and W=3/4 at 32G as a
diagnostic, reading XP's x3_r3w_us, x3_emit_ns and the r3: lines.

## xe leader (L): the ring slots' record handles, the hashes' prefetch, admitted records skip the walk (2026-11-29)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees, bloat1gf, 60 s cold (other settings as below). Not a node-vs-node comparison: xe has not run with peers.*

m4-metal-large FRA (EPYC 9254), 4,060 MHz all-core on CPUs 0-7 (gate), scripts/engine/xe_box.sh run: load.sh txgen
tip20 at 150k offered, bloat1gf, MEM_CAP=32G, bundle `FULL_R3=1 STATE_FILES=xe`, TL_XE=3 TL_FULL_R3=1 W=2 TL_PAR=0
TL_WARM_BUILD=0 TL_BS_W=1 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000 TL_FULL_R3_STATS=100, perf record of the validator's
main thread (cpu-clock 499 Hz, 25 s from ~35 s after it starts) and psamp on every run. Base = main 87be2ba; treatment
= 87be2ba plus this commit's code (runtime-identical: the commit only zeroes an absent slot's value with st_zero32 in
place of hd_zero). Runs b1 (warm-up, dropped) n1 b3 n2 b4 n3 v1 b5 v2 b6 v3, where n is an earlier cut of the same
change without the big-table-only prefetch (xn_spfb). Per-tx figures from the XP and P lines over blocks of 5,000+ txs
(~19k txs a block, ~185 blocks a run), divided by their txs; L's CPU from psamp (loadprof breakdown.py serial_us_tx,
perf attached in every run of both arms).

**Where it was.** The ring was full of the bloat's hashes, so each hot transaction read three values through
store/state.tl (x3_rfill_n 2.7 a hot transaction): its ring slot, the evicted hash's seen entry and its own seen
entry, and emit wrote three: the evicted entry zeroed, the new entry, the slot. x3_ring_need was 12% of L's samples
and x3_put_nonce 12.5%. Of the ring fill's, the probe st_ps was a third: the evicted hashes' seen entries were read
in a loop with no prefetch, and each slot's hash was looked up in the kernel's seen table right after its read (a
miss each). Emit probed again for the slot and the evicted entry that the fill had just read, and x3_keys hashed the
evicted hash's seen key a second time.

**Cut.** Each ring slot keeps two record handles (x3_hdl, 48 MB for 3M slots, kept across epochs): its own record
and the seen record of the hash it holds, taken from x3_ring_need's reads (xe_nst.tl xn_rdh: xn_rd that leaves the
record it found) and emit's writes, and offered to the next read or write of the same slot, so emit's ring slot and
evicted-entry writes take their records without a probe (st_hint_slot checks a handle; a stale one is only slower).
The evicted hashes' seen reads prefetch their cells 16 and their records 8 ahead (or the handle's record); the slots
are read first and their hashes' kernel seen cells prefetched as they are read, then looked up in a second pass; the
slots and old seen entries are prefetched in the big slots table only (xn_spfb: a probe that finds the key there never
reads the TL_NOCOW overlay's cell); x3_keys skips each evicted hash's seen key x3_ring_need hashed (x3_okp). A record
xe's intake admitted (TL_XE_SRC=1) is no longer walked, recovered or hashed again by x3_prep (x3_adm): its front worker
did all three with the same keccaks; only xi's indexes and columns are mapped. That path is not in this load (TL_XE_SRC
unset: the v0 feed), so prep is unchanged here.

| run | landed tx/s | build window b | exe | ring+seen fill | kernel + keys | emit (receipts) | roots | L CPU / busy |
|---|---|---|---|---|---|---|---|---|
| base b3 / b4 / b5 / b6 | 59,555 / 59,753 / 59,471 / 59,573 | 5.61 / 5.62 / 5.64 / 5.69 | 4.68 / 4.69 / 4.73 / 4.76 | 0.79 / 0.80 / 0.79 / 0.80 | 0.31 | 1.39 / 1.39 / 1.38 / 1.40 (0.33) | 1.50-1.57 | 7.00 / 7.03 / 6.91 / 6.99 us, 41-42% |
| n1 / n2 / n3 (no xn_spfb) | 59,433 / 59,617 / 59,278 | 5.34 / 5.25 / 5.30 | 4.40 / 4.30 / 4.35 | 0.69 / 0.69 / 0.66 | 0.26 | 1.21 / 1.20 / 1.22 (0.30-0.33) | 1.46-1.56 | 6.68 / 6.66 / 6.67 us, 40% |
| **treatment v1 / v2 / v3** | 60,096 / 59,772 / 59,430 | **5.22 / 5.13 / 5.23** | **4.29 / 4.20 / 4.30** | **0.67 / 0.64 / 0.65** | **0.26-0.28** | **1.17 / 1.19 / 1.19** (0.30-0.31) | 1.43-1.53 | **6.66 / 6.58 / 6.58 us**, 39-40% |

(us per landed tx; records prep 0.60 in every run.) Medians against the interleaved base (b4-b6): the ring and seen
fill 0.80 -> 0.65 (-0.15), kernel and keys 0.31 -> 0.26, emit 1.39 -> 1.19 (-0.20; 1.06 -> 0.88 without receipts),
the exec window 4.73 -> 4.29 (-0.44, -9%), the build window 5.64 -> 5.22, L's CPU 6.99 -> **6.58 us/tx** (-0.41, -6%).
Landed tx/s is unchanged (intake bounds it). x3_ring_need 12.1% -> 10.2% of L's samples, x3_put_nonce 12.5% -> 10.4%,
x3_keys 2.0% -> 1.2%. On the Hand (the XE_PIPE=1 XE=3 builder, 48,000 TXG transfers on TL_NB_RING=3000000) emit 1.8-2.1
-> 1.5 us/tx, chains byte-identical.

What is left in these two items: in the fill, the prefetches themselves (st_spf_tab, bk_state_sprefetch and xn_spfb
~4.9% of L's samples, nearly all of st_spf_tab's on the instruction after its first prefetch: the misses in flight are at their limit, so the
cost is now the lines a transaction touches: the slot, the evicted entry and the new entry's cells and records); in
emit, page faults (4.7% of L's samples under x3_put_nonce: copy-on-write copies and zeroed pages, wp_page_copy and
kernel_init_pages). The overlay that keeps new slot entries off the big table's shared pages holds ST_XMAX = 2M
entries, which a run passes after ~35 s at one new seen entry a transaction; after that each new entry lands on a big
table page the mempool process still shares (W=2), a 4 KiB copy the first time. Without the mempool process
(TL_XE_SRC=1) those copies go; with it, a larger or drained overlay would. The records prep (0.60) goes with
TL_XE_SRC=1 (above) or a v0 feed that carries the replay hash and seen key.

Correctness: tests/node/xe_x3 (arrival order byte for byte TL_XE unset's, the full validator's all_ok=1 on every
input, canaries caught), tests/node/xe_m1, GROUP=xe (xe_in exercises the admitted records' path; xe_nst and xe_d3 the
disk3 accessors, which keep no handles: xn_rdh leaves none there), tests/insns_mono, meter --check, scorecard --check,
and the r3 builder (FULL_R3=1 TL_FULL_R3=1 TL_XE=3 NB_MAXTX=150, CHECK=1 against the full validator's mpt_mem roots):
all_ok=1 on the mix (14 blocks) and txg (11).

### With xe's intake (TL_XE_SRC=1) at MEM_CAP=24G: admitted records skip prep (2026-11-29)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees, bloat1gf, 60 s cold (other settings as below). Not a node-vs-node comparison: xe has not run with peers.*

The same box model and recipe with TL_XE_SRC=1 and MEM_CAP=24G (the scoreboard's cap), no perf attached: base = main
630a535 (just before this change), treatment = main 219a75d (this change). Runs w1 (treatment, warm-up with perf,
dropped) t1 b1 t2 b2 t3 b3. Landed tx/s from the node's P lines (blocks of 1,000+ txs, first to last); the split from
the XP lines over blocks of 5,000+ txs (load.sh's summary is not used: it fails in xe mode).

| run | landed tx/s (P) | build window b | exe | records prep | ring+seen fill | kernel + keys | emit (receipts) | roots (r3 wait) | L CPU / busy | cgroup peak |
|---|---|---|---|---|---|---|---|---|---|---|
| base b1 / b2 / b3 | 47,954 / 48,021 / 47,876 | 6.20 / 6.19 / 6.34 | 5.46 / 5.46 / 5.60 | 0.58 / 0.58 / 0.59 | 0.65 / 0.64 / 0.65 | 0.30-0.31 | 0.80 / 0.78 / 0.81 (0.26-0.27) | 3.06-3.17 (2.41-2.53) | 8.17 / 8.16 / 8.15 us, 39% | 23.69-23.77 GB |
| **treatment t1 / t2 / t3** | **49,424 / 49,667 / 49,101** | **5.70 / 5.52 / 5.49** | **4.96 / 4.78 / 4.76** | **0.135 / 0.131 / 0.134** | **0.57 / 0.58 / 0.58** | **0.24** | **0.72 / 0.69 / 0.67** (0.26-0.28) | 3.07-3.22 (2.43-2.56) | **7.46 / 7.44 / 7.47 us**, 37% | 23.87-23.96 GB |

(us per landed tx; no OOM in any run.) Medians: records prep 0.58 -> 0.13 (left: xi's index lookups, xi_get), the
fill 0.65 -> 0.58, keys 0.30 -> 0.24, emit 0.80 -> 0.69 (0.53 -> 0.42 without receipts), the exec window 5.46 ->
4.78 (-12%), the build window 6.20 -> 5.52, L's CPU 8.16 -> **7.46 us/tx** (-0.70, -8.6%), landed tx/s 47,954 ->
49,424 (+3%). With no mempool process there are no copy-on-write faults in emit (x3_put_nonce 2.9% of L's samples in
w1, against ~10% with the v0 feed), which is why emit is 0.69 here and 1.19 there. The roots (3.1 us/tx, r3's wait
2.4-2.5) are now L's largest exec item at this cap. The handles cost 48 MB (peak +0.1-0.2 GB with the extra landed
blocks).

### Admission's account indexes as the kernel's (TL_XE_SRC=1, MEM_CAP=24G) (2026-11-29)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees, bloat1gf, 60 s cold (other settings as below). Not a node-vs-node comparison: xe has not run with peers.*

**What was left in records prep.** With xe's intake, x3_prep skipped an admitted record's walk, recovery and hashes,
but still mapped its accounts and tokens into xi's own index (src-tl/xe/xe_idx.tl): two xi_get probes (a hash, a
16 MiB table, the record's address compared) and two xi_tokid scans per transaction, then wrote xi's indexes over
admission's. Those were the 0.13 us/tx left in "records prep" above.

**Cut.** On the node with the account index open (src-tl/xe/xe_aix.tl, opened by xe_in.tl's xin_init before the
first xi_init), xi's indexes are the account index's and its token ids admission's columns (xe_adm_tcol: pathUSD 0,
AlphaUSD 1, then first come): xi_init sets xi_ax, an admitted record's sender_idx, recip_idx, token_col and fee_col
are kept as they are, and xi_ax_acc / xi_ax_tok only make an account's record (its slot keys, bloom bits, static
flags) or a token's on first sight, behind a 1 MiB filled-byte array. Every other lookup answers from the same index
and columns: xi_get (the fee manager, records admission left without indexes) is xai_find, then xai_insert in the
process that opened the index (the consensus process, admission's and the leader's; a forked process gets XI_NONE,
the generic path); xi_find (the journal's accounts) is xai_find for a record already made; xi_tokid is xe_adm_tcol.
The account index never reuses or evicts an index, so the per-account records, x3's account cache and the kernel's
columns keep theirs for the process's life (no epoch or tag). An index past xi's cap (TL_XE_ACCTS above 1M) or in
the account index's stash (XAI_SLOW, which admission also leaves without indexes) takes the generic path. Without
TL_XE_SRC (the v0 feed, the offline builder) xai is never opened and xi is unchanged.

Box: m4-metal-large FRA, scripts/engine/xe_box.sh run (load.sh txgen tip20 at 150k offered, bloat1gf, MEM_CAP=24G,
bundle `FULL_R3=1 STATE_FILES=xe`, TL_XE_SRC=1 TL_XE=3 TL_FULL_R3=1 TL_FULL_R3_W=2 TL_PAR=0 TL_WARM_BUILD=0
TL_BS_W=1, TL_XE_ACCTS unset), no perf attached. Base = main fe2081d, treatment = fe2081d plus this change
(runtime-identical to the commit). Runs w1 (treatment, dropped) n1 b1 n2 b2 n3 b3. Landed tx/s from the P lines
(blocks of 1,000+ txs, first to last), the split from the XP lines over blocks of 5,000+ txs, L's CPU from
loadprof/breakdown.py (serial_us_tx).

| run | landed tx/s (P) | exe | records prep | x3 fill (ring) | kernel + keys | emit (receipts) | roots (r3 wait) | L CPU / busy | cgroup peak |
|---|---|---|---|---|---|---|---|---|---|
| base b1 / b2 / b3 | 49,682 / 49,617 / 49,262 | 4.75 / 4.81 / 4.90 | 0.134 / 0.134 / 0.134 | 0.756 / 0.761 / 0.747 (0.58 / 0.58 / 0.57) | 0.24 | 0.71 / 0.70 / 0.70 (0.26-0.27) | 3.02-3.20 (2.37-2.54) | 7.45 / 7.42 / 7.45 us, 37% | 23.90-23.96 GB |
| **treatment n1 / n2 / n3** | 49,657 / 49,703 / 49,800 | 4.77 / 4.74 / 4.69 | **0.061 / 0.061 / 0.062** | **0.636 / 0.627 / 0.634** (0.52-0.53) | 0.23-0.24 | 0.69-0.72 (0.27-0.28) | 3.10-3.16 (2.48-2.51) | **7.35 / 7.30 / 7.31 us**, 36% | 23.86-23.93 GB |

(us per landed tx; no OOM.) Medians: records prep 0.134 -> **0.061** (-0.073), x3's fill 0.756 -> 0.634 (-0.12; its
ring part 0.58 -> 0.52), L's CPU 7.45 -> **7.31 us/tx** (-0.14, -1.9%); the exec window 4.81 -> 4.74 moves within
the roots' run-to-run spread (r3's wait 2.37-2.54), and landed tx/s is unchanged (intake bounds it). Instructions
(one more run per arm, perf record -e instructions:u -c 20000 -g on the consensus process for 25 s, ~1.2M landed txs
each): x3_prep with its callees **271 -> 109 per transaction** (xi_get's 111 and xi_tokid's 20 gone; the rest is the
two passes over the records), x3_ring_need with its callees 1,643 -> 1,388. Why the fill drops too is not established:
both arms run the same fill code, and the treatment no longer touches xi's table (2M slots, 16 MiB, at the default
cap), so a smaller cache footprint is the likely cause, not a measured one. Left in records prep (0.06 us): the
records' first lines, read for the first time on L there.

Correctness: GROUP=xe, tests/node/xe_x3 (the builder: xi unchanged), tests/insns_mono, meter --check, scorecard
--check. The admitted path under TL_XE=3 is not in GROUP=xe (tests/xe/in.sh and big.sh run the validator with TL_XE
unset, so x3 never runs there): it was checked with big.sh's run plus TL_XE=3 TL_FULL_R3=1 (34,000 admitted transfers,
a block of 29,000-32,000): REF imports the chain with every root checked in both arms, once the facts fix below is
applied locally (it is not in this change); on main that run fails in both arms.

**Found on the way (main fe2081d, both arms; not fixed here).**
- Under TL_XE_SRC=1 TL_XE=3 the first block of hot transactions is invalid: REF stops with E_GAS_SUM (catch-up code
  24). Admission publishes the head's facts (xe_in.tl xin_pub_facts) once the chain id is known, before the gas
  table is set (gp(GP_TX) and gp(GP_TX_DATA_ZERO) still 0), so the front workers stage those transactions with only
  the expiring nonce's intrinsic gas, and x3, which takes an admitted record's gas as staged, charges 33,446 instead
  of ~55,000 a transfer. TL_XE=1 is not affected (REF passes). Not publishing while gtx is 0 (`if chain == 0 ||
  gtx == 0 || ...`) makes REF pass; those first transactions then take today's path.
- With TL_XE=3 the RPC's eth_getBlockByNumber and eth_getBlockReceipts give from (and feePayer) as the zero address
  for every transaction of the hot segment, with either feed (big_ref.sh: 64,032 differences in a 32,016-transaction
  block); TL_XE=1 gives the senders.

### The fill's and emit's lines fetched ahead, and guessed ring records (TL_XE_SRC=1, MEM_CAP=24G) (2026-11-29)

**Where it was.** A perf profile of L (cpu-clock 2,999 Hz, 25 s, a run of this load on main 68355a9) put x3_ring_need at 7.4%
of L's samples, x3_put_nonce at 4.6% and x3_put_bal at 1.4%. Most of what was left was waiting on lines no prefetch
covered: the table prefetches (bk_state_sprefetch, xn_spfb) stalled on loading the key they hash, from x3_tsp's or a
record's XR_SEEN line last touched a pass before (1.3% of L at that one load); the stage that loads a prefetched table
cell came 8 positions after it; x3_put_bal loaded each account's xi record (its record handle) 8 ahead unprefetched
(0.7% at that load); the kernel seen cells of the evicted hashes were looked up a pass after they were prefetched; and
a write through a handle had only the record's first line fetched (its dirty mark and journal epoch sit 104-152 bytes
in). And in the first pass over the ring after a start (all of a 60 s run: 3M slots at ~50k tx/s), no ring slot has a
record handle yet, so each slot and its evicted hash's seen entry were found by probing the 22M-entry slot table.

**Cut.** (1) perf(xe): x3 prefetches the lines its fill and emit wait on. Those lines are fetched ahead: the keys' lines X3_PFK = 48 positions ahead, the table prefetch
at X3_PFD = 32 (stage 1 at 16), a handle's record whole ahead of a write (xe_nst.tl xn_hpfw), the xi records 16 ahead
in x3_put_bal, and the evicted hashes' kernel seen cells in the passes that look them up. (2) perf(xe): x3_ring_need offers guessed records. A ring slot with
no handle is offered a guessed record. The state's records stay where they were made, and a ring loaded or written in
order puts slot p + 1's record a fixed stride after slot p's and its hash's seen record at a fixed offset; once two
strides (offsets) in a row agree, the next record is offered as the read's handle (st_hint_slot checks it; a wrong
guess costs the line it read, then the probe) and prefetched in place of the table cell. On bloat1gf every guess was
right (x3_gn = x3_gh = 6.0M a run: two a hot transaction); on the offline builder's wrapped ring (TL_NB_RING=3000000,
48,000 TXG transfers) 57,344 of 73,552. Hints only: chains unchanged.

Box: m4-metal-large FRA (EPYC 9254), 4,060 MHz all-core on CPUs 0-7 (gate), scripts/engine/xe_box.sh run (load.sh txgen
tip20 at 150k offered, bloat1gf, MEM_CAP=24G, bundle `FULL_R3=1 STATE_FILES=xe`, TL_XE_SRC=1 TL_XE=3 TL_FULL_R3=1
TL_FULL_R3_W=2 TL_PAR=0 TL_WARM_BUILD=0 TL_BS_W=1 TL_PERFMAP=1), no perf attached. Base = main 386fc444 (past 1812e072's
r3 fix); treatment = 386fc444 plus both commits' code (runtime-identical to them). Runs interleaved b1 t1 b2 t2 b3 t3,
N=3. Landed tx/s from the P lines (blocks of 1,000+ txs, first to last); the split from the XP lines over blocks of
5,000+ txs (~19k txs a block); L's CPU from loadprof/breakdown.py (serial_us_tx). Every run's chain imported by the
full validator (import_ok=1).

| run | landed tx/s (P) | exe | x3 fill (ring+seen) | kernel + keys | emit (receipts) | roots (r3 wait) | L CPU | cgroup peak |
|---|---|---|---|---|---|---|---|---|
| base b1 / b2 / b3 | 58,286 / 58,325 / 58,864 | 4.13 / 4.10 / 4.12 | 0.683 / 0.646 / 0.645 (0.584 / 0.552 / 0.551) | 0.25-0.26 | 0.693 / 0.673 / 0.665 (0.24-0.25) | 2.46-2.53 (1.84-1.91) | 7.77 / 7.66 / 7.63 us | 24.19-24.23 GB |
| **treatment t1 / t2 / t3** | 58,900 / 59,692 / 59,963 | **3.96 / 3.71 / 3.76** | **0.431 / 0.428 / 0.427 (0.333 / 0.333 / 0.330)** | 0.25-0.26 | **0.642 / 0.640 / 0.618** (0.28-0.29) | 2.36-2.59 (1.70-1.94) | **7.43 / 7.42 / 7.36 us** | 24.34-24.40 GB |

(us per landed tx; no OOM.) Medians: the ring and seen fill 0.552 -> **0.333** (-0.219, -40%), x3's fill 0.646 ->
0.428, emit's state writes (emit less receipts) 0.425 -> **0.351** (-0.074; emit 0.673 -> 0.640, its receipts part
reading 0.04 higher), the exec window 4.12 -> 3.76, L's CPU 7.66 -> **7.42 us/tx** (-0.24, -3.1%), landed tx/s 58,325
-> 59,692 (+2.3%, intake-bound). Earlier rounds on main 68355a9, before 1812e072 (void for the record, same direction):
the prefetches alone took L 7.13 -> 7.03, both cuts 7.14 -> 6.86 us/tx. Not covered by this load: a ring whose records
are not in order (a real chain's after a restart, or loaded by trie key) never sees two strides agree, so it never
guesses; after the first pass the handles take over either way.

Correctness: tests/node/xe_x3 (arrival order byte for byte TL_XE unset's, the full validator's all_ok=1 on every input,
canaries caught), tests/node/xe_m1, GROUP=xe, tests/insns_mono, bootstrap, meter --check, scorecard --check.

## xe leader: the block store's writes on a forked writer (TL_BS_W=1) (2026-11-29)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees, bloat1gf, 60 s cold (other settings as below). Not a node-vs-node comparison: xe has not run with peers.*

m4-metal-large FRA (EPYC 9254), scripts/engine/xe_box.sh run as in the section below (load.sh txgen tip20 at
150k offered, bloat1gf, MEM_CAP=32G, bundle `FULL_R3=1 STATE_FILES=xe`, TL_XE=3 TL_FULL_R3=1 W=2 TL_PAR=0
TL_WARM_BUILD=0 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000 TL_FULL_R3_STATS=100), psamp on every run and perf
record of L's thread (cpu-clock 499 Hz, 25 s from ~35 s after the validator starts). Base = main 88e77ad;
treatment = 88e77ad plus this change (runtime-identical to the commit) with TL_BS_W=1. Arms interleaved n1 b1
n2 b2 n3 b3 n4 b4, n1/b1 dropped as warm-up, N=3. L CPU per landed tx from breakdown.py (serial_us_tx, cold
phase, blocks of 100+ txs; ~17-18k txs a block).

**What was on L.** Every finalized block was copied and summed on L twice: rv_store kept it in the serving ring
with a byte-at-a-time copy (3.4-3.6% of L's samples), and bs_put copied it byte by byte into bs_wbuf, ran FNV-1a
over the record (one multiply per byte, bs_sum) and pwrote it (bs_put + bs_sum 6.2-6.3%, plus its pwrite in
kernel time). On the Hand a 3.5 MB block cost 6.5-7.5 ms in bs_put and 6.3 ms in rv_store's copy.

**Cut.** net/bstore.tl bs_wstart (node_start, TL_BS_W=1) forks a writer before the state loads. bs_put on L
builds the record in a 64 MiB shared ring (header with checksum 0 and one 8-byte-word copy of the block),
indexes it at its file offset and returns; the writer sums it (the same FNV-1a over the same bytes) and pwrites
it in order, then publishes the file's written end, which bs_read waits on. rv_store's copy is 8 bytes at a
time (bs_mv), and so is the synchronous bs_put's block copy. File bytes are identical: tests/net_bstore runs its
whole sequence both ways and prints the same file FNV.

| run (N=3 interleaved) | landed tx/s | L CPU us/tx | L busy | bs_* / rv_store of L's samples | writer us/tx |
|---|---|---|---|---|---|
| base b2 / b3 / b4 | 58,397 / 58,358 / 59,123 | 9.03 / 9.15 / 9.20 | 52.8 / 53.4 / 54.4% | 6.29+3.64 / 6.28+3.44 / 6.15+3.44% | - |
| TL_BS_W=1 n2 / n3 / n4 | 58,783 / 58,750 / 59,014 | **8.16 / 8.20 / 8.19** | 48.0 / 48.2 / 48.3% | (no perf) / **0.28+0.32 / 0.23+0.21%** | 0.36-0.38 |

L's CPU -0.94 us/tx (-10%, medians 9.15 -> 8.19), the block store and rv_store from ~9.8% of L's samples to
~0.5%; the checksum and the write (0.36-0.38 us/tx) run in the writer process (wchan bs_wloop, ~0.02 core).
The build window and exe are unchanged (bs_put runs at finalize, outside them) and so is landed tx/s (intake
bounds it at this load). On the Hand (microbench, 40 puts of a 3.5 MB block 15 ms apart): bs_put on the
producer 0.40-0.58 ms with the writer vs 6.5-7.5 ms without; producer instructions 62.6M -> <9.8M per block.

Durability: the same file, records in the same order, torn tails cut at open as before. What changes is when
the bytes reach the kernel: a few ms after bs_put returns. The writer has no death signal: when L dies it
drains the ring, and it holds a flock that bs_open waits on (10 s at most), so a restart never reads a half-
drained store (tests/net_bstore: a producer that exits with 40 records in the ring; all 40 found after
reopen). Lost only if the writer itself is killed with records in the ring (SIGKILL of the process group,
OOM). Default off: with STATE_FILES=disk3 the state's durable head could then pass the store's tip after such a
kill (vg_store_replay exits 64); the in-memory node (full / xe) replays from the store and has no such order.

## xe leader (L): emit and the ring fill prefetch their slot-table cells (2026-11-29)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees, bloat1gf, 60 s cold (other settings as below). Not a node-vs-node comparison: xe has not run with peers.*

m4-metal-large FRA (EPYC 9254), 4,060 MHz all-core on CPUs 0-7 (gate), scripts/engine/xe_box.sh run as
in the section below: load.sh txgen tip20 at 150k offered, bloat1gf, MEM_CAP=32G, bundle `FULL_R3=1
STATE_FILES=xe`, TL_XE=3 TL_FULL_R3=1 W=2 TL_PAR=0 TL_WARM_BUILD=0 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000
TL_FULL_R3_STATS=100 (and DRAIN_TIMEOUT=20), perf record of the validator thread (cpu-clock 499 Hz, 25 s)
and psamp on every run. Base = 4f41a7f, treatment = 4f41a7f plus this commit's code (runtime-identical
to it); both arms with 59ad7a2's @insns lines on r3.tl taken out, since `FULL_R3=1 STATE_FILES=xe` did
not build from 59ad7a2 to 4a99625 (budgets only, no code). Base runs b2 b3 b5 b6 b7; treatment p1 p2 p3
(b7 p1 p2 p3 in a row; three earlier runs without the kernel seen-cell prefetch, n4 n5 n6 interleaved
with b5 b6, read the same but the fill, 0.83-0.85). Per-tx figures from the XP lines over blocks of
5,000+ txs (~18k txs a block, ~190 a run), divided by their txs; L's CPU from psamp (loadprof
breakdown.py serial_us_tx).

**Where it was.** On the base, st_ps (the slot table's probe) was 15.4-15.9% of L's on-CPU samples,
~1.4 us/tx, 85% of them on one instruction: the load of the table cell a probe starts at. Its callers
here: x3_ring_need's reads of the ring slots the block's candidates write (one a transaction; the fill,
0.99 us/tx) and the hot segment's writes of each transaction's new seen entry and ring slot
(x3_put_nonce, in emit), each a key in neither the 22M-entry big table nor the TL_NOCOW overlay, so each
probe misses twice.

**Cut.** store/state.tl bk_state_sprefetch (xe_nst.tl xn_spf, hints only) fetches both cells 16 keys
ahead and the records they name 8 ahead, in x3_ring_need's reads and x3_put_nonce's writes; the balance
writes prefetch their record handles (xn_hpf) and x3_ring_need the kernel's seen cells; x3_keys reuses
the ring slot keys x3_ring_need hashed (one keccak a transaction less) and the new records take their
trie keys in one call (bk_state_sstore_h).

| run | landed tx/s | build window b | exe | fill (prep / ring+seen) | kernel + keys | emit (receipts) | roots | L CPU / busy |
|---|---|---|---|---|---|---|---|---|
| base b2 / b3 / b5 / b6 / b7 | 58,501 / 58,346 / 58,395 / 58,813 / 58,605 | 6.85 / 6.95 / 6.94 / 6.87 / 6.86 | 5.35 / 5.46 / 5.43 / 5.38 / 5.37 | 1.78-1.80 (0.74-0.76 / 0.99-1.00) | 0.36-0.38 | 1.67-1.69 (0.30-0.31) | 1.49-1.58 | 9.02 / 9.06 / 9.02 / 9.01 / 8.99 us, 53% |
| **treatment p1 / p2 / p3** | 58,669 / 59,220 / 59,643 | **6.41 / 6.37 / 6.34** | **4.86 / 4.82 / 4.80** | 1.60-1.65 (0.75-0.78 / **0.81-0.82**) | **0.31-0.35** | **1.39-1.41** (0.30-0.33) | 1.40-1.50 | **8.58 / 8.57 / 8.69 us**, 50-52% |

(us per landed tx.) Emit -0.28 us/tx (-17%), the ring and seen fill -0.18, the keys -0.05: L's exec
window 5.38 -> 4.82 (-10%), the build window 6.87 -> 6.37, L's CPU 9.02 -> 8.58 us/tx (-5%). Landed
tx/s is within noise (intake bounds it). st_ps fell to 2.1% of L's samples (bk_state_sprefetch and its
loads ~3.3%). The record prep (0.75: walk, replay hash and seen key, index lookups) is unchanged: the
v0 feed gives only the sender, so the two keccaks are L's until admission fills XR's replay hash and
seen key. On the Hand (the XE_PIPE=1 XE=3 builder, 48,000 TXG transfers, a small table that stays in
cache) the commit adds ~1,400 instructions a transaction (instructions:u 6.983G -> 7.051G): the
prefetch calls, which pay off only on the node's table.

Correctness: tests/node/xe_x3 (arrival order byte for byte TL_XE unset's, the full validator's
all_ok=1, canaries caught), tests/node/xe_m1, GROUP=xe, and the r3 builder (FULL_R3=1 TL_FULL_R3=1
TL_XE=3 NB_MAXTX=150, CHECK=1 against the full validator's mpt_mem roots): all_ok=1 on the mix (14
blocks) and txg (11).

What is left on L's exec window (4.8 us/tx): the ring and seen fill (0.8: still one read a transaction
past the prefetch), emit's writes (~1.1 without receipts), the record prep (0.75, admission's to take),
the receipts root and the r3 wait (~1.5).

## xe leader (L) split under TL_XE=3 + r3, and the early r3 stream (2026-11-29)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees, bloat1gf, 60 s cold (other settings as below). Not a node-vs-node comparison: xe has not run with peers.*

m4-metal-large FRA (EPYC 9254), 4,060 MHz all-core on CPUs 0-7 (gate), scripts/engine/xe_box.sh run: load.sh
txgen tip20 at 150k offered, bloat1gf, MEM_CAP=32G, bundle `FULL_R3=1 STATE_FILES=xe`, TL_XE=3 TL_FULL_R3=1 W=2
TL_PAR=0 TL_WARM_BUILD=0 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000 (and TL_FULL_R3_STATS=100), perf record of
the validator's main thread (cpu-clock 499 Hz, 25 s) and psamp on every run. Base = main d0cf3f7 (on 13034ada's
codegen); treatment = the same tree plus ba4fcf3's code (runtime-identical to the commit). Arms interleaved
b2 n3 b3 n4 b4 n5, N=3. Landed tx/s from the node's P lines (blocks of 1,000+ txs over the phase); per-tx
figures are summed over blocks of 5,000+ txs (~18k txs a block, ~185 blocks a run) and divided by their txs.

**Where L's time goes (base, us per landed tx; medians of b2-b4, b1 the same):**

| stage (XP / P fields) | us/tx | what it is |
|---|---|---|
| feed (XP feed_us) | 0.25 | the v0 feed from the mempool |
| select (XP sel_us) | 0.01 | xe_sel_take |
| x3 records (x3_prep_ns) | 0.79 | walk, replay hash and seen key (keccak), index lookups; senders come from the feed |
| x3 fill (x3_fill_ns - prep) | 0.04 | cold cells (x3_fill 0 a block once warm) |
| x3 kernel + keys (x3_k_ns) | 0.38 | xe_tx ~0.2, the segment's keccak keys |
| emit (x3_emit_ns) | 1.54 | balances, seen entries and ring slots into the node state (st_ps probes of the 22M-entry slot table: 8.5% of L's CPU), receipts 0.26 |
| rest (x3_rest_us / txs) | 0.02 | ~0.4 ms a block: the seam's imp_execute (senders, block begin and end, ~20 general txs), x3_after |
| roots (P root_us) | 2.56 | receipts root ~0.7, r3 stream at the root and its wait ~1.8 (r3s_wait 8.9-9.3% of L's wall) |
| **exe (XP exe_us)** | **5.33** | the sum of the six above |
| seal (P seal_us) | 1.19 | tx root, block assembly, ovl_seal, decode and keep, receipts save |
| send (P send_us) | 0.12 | broadcast |
| finalize (F fin_us) | 1.20 | block decoded again, mempool removal, state write set |
| build window (P b) | 6.81-6.92 | feed through seal |

L's thread is on CPU 8.6-8.7 us per landed tx and busy ~49% of the wall (psamp: R 49%, np_poll 41.5%,
r3s_wait 9%): at ~59k tx/s L is not the bottleneck (each block takes every ready ref: ready=0 after selection;
the mempool process runs ~0.93 core and its two children ~0.8 each). Of L's on-CPU samples (base b1): execution
46.5% (JIT keccak 10.8, st_ps 8.6, kernel time 3.8), consensus/poll/intake 21.6% (block store bs_put + bs_sum
7.1, rv_store 3.1, mempool), finalize 16.8% (decode 3.7, kernel 3.7), seal 15.1%. x3_gen_ns read ~20,000
ns: it divided the block's rest (~0.4 ms) by its ~20 general transactions; the XP line now prints the rest per
block (x3_rest_us) and its parts.

**Cut: the hot segment's records go to r3 when written (ba4fcf3).** xe_hot_put streams the segment's dirty
records to r3 right after writing them (store/state_r3.tl sr3_early), so r3's workers apply and hash them
during the receipts, the general segment and the receipts root instead of after the close.

| run (N=3 interleaved) | landed tx/s | build window b | exe | roots | r3 wait | emit | L CPU / busy |
|---|---|---|---|---|---|---|---|
| base b2 / b3 / b4 | 58,993 / 58,993 / 58,652 | 6.81 / 6.85 / 6.92 | 5.28 / 5.33 / 5.39 | 2.47 / 2.56 / 2.62 | (in roots) | 1.55 / 1.54 / 1.54 | 8.70 / 8.62 / 8.66 us, 49-50% |
| early stream n3 / n4 / n5 | 59,237 / 58,654 / 58,857 | **5.99 / 6.09 / 6.02** | **4.45 / 4.58 / 4.49** | **1.49 / 1.62 / 1.50** | 0.78 / 0.88 / 0.78 | 1.74 / 1.74 / 1.77 | 8.68 / 8.70 / 8.71 us, 50% |

(us per landed tx.) L's exec window -0.83 us/tx (-16%), the build window -0.83 (-12%), the roots -1.0 with
emit +0.2 (the stream moved into it); r3s_wait 8.9-9.3% -> 4.2-4.9% of L's wall. CPU is unchanged (the cut
removes waiting, not work) and landed tx/s is unchanged within noise, since intake bounds it at this load. A
second cut, closing r3's block before the receipts root (the state root then only waits), measured no gain
(n2 vs n1, one run each: wait 0.93 vs 0.86 us/tx) and was dropped. Correctness: the offline builder with r3
(FULL_R3=1, TL_FULL_R3=1, TL_XE=3, NB_MAXTX=150) builds the mix (general segments, struck and re-executed
blocks) and txg chains whose every state root the full validator (mpt_mem roots) checks: all_ok=1 (14 and 62
blocks); tests/node/xe_x3 and xe_m1 unchanged.

What is left for ~5 us/tx: emit's state-table inserts (st_ps, ~0.7), the receipts root and the rest of the
keccak (JIT keccak 17% of L's CPU), the r3 wait (0.8), seal (1.2) and finalize (1.2, a second decode of the
block), and the block store's checksum and copies on L (~0.6).

## xe e2e: TL_XE=1 vs TL_XE=3 under load (2026-11-29)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees, bloat1gf, 60 s cold (other settings as below). Not a node-vs-node comparison: xe has not run with peers.*

m4-metal-large (EPYC 9254), performance governor, 4.06 GHz all-core on CPUS=0-7 before and after, scripts/engine/xe_box.sh (load.sh txgen tip20 at 150k offered, bloat1gf, TXGEN_PIPES=4, --max-pending 0, COLD=1, 60 s cold phase, TL_RPC_HOLD=110000 TL_POOL_PENDING=120000 TL_PAR=0 TL_WARM_BUILD=0), MEM_CAP=32G (diagnostic: the scoreboard's 24G waits on intake without the mirrored mempool process), STATE_FILES=xe bundle at main c1eaf09, r3 off, arms interleaved, N=3. Landed tx/s is load.sh's tps.

| arm | tps (rounds 1-3) | block p50 / p99 ms | kernel txs / passed |
|---|---|---|---|
| TL_XE=1 (X-M1 gather -> kernel -> write-back inside imp_execute) | 40,213 / 39,870 / 39,930 | 314-316 / 428-429 | 2.49-2.51M / 2.4-2.5k (self-transfers) |
| **TL_XE=3** (hot segment first on the kernel over persistent arenas) | **43,753 / 44,671 / 44,104** | 293-295 / 428-429 | (per-block XP counters; not summed in this run) |

With r3 roots (TL_FULL_R3=1, W=2; a second bench box, bundle FULL_R3=1 at 354a3559, N=2; landed counted from the node's P lines because load.sh's RPC summary times out at this rate, and the P-line count reads ~4.5% above load.sh where both exist): TL_XE=3 ~55.7k / ~56.1k, TL_XE=1 ~53.1k / ~52.3k; x3_hot 3,135,139 of 3,138,290 transactions (99.9%), x3_fill 20,000, leader exec window 7.5 us/tx including the root wait. Same box at 4be7d33b: full node + r3 40,499 / 40,700 / 40,128 (load.sh); TL_XE=1 without r3 40,004 / 39,711 / 39,891 (load.sh).

## xe TL_XE=3: the pipeline's hot segment on the kernel, builder bench (2026-11-29)

*Scope: offline bench of xe's kernel or builder, tip20 hot shape, two tokens, pathUSD fees; no node.*

m4-metal-large (EPYC 9254), performance governor, 4.04 GHz all-core on CPUs 0-7 (before and after), main 7994e09, scripts/node-build/bench.sh XE_PIPE=1 (the STATE_FILES=xe pipeline's propose path), TXG=1 ACCOUNTS=1000 PER=48 FEED=4000 VALID=25, TASKSET=4 (one core), 48,000 transfers, three arms interleaved, N=3:

| arm | builder tx/s (RESULT tx_per_s) | exec tx/s (exec_tx_s) | per hot tx |
|---|---|---|---|
| TL_XE unset (the seam: build-mode imp_execute, senders recovered inside it) | 24,475 / 24,369 / 24,501 | 27,478 / 27,320 / 27,457 | |
| TL_XE=1 (X-M1: gather -> kernel -> write-back inside imp_execute) | 27,037 / 26,888 / 27,125 | 30,716 / 30,429 / 30,778 | gather 0.83, kernel 0.17, write-back 0.21 us |
| **TL_XE=3** (hot segment on the kernel over persistent arenas, one write per key) | **74,792 / 74,780 / 74,577** | **111,179 / 111,690 / 110,027** | records 8.0 us (sender recovery: the builder's v0 records carry no sender), kernel + keys 0.30, emit 0.62 (receipts 0.21) |

Chains are identical to TL_XE unset on every input of tests/node/xe_x3. With admission filling XR's sender, replay hash, seen key, account indexes and token columns (ADMIT), the 8.0 us/tx of record completion leaves L and its exec window is ~0.9 us/tx.

## xe X-M1: the serial kernel inside the offline builder (2026-11-29)

*Scope: offline bench of xe's kernel or builder, tip20 hot shape, two tokens, pathUSD fees; no node.*

m4-metal-large (EPYC 9254), performance governor, ~4.06 GHz all-core on CPUs 0-7, main 6bab3e5, scripts/engine/xe_m1_bench.sh (A_CPU=4, N=3 interleaved, ACCOUNTS=1000 PER=48 FEED=4000 VALID=25, 48,000 transfers in 4,000-tx blocks), exec window = imp_execute less the state and receipts roots, microsecond timer. Chains with TL_XE=1 and unset are cmp-identical (tests/node/xe_m1), and the shadow mode agrees on all 48,000 transactions.

| input | today's serial path (fast lanes) | xe (TL_XE=1) | xe: gather / kernel / write-back |
|---|---|---|---|
| TXG=1 (txgen tip20 preset) | 5.343 us/tx (5.333-5.351) | **1.639 us/tx (1.638-1.645)**, 3.26x | 0.681 / 0.171 / 0.201 us/tx |
| MIX "0 0 0 0 1" (expiring) | 5.157 (5.145-5.557) | **1.616 (1.612-1.618)**, 3.19x | 0.665 / 0.169 / 0.198 |

Instructions (deterministic, development machine): TXG 64,882 -> 21,455 per tx (gather 6,262, kernel 1,371, write-back 3,557, the import's own ~10.3k). The rest of the 1.64 us is the import's loop, receipts and their trie puts. Analysis: docs/EXEC_ENGINE.md section 1; design: docs/engine/xe_m1.md.

## xe X-M0: microbenchmarks for the in-memory execution engine (2026-11-28)

*Scope: offline bench of xe's kernel or builder, tip20 hot shape, two tokens, pathUSD fees; no node.*

m4-metal-large (EPYC 9254), governor performance, 4.04 GHz all-core on CPUS=0-7 under load, 1,536 reserved 2 MiB hugepages, main e65bdd2, N=3 interleaved, medians. Scripts: scripts/engine/xe_kern.sh (CPU=2) and scripts/engine/xe_sys.sh (CPUS=0-7, RING_PAIRS='0:1 0:6'). Analysis and the cost model: docs/EXEC_ENGINE.md sections 1-3.

| Measurement | Result |
|---|---|
| xe kernel, TIP-20 transfer + fee + expiring nonce, 1 core, 20,000 / 1,000,000 accounts, prefetch 8, hugetlb | **102.8 / 126.7 ns/tx** (no prefetch 211.8 / 257.7) |
| kernel parts at 20,000 accounts (record stream, fee, transfer, nonce) | 28.3, 6.4, 9.5, 56.7 ns |
| keccak per tx, the seen slot key only, 8-way | 63 ns (all five storage keys 316; six trie paths 378) |
| account index lookup, 1M / 16M accounts, 32 B cells, pf16, hugetlb (tl / C) | 19.3 / 26.2 ns (C 11.1 / 16.5) |
| SPSC ring, 64 B records, batch 64, same CCD / across CCDs | 8.65 / 34.8 ns per record |
| barrier over 8 pinned processes (2 CCDs), spin / futex after spin | 569 / 816 ns |
| first touch of a 4 KiB shared page / after MADV_POPULATE_WRITE | 2,195 / 9 ns |
| today's builder, serial execution (reference) | 5.55 us/tx (docs/PERF.md, fa7a8adb) |

Reading: the hot-shape kernel is ~50x under the 5 us/tx execution budget, so xe's 100k depends on intake and admission (~58 us/tx today), the state root on r3's workers, and moving values into and out of the kernel's columns, not on parallel execution.

## Current: bloat10gf, Rust tempo vs disk2 at main 709e99f9 (2026-11-24)

The headline comparison as it stands, re-measured on one idle host with the
corrected (funded) load of "Funded re-baseline" below. Sections after this
one are history, each on its own commit.

- Host: boxctl box bench box 1 (m4-metal-small, FRA: AMD
  EPYC 4245P, 6 cores / 12 threads, 46 GB RAM, two 894 GB NVMe), nothing else
  running. `SD` on the second NVMe, XFS with reflinks (each load's datadir
  copy is a reflink).
- Rust tempo 1.19.0 (697ea978); tempolang `STATE_FILES=disk2` bundle at
  main 709e99f9 (0.1.0-tempolang+709e99f9e9f6), run as `tempolang@disk2`.
- bloat10gf (`SIZE_MIB=10240 BLOAT_BALANCE=16777215`), generated on the box;
  its genesis is byte-identical to dev-georgios's.
- `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`, txgen `tip20` at 50,000 tx/s
  offered, 90 s cold then 90 s warm, 1,000 senders a phase. **txgen ran on
  `TXGEN_CPUS=8-11` (4 threads), against 8 cores on dev-georgios**, so
  absolute rates here are this host's and are not comparable with the
  dev-georgios rows below; the ratio is the result.
- One import per implementation; loads N=3, rotated (Rust, disk2 / disk2,
  Rust / Rust, disk2). Load averages (1 min) at load start: Rust 0.1, 1.7,
  9.6; disk2 8.2, 2.4, 9.2 (the previous run's node winding down).
- Box-specific: bash refuses `ulimit -Sn unlimited` as root, which
  bench-e2e.nu's pipeline runs; the box's copy of tempo's
  `contrib/bench/txgen/helpers.nu` says `ulimit -Sn hard`. disk2's
  startup axis commits blocks into the imported datadir (a copy then exits
  64, "disk state ahead of the block store"), so loads run on an import
  made without the startup axis, and startup is measured after them.

```
export SD=/data/sd TL_FRONT_DISK2=<disk2 bundle> TL_DATADIR_V1=1 CPUS=0-7 TXGEN_CPUS=8-11 \
  MEM_CAP=24G COLD=1 TXGEN_TEMPO_BIN=... TXGEN_BENCH_BIN=...     # as root
SIZE_MIB=10240 BLOAT_BALANCE=16777215 sh scripts/storage/setup.sh bloat10gf
sh scripts/storage/run.sh bloat10gf "import disk" reth
sh scripts/storage/run.sh bloat10gf "import disk" tempolang@disk2
DURATION=90 TPS=50000 READY_TIMEOUT=1800 sh scripts/storage/run.sh bloat10gf load reth   # x3, rotated
DURATION=90 TPS=50000 READY_TIMEOUT=1800 sh scripts/storage/run.sh bloat10gf load tempolang@disk2
```

| Metric | Rust tempo | tempolang disk2 (709e99f9) |
|---|---|---|
| **Load, cold: tx/s** | **26,300 [26,231-26,303]** | **4,460 [4,430-4,468]** (5.9x behind) |
| **Load, warm: tx/s** | **25,457 [25,405-25,510]** | **4,489 [4,488-4,491]** (5.7x behind) |
| Cold Mgas/s | 1,376 | 233 |
| Block p50 / p99, cold | 296 / 430 ms | 289 / 420 ms |
| Block p50 / p99, warm | 297 / 427 ms | 289 / 418 ms |
| Included per block, cold | ~7,900 | ~1,390 |
| Device read per transaction, cold / warm | 380 / 103 B | 2,505 / 58 B |
| Funding failures | 0 | 0 |
| Node CPU, both phases | 1,313 s | 425 s |
| Peak RSS under load | 0.35 GB | 20.6 GB |
| Import wall time | 485 s | **82 s [81-83]** (N=2) |
| Import peak RSS | 14.1 GB | 3.68 GB |
| Write amplification (device / dump) | 8.07x | 2.25x |
| Datadir | 27.7 GB | **6.91 GB** |
| Startup to ready (after the loads) | 0.22 s | 2.78 s |

- **disk2 is 5.9x behind Rust cold and 5.7x warm on the same host.**
  Both cut blocks every ~290 ms; Rust puts ~5.7x more transfers in each, at
  3.1x disk2's node CPU. disk2 reads 6.6x Rust's bytes per cold
  transaction, and less than Rust once warm (58 vs 103 B): the warm gap is
  not the disk.
- **Import and size are disk2's**: 5.9x faster, a quarter of the
  datadir, 3.6x less written.
- Peak RSS under load is 20.6 GB of the 24 GiB cap (no OOM kill).
- Rust's 26,300 here against 34,663 on dev-georgios: this host's txgen had 4
  threads and its cores differ. Its node used the same CPU (1,313 s vs
  1,278 s) and the same block cadence; whether txgen or the cores set the
  difference was not separated.

### Rerun at main d8630e8c on the same box model (2026-11-24)

Same method and box model (m4-metal-small FRA, AMD EPYC 4245P, 6 cores /
12 threads, bench box 2), disk2 bundle 0.1.0-tempolang+d8630e8cc98a
(includes 9066a0d5, the M2 WAL syncer). bloat10gf generated on the box;
imports N=1, loads N=3 rotated, startup last. Load averages at load start
3.5-11.2 (the previous node winding down).

| Metric | Rust tempo | disk2 709e99f9 (above) | **disk2 d8630e8c** |
|---|---|---|---|
| Load, cold: tx/s | 25,727 [25,659-25,874] | 4,460 | **4,064 [4,048-4,086]** (6.3x behind) |
| Load, warm: tx/s | 25,006 [24,856-25,062] | 4,489 | **3,945 [3,887-4,007]** (6.3x behind) |
| Block p50 / p99, cold | 298 / 414 ms | 289 / 420 ms | 383 / 1,583 ms |
| Device read per tx, cold / warm | 388 / 105 B | 2,505 / 58 B | 2,614 / 75 B |
| Node CPU, both phases | 1,312 s | 425 s | 928 s |
| Peak cgroup memory under load | 19.4 GB | 12.9 GB | 15.7 GB |
| Import | 494 s | 82 s | 76 s |
| Datadir | 27.7 GB | 6.91 GB | 6.91 GB |

- **On this box d8630e8c's disk2 is 9% below 709e99f9's, not 2x above it**:
  dev-georgios measured 9,251 cold for 9066a0d5 (Rust 34,171 there). Its
  node now spends 2.2x the CPU (928 s against 425 s) across many more
  processes (split mempool, 32 front workers, 8 root workers), and
  `CPUS=0-7` on a 6-core box is 4 cores and their hyperthreads; blocks
  slowed from 289 to 383 ms p50, with a 1.6 s p99. Likely CPU-bound on
  this host (not profiled here). The next run is on an m4-metal-large
  (24 cores), where `CPUS=0-7` are 8 cores, as on dev-georgios.

### m4-metal-large, and d8630e8c halves disk2's load (2026-11-25)

The same method on a boxctl m4-metal-large (bench box 3, FRA2: AMD
EPYC 9254, 24 cores / 48 threads, 377 GiB RAM; `SD` on XFS with reflinks on a
3.5 TB NVMe), where `CPUS=0-7` are 8 distinct cores, as on dev-georgios.
txgen on `TXGEN_CPUS=8-15` (8 cores, as on dev-georgios). bloat10gf
generated on the box; one import each, loads N=3 rotated. Load averages
(1 min) at load start 3.0-11.6.

| Metric | Rust tempo | disk2 d8630e8c (main) | **disk2 6efbd844 (= 9066a0d5)** |
|---|---|---|---|
| Load, cold: tx/s | 24,240 [24,223-24,601] | 2,656 [2,646-2,704] | **5,280 [5,279-5,727]** |
| Load, warm: tx/s | 23,899 [23,842-23,970] | 2,767 [2,710-2,887] | **5,816 [5,797-5,864]** |
| Block p50 / p99, cold | 290 / 471 ms | 397 / 1,638 ms | 382 / 591 ms |
| Device read per tx, cold / warm | 416 / 122 B | 2,442 / 92 B | 1,291 / 46 B |
| Node CPU, both phases | 1,437 s | 1,016 s | 710 s |
| Import / datadir | 677 s / 27.7 GB | 99 s / 6.91 GB | 98 s / 6.91 GB |

- **d8630e8c ("root workers take root-ahead bases as readers of the node's
  view") halves disk2 under load**: 2,656 against 5,280 cold, ranges far
  apart, p99 2.8x longer, 1.9x the bytes read per cold transaction.
  9066a0d5..d8630e8c holds no other code change (99f2a153 is docs). The
  arms ran 50 minutes apart on the box, not interleaved: the 6efbd844 arm
  was added after the d8630e8c one, and its interleaved d8630e8c runs could
  not start (exit 64, a datadir the startup axis had run).
- **The 9,251 cold of dev-georgios (6efbd844) is 5,280 here**: dev-georgios
  is an EPYC 4585PX (Zen 5, ~5.1 GHz) against this 9254 (Zen 4, ~4.15 GHz),
  and disk2's validator thread is the cap. Rust falls less between the
  hosts (34,171 to 24,240). On this host 6efbd844 is 4.6x behind Rust cold.
- On the m4-metal-small (above) d8630e8c did 4,064 cold: a slower CPU but
  faster per core than the 9254 here, and its arm also ran on d8630e8c.

### m4-metal-large at main 5f46c19d, d8630e8c reverted (2026-11-25)

Same box model and method as the subsection above (bench box 4,
EPYC 9254, `CPUS=0-7`, `TXGEN_CPUS=8-15`), disk2 bundle
0.1.0-tempolang+5f46c19d (5e5402f3's revert of d8630e8c, 35e07df4's root
rings, b83c634f's two root processes on CPUs 16-23, bddfdbd4). Arms
interleaved and rotated; load averages at load start 3.0-15.4.

| Metric | Rust tempo | disk2 5f46c19d | disk2 6efbd844 (above) | disk2 d8630e8c (above) |
|---|---|---|---|---|
| Load, cold: tx/s | 23,874 [23,709-23,916] | **5,401 [5,384-5,420]** (4.4x behind) | 5,280 | 2,656 |
| Load, warm: tx/s | 23,419 [23,384-23,632] | **5,856 [5,838-5,893]** (4.0x behind) | 5,816 | 2,767 |
| Block p50 / p99, cold | 291 / 451 ms | 374 / 575 ms | 382 / 591 ms | 397 / 1,638 ms |
| Device read per tx, cold / warm | 425 / 124 B | 1,804 / 52 B | 1,291 / 46 B | 2,442 / 92 B |
| Node CPU, both phases | 1,434 s | 724 s | 710 s | 1,016 s |
| Import / datadir | 676 s / 27.7 GB | 97 s / 6.91 GB | 98 s | 99 s |

- The revert restores disk2 to 6efbd844's rate (5,401 vs 5,280 cold, within
  6efbd844's range); the root rings and two root processes add no measurable
  rate on this host. The affinity of b83c634f logged no errors under the
  `CPUS=0-7` cgroup.

### m4-metal-large at main 5aea7b1b (2026-11-25)

Same box model and method (bench box 5, EPYC 9254, `CPUS=0-7`,
`TXGEN_CPUS=8-15`), disk2 bundle 0.1.0-tempolang+5aea7b1b (adds 2047cb48's
build child at its block and ba746d40's path-copying forked builder since
5f46c19d). Rust tempo 1.19.0 (the release binary) and txgen ca43732, rebuilt
on the hosted Hand (same versions as above). Arms rotated; load averages at
load start 2.6-13.3.

| Metric | Rust tempo | **disk2 5aea7b1b** | disk2 5f46c19d (above) |
|---|---|---|---|
| Load, cold: tx/s | 24,168 [24,094-24,357] | **5,512 [5,505-5,996]** (4.4x behind) | 5,401 [5,384-5,420] |
| Load, warm: tx/s | 23,809 [23,745-23,904] | **5,981 [5,961-5,982]** (4.0x behind) | 5,856 [5,838-5,893] |
| Block p50 / p99, cold | 291 / 471 ms | 379 / 579 ms | 374 / 575 ms |
| Device read per tx, cold / warm | 419 / 122 B | 1,809 / 50 B | 1,804 / 52 B |
| Node CPU, both phases | 1,437 s | 718 s | 724 s |
| Import / datadir | 674 s / 27.7 GB | 97 s / 6.91 GB | 97 s / 6.91 GB |

- +2% cold, +2% warm over 5f46c19d, ranges overlapping (the same
  validator-thread cap): the build-path changes hold, no regression.

### m4-metal-large at main 09ebed8a (2026-11-25)

Same method (`CPUS=0-7`, `TXGEN_CPUS=8-15`, N=3 rotated), disk2 bundle
0.1.0-tempolang+09ebed8a (5fcbcccf's radix staged sort, d5a93381's galloping
union, 09ebed8a's reader index reload, 8233c757/988508b0's kept-root export).
Box bench box 6: the same EPYC 9254 but its disks are SSDs behind a
Dell PERC H755N (`SD` on one 3.5 TB volume), not direct NVMe as on the
earlier m4-metal-large boxes, so Rust is ~5% lower here; compare the arms
within this box.

| Metric | Rust tempo | **disk2 09ebed8a** | disk2 5aea7b1b (other box) |
|---|---|---|---|
| Load, cold: tx/s | 22,872 [22,856-23,025] | **6,439 [6,412-6,443]** (3.6x behind) | 5,512 |
| Load, warm: tx/s | 22,826 [22,760-22,997] | **6,465 [6,413-6,473]** (3.5x behind) | 5,981 |
| Block p50 / p99, cold | 289 / 433 ms | 370 / 557 ms | 379 / 579 ms |
| Device read per tx, cold / warm | 428 / 72 B | 2,283 / 41 B | 1,809 / 50 B |
| Node CPU, both phases | 1,440 s | 746 s | 718 s |
| Import / datadir | 693 s / 27.7 GB | 99 s / 6.91 GB | 97 s |

- disk2 +17% cold, +8% warm over 5aea7b1b (other box) while Rust lost 5%
  between the boxes: the store work since 5aea7b1b is the gain. The gap to
  Rust narrows from 4.4x to 3.6x.

### m4-metal-large at main cda3d973 (2026-11-25)

Same method, disk2 bundle 0.1.0-tempolang+cda3d973 (a6197a6a stages with
hashed keys; 9f8916f5 and a7ed5f6d load the child's overlay and reap it
after the broadcast; 372bd4e5's root fix). Box bench box 7, EPYC
9254, direct NVMe (Micron 3.84 TB), as the 5aea7b1b box.

| Metric | Rust tempo | **disk2 cda3d973** | disk2 09ebed8a (PERC box) | disk2 5aea7b1b (NVMe box) |
|---|---|---|---|---|
| Load, cold: tx/s | 24,438 [24,041-24,519] | **6,653 [6,648-6,656]** (3.7x behind) | 6,439 | 5,512 |
| Load, warm: tx/s | 23,923 [23,719-23,962] | **6,718 [6,702-6,721]** (3.6x behind) | 6,465 | 5,981 |
| Block p50 / p99, cold | 290 / 467 ms | 371 / 595 ms | 370 / 557 ms | 379 / 579 ms |
| Device read per tx, cold / warm | 416 / 122 B | 1,036 / 39 B | 2,283 / 41 B | 1,809 / 50 B |
| Node CPU, both phases | 1,437 s | 746 s | 746 s | 718 s |

- Against the same-disk 5aea7b1b row: +21% cold, +12% warm, with Rust within
  1%. a6197a6a halves the device bytes read per cold transaction (1,809 to
  1,036). The gap to Rust is 3.7x cold.

### m4-metal-large at main 5e0501a8 (2026-11-26)

Same method, disk2 bundle 0.1.0-tempolang+5e0501a8 (da262cc8: a reader's
advance merges only the appended layers; 1a7caa9e, 70ae35a7, 0d63b9a3 in
TL_PAR's workers). Box bench box 8, EPYC 9254, direct NVMe
(Samsung PM9A3 3.84 TB).

| Metric | Rust tempo | **disk2 5e0501a8** | disk2 cda3d973 (NVMe box) |
|---|---|---|---|
| Load, cold: tx/s | 24,215 [24,091-24,321] | **6,751 [6,716-6,798]** (3.6x behind) | 6,653 [6,648-6,656] |
| Load, warm: tx/s | 23,739 [23,585-23,741] | **6,760 [6,734-6,799]** (3.5x behind) | 6,718 [6,702-6,721] |
| Block p50 / p99, cold | 290 / 437 ms | 380 / 565 ms | 371 / 595 ms |
| Device read per tx, cold / warm | 419 / 123 B | 1,425 / 45 B | 1,036 / 39 B |
| Node CPU, both phases | 1,437 s | 741 s | 746 s |
| Import / startup | 674 s / 0.27 s | 94 s / 2.81 s | 97 s / 3.52 s |

- +1.5% cold, +0.6% warm over cda3d973 on another box of the same plan and
  disk type, ranges apart cold: within host-to-host noise. Rust is 1% lower.

### m4-metal-large at main 0b4faae4 (2026-11-26)

Same method, disk2 bundle 0.1.0-tempolang+0b4faae4 (e0c80f96: a forked
builder puts its new slot entries in the overlay; 25deba2e's WAL repair).
Box bench box 9, EPYC 9254, direct NVMe (`SD` on a Samsung PM9A3
3.84 TB).

| Metric | Rust tempo | **disk2 0b4faae4** | disk2 5e0501a8 (NVMe box) |
|---|---|---|---|
| Load, cold: tx/s | 24,147 [23,954-24,315] | **7,236 [7,188-7,263]** (3.3x behind) | 6,751 [6,716-6,798] |
| Load, warm: tx/s | 23,814 [23,677-23,850] | **7,194 [7,127-7,277]** (3.3x behind) | 6,760 [6,734-6,799] |
| Block p50 / p99, cold | 290 / 459 ms | 380 / 566 ms | 380 / 565 ms |
| Device read per tx, cold / warm | 420 / 123 B | 1,318 / 41 B | 1,425 / 45 B |
| Node CPU, both phases | 1,434 s | 732 s | 741 s |
| Import / startup | 678 s / 0.27 s | 84 s / 2.23 s | 94 s / 2.81 s |

- +7% cold, +6% warm over 5e0501a8, ranges apart; Rust within 0.3%. Blocks
  hold the same cadence and carry more transfers (e0c80f96's overlay puts
  take the builder's slot inserts off the shared pages).

### m4-metal-large at main 29247689 (2026-11-26)

Same method, disk2 bundle 0.1.0-tempolang+29247689 (disk2 holds the
expiring-nonce ring and seen set resident). Box bench box 10,
EPYC 9254, direct NVMe (`SD` on a Micron 3.84 TB).

| Metric | Rust tempo | **disk2 29247689** | disk2 0b4faae4 (PM9A3 box) |
|---|---|---|---|
| Load, cold: tx/s | 24,394 [24,310-24,479] | **8,533 [8,491-8,546]** (2.9x behind) | 7,236 [7,188-7,263] |
| Load, warm: tx/s | 24,038 [23,848-24,090] | **8,295 [8,291-8,340]** (2.9x behind) | 7,194 [7,127-7,277] |
| Block p50 / p99, cold | 290 / 471 ms | 368 / 543 ms | 380 / 566 ms |
| Device read per tx, cold / warm | 415 / 122 B | 36 / 37 B | 1,318 / 41 B |
| Node CPU, both phases | 1,432 s | 803 s | 732 s |
| Import / startup | 687 s / 0.29 s | 87 s / 2.27 s | 84 s / 2.23 s |

- +18% cold, +15% warm over 0b4faae4, ranges apart; Rust within 1%. Cold
  device reads per transaction fall from 1,318 to 36 B: the nonce ring no
  longer reads from disk. Node CPU rises 10% with the extra transfers.

### m4-metal-large at a12cc61c, disk3 M1 (2026-11-26)

Same method with three arms: Rust 1.19.0, disk3 and disk2, both bundles
0.1.0-tempolang+a12cc61c6f99. disk3 still roots through v2 kept layers (not
r3), with prefetch (TL_V3_PF) off and no resident nonce ring, so this is
the M1 baseline, not the target. Box bench box 11, EPYC 9254,
direct NVMe.

| Metric | Rust tempo | **disk3 a12cc61c** | disk2 a12cc61c |
|---|---|---|---|
| Load, cold: tx/s | 24,311 [24,280-24,314] | **8,366 [8,327-8,367]** (2.9x behind) | 9,058 [9,048-9,087] |
| Load, warm: tx/s | 23,847 [23,785-23,849] | **8,349 [8,348-8,367]** (2.9x behind) | 8,674 [8,662-8,679] |
| Block p50 / p99, cold | 290 / 470 ms | 366 / 485 ms | 371 / 558 ms |
| Block p50 / p99, warm | 290 / 455 ms | 370 / 489 ms | 361 / 494 ms |
| Device read per tx, cold / warm | 417 / 123 B | 1,133 / 36 B | 49 / 52 B |
| Node CPU, both phases | 1,434 s | 734 s | 827 s |
| Load memory peak (cgroup) | 19.5 GB | 14.2 GB | 18.5 GB |
| Import / startup | 678 s / 0.27 s | 84 s / 2.17 s | 84 s / 2.21 s |
| Datadir | 27.7 GB | 6.91 GB | 6.91 GB |

- disk3 trails disk2 by 8% cold and 4% warm. Its cold reads per
  transaction (1,133 B against disk2's 49 B) are the nonce reads disk2's
  resident ring removed: the ring is disk3's next item.
- The import is the same v2 datadir for both, so time and size match.

### m4-metal-large at a2a67cf6, disk3 M1b (2026-11-26)

Same method and three arms as M1, bundles 0.1.0-tempolang+a2a67cf600df
(disk3 holds the expiring-nonce ring resident; roots through v2 by
default). Box bench box 12, the same server as M1's
bench box 11 (EPYC 9254, direct NVMe). Box clock: governor
schedutil; node cores 0-7 averaged 3.1 GHz over the loads, above 3.5 GHz
in 59% of 10 s samples, and peaked at 4.15 GHz. A 1 s single-core sha3-256
micro gave 1.749M (start) and 1.731M (end) 64-byte hashes/s in Python,
and `openssl speed -evp sha3-256` 182 MB/s at 64 B after the run. Not
throttled; Rust is within 2% of M1 on this server.

| Metric | Rust tempo | **disk3 a2a67cf6** | disk2 a2a67cf6 |
|---|---|---|---|
| Load, cold: tx/s | 23,886 [23,865-23,973] | **9,342 [9,322-9,400]** (2.6x behind) | 8,989 [8,957-9,032] |
| Load, warm: tx/s | 23,494 [23,326-23,625] | **9,030 [8,980-9,077]** (2.6x behind) | 8,579 [8,540-8,583] |
| Block p50 / p99, cold | 290 / 468 ms | 365 / 495 ms | 370 / 590 ms |
| Block p50 / p99, warm | 291 / 471 ms | 353 / 487 ms | 357 / 485 ms |
| Device read per tx, cold / warm | 424 / 124 B | 49 / 52 B | 51 / 51 B |
| Node CPU, both phases | 1,441 s | 780 s | 829 s |
| Load memory peak (cgroup) | 19.6 GB | 14.7 GB | 18.5 GB |
| Import / startup | 680 s / 0.28 s | 82 s / 2.58 s | 83 s / 2.54 s |
| Datadir | 27.7 GB | 6.91 GB | 6.91 GB |

- disk3 now leads disk2 by 4% cold and 5% warm (M1: 8% and 4% behind).
  Over M1 disk3 gains 12% cold and 8% warm: the resident ring takes its
  cold device reads per transaction from 1,133 B to 49 B, level with disk2.
- Offered 50k tx/s on TXGEN_CPUS=8-15, as every earlier row; the
  high-offered row (d4582a2e's TXGEN_PIPES) starts at the next milestone.

### m4-metal-large at a8c3e36b, disk3 M2a (2026-11-27)

Milestone M2a: disk3 roots through r3 by default (5b9b57cf), bundle
0.1.0-tempolang+a8c3e36ba802, against Rust 1.19.0 (no disk2 arm). Box
bench box 13, EPYC 9254, direct NVMe. **Governor `performance`**
on all 48 CPUs (the first row with it; earlier rows ran `schedutil`).
Clock gate before the run: one busy core 4,149 MHz, cores 0-7 all busy
4,057 MHz median; over the run cores 0-7 averaged 3,915 MHz, above 4.0 GHz
in 84% of 10 s samples. 1 s sha3-256 micro on cpu 0: openssl 182 MB/s at
64 B, Python 1.760M hashes/s (M1b's box: 182 MB/s, 1.749M).

At 50k offered (TXGEN_CPUS=8-15, one pipeline, as every earlier row), N=3:

| Metric | Rust tempo | **disk3 a8c3e36b** | disk3 M1b a2a67cf6 |
|---|---|---|---|
| Load, cold: tx/s | 24,030 [23,871-24,096] | **19,597 [18,898-19,674]** (0.82x Rust) | 9,342 |
| Load, warm: tx/s | 23,618 [23,463-23,650] | **20,132 [19,862-20,652]** (0.85x Rust) | 9,030 |
| Offered (RPC answered) cold / warm | 24,508 / 24,010 | 20,159 / 20,582 | |
| Block p50 / p99, cold | 289 / 409 ms | 298 / 491 ms | 365 / 495 ms |
| Block p50 / p99, warm | 291 / 419 ms | 298 / 530 ms | 353 / 487 ms |
| Device read per tx, cold / warm | 422 / 124 B | 23 / 21 B | 49 / 52 B |
| Node CPU, both phases | 1,397 s | 572 s | 780 s |
| Load memory peak (cgroup, incl. page cache) | 19.4 GB | 24.6 GB [24.5-25.5] | 14.7 GB |
| Import / startup | 675 s / 0.30 s | 83 s / 2.43 s | 82 s / 2.58 s |
| Datadir | 27.7 GB | 6.91 GB | 6.91 GB |

- **disk3 cold is 2.1x M1b's** (9,342 to 19,597 tx/s) and 18% behind Rust,
  using 41% of Rust's node CPU. M1b ran `schedutil`, so part of the step
  may be the governor; Rust moved +0.6% between the two rows.
- Blocks come at ~298 ms against Rust's ~290 ms, and every send was
  accepted (send_failed 0): at 50k offered both nodes include about what
  they accept.
- Memory: the load cgroup's peak (anonymous plus page cache) rose 9.9 GB
  over M1b, to 24.6 GB of MEM_CAP 24 GiB (25.8 GB); no run was OOM-killed
  (oom 0, ok 1). Startup RSS is 3.6 GB.

High-offered row at 10 GiB (d4582a2e): TPS=150000 TXGEN_PIPES=4
TXGEN_CPUS=8-23 LOAD_ACCOUNTS=1250 TXGEN_SEND_ARGS='--max-pending 0', node
on CPUS=0-7, N=2 alternating:

| Metric | Rust tempo | **disk3 a8c3e36b** |
|---|---|---|
| Included cold / warm: tx/s | 18,681 / 18,833 | **17,253 / 17,375** (0.92x Rust) |
| Sent, cold (calls in 90 s) | 2,266,192 / 2,109,226 warm (round 1) | 1,619,615 / 1,625,189 warm (round 1) |
| Send failed, cold / warm (round 1) | 461,712 / 311,097 (20% / 15%) | 0 / 0 |
| Offered (RPC answered) cold / warm | 25,028 / 23,848 | 18,000 / 18,126 |
| Block p50 / p99, cold | 292 / 1,150 ms | 306 / 551 ms |
| Device read per tx, cold / warm | 834 / 325 B | 120 / 106 B |
| Node CPU, both phases | 1,530 s | 626 s |
| Load memory peak (cgroup) | 21.7 GB | 25.8 GB (at MEM_CAP) |

- Neither node takes 150k: the RPC answers ~25k calls/s on Rust and ~18k on
  disk3, so the offered rate is the node's, not txgen's (W4's finding).
  Rust refuses 15-20% of calls ("txpool is full") and includes 22% less
  than at 50k; disk3 refuses none, includes 12% less than at 50k, and its
  p99 holds (551 ms against Rust's 1,150 ms).
- No pipeline died: all four bench pipelines ran to the end in every run.

- Rust at 75 GiB on a separate box of this model (performance governor,
  N=3): 23,566 cold / 23,517 warm tx/s, so disk3 M2a is 0.78x Rust there
  (75 GiB section below).

### m4-metal-large at 147db04c, disk3 M2b (2026-11-27)

Milestone M2b on main's head 147db04c (perf 3cad3488): since M2a, the
recovery workers' classification, the nonce feeder, the populated record
table, the admission stager, pipelined finalize without re-execution and
r3 warm-up at open. Bundle 0.1.0-tempolang+147db04ce561 against Rust 1.19.0.
10 GiB on bench box 14; 75 GiB on bench box 15 (the
first box's 2 h ran out before its 75 GiB loads, so the whole 75 GiB stage
ran again, N=3, on a second box). Both EPYC 9254, direct NVMe, governor
`performance` on all 48 CPUs. Clock gate: one busy core 4,150 / 4,149 MHz,
cores 0-7 all busy 4,070 / 4,049 MHz. 1 s sha3-256 micro on cpu 0: openssl
182 MB/s at 64 B on both, Python 1.753M / 1.757M hashes/s.

At 50k offered (TXGEN_CPUS=8-15, one pipeline), N=3:

| Metric | Rust tempo | **disk3 147db04c** | disk3 M2a a8c3e36b |
|---|---|---|---|
| Load, cold: tx/s | 23,988 [23,975-24,001] | **23,600 [23,495-24,255]** (0.98x Rust) | 19,597 |
| Load, warm: tx/s | 23,639 [23,566-23,701] | **24,312 [23,727-24,508]** (1.03x Rust) | 20,132 |
| Offered (RPC answered) cold / warm | 24,463 / 24,080 | 24,255 / 24,859 | 20,159 / 20,582 |
| Block p50 / p99, cold | 290 / 419 ms | 312 / 436 ms | 298 / 491 ms |
| Block p50 / p99, warm | 292 / 452 ms | 315 / 428 ms | 298 / 530 ms |
| Device read per tx, cold / warm | 423 / 124 B | 12 / 109 B | 23 / 21 B |
| Node CPU, both phases | 1,401 s | 615 s | 572 s |
| Load memory peak (cgroup, incl. page cache) | 19.3 GB | 25.8 GB (at MEM_CAP) | 24.6 GB |
| Import / startup to ready | 678 s / 0.27 s | 78 s / 5.45 s | 83 s / 2.43 s |
| Startup RSS (cgroup peak) | 0.36 GB | 8.0 GB | 3.6 GB |
| Datadir | 27.7 GB | 6.91 GB | 6.91 GB |

- **disk3 cold is +20% over M2a and 2% behind Rust; warm is 3% ahead.** One
  of three cold runs (24,255) beat Rust's best (24,001); the median does
  not, so the networked AWS step (disk3 cold >= Rust cold) stays parked.
- disk3 now offers what it includes: the RPC answers ~24.3k calls/s, as
  Rust's does, and blocks come at ~312 ms against ~290 ms. Its p99 is
  below Rust's warm (428 against 452 ms).
- Startup to ready doubles (2.43 to 5.45 s) and its RSS reaches 8.0 GB: the
  r3 warm-up at open. The load cgroup sits at MEM_CAP (25.8 GB, page cache
  included) in every disk3 run, without an OOM kill (oom 0, ok 1).

High-offered row at 10 GiB: TPS=150000 TXGEN_PIPES=4 TXGEN_CPUS=8-23
LOAD_ACCOUNTS=1250 TXGEN_SEND_ARGS='--max-pending 0', node on CPUS=0-7,
N=2 alternating:

| Metric | Rust tempo | **disk3 147db04c** | disk3 M2a |
|---|---|---|---|
| Included cold / warm: tx/s | 18,583 / 18,934 | **23,795 / 23,932** (1.28x Rust) | 17,253 / 17,375 |
| Sent cold / warm (90 s, median of 2) | 2,268,797 / 2,143,565 | 2,226,363 / 2,240,143 | 1,619,615 / 1,625,189 |
| Send failed cold / warm (both runs) | 474,516 + 474,300 / 367,276 + 328,717 (21% / 16%) | 0 / 0 | 0 / 0 |
| Offered (RPC answered) cold / warm | 25,209 / 23,817 | 24,737 / 24,890 | 18,000 / 18,126 |
| Block p50 / p99, cold | 290 / 720 ms | 297 / 428 ms | 306 / 551 ms |
| Node CPU, both phases | 1,530 s | 726 s | 626 s |
| Load memory peak (cgroup) | 21.7 GB | 25.8 GB (at MEM_CAP) | 25.8 GB |

- **Under a 150k flood disk3 includes 28% more than Rust** and loses
  nothing against its own 50k rate, where Rust drops 23% and refuses 16-21%
  of calls ("txpool is full"). Both RPCs answer ~25k calls/s, so the
  offered rate is still the node's, not txgen's. No pipeline died.

### m4-metal-large at 5a44c733, disk3 M2c (2026-11-27)

Milestone M2c on main's head 5a44c733 (since M2b: the admission prefetch off
by default in bundles, W4's RPC hold fix, W3's harness fixes 17a764c7 and
355917f8). Bundle 0.1.0-tempolang+5a44c733b01b against Rust 1.19.0. 10 GiB
on bench box 16, 75 GiB on bench box 17, both EPYC 9254,
direct NVMe, governor `performance` on all 48 CPUs; clock gate on both: one
busy core 4,150 MHz, cores 0-7 all busy 4,050 MHz; 1 s sha3-256 micro on
cpu 0 182-184 MB/s (openssl, 64 B), 1.73-1.76M Python hashes/s.

How it ran: load.sh at 5a44c733 needs nu >= 0.117.0 (the bench's nu was
0.116.1, so the first pass of loads failed at once; nu 0.117.0 now ships
with the bench binaries). That pass's startup step then advanced disk3's
imported datadir (its later copies exit 64, "disk state ahead of the block
store"), so disk3 was imported again and **its three 50k loads ran back to
back after Rust's three**, not interleaved, on the same box and clock. Only
runs with load.ok = 1 are counted.

At 50k offered (TXGEN_CPUS=8-15, one pipeline), N=3:

| Metric | Rust tempo | **disk3 5a44c733** | disk3 M2b 147db04c |
|---|---|---|---|
| Load, cold: tx/s | 24,028 [23,781-24,142] | **30,575 [30,373-30,664]** (1.27x Rust) | 23,600 |
| Load, warm: tx/s | 23,606 [23,581-23,929] | **30,092 [29,760-30,472]** (1.27x Rust) | 24,312 |
| Offered (RPC answered) cold / warm | 24,465 / 24,033 | 31,258 / 30,915 | 24,255 / 24,859 |
| Block p50 / p99, cold | 292 / 441 ms | 294 / 428 ms | 312 / 436 ms |
| Block p50 / p99, warm | 291 / 409 ms | 292 / 429 ms | 315 / 428 ms |
| Device read per tx, cold / warm | 439 / 124 B | 22 / 170 B | 12 / 109 B |
| Node CPU, both phases / per tx (budget.py) | 1,397 s / 326 us | 740 s / **135 us** (1.69x over 80) | 615 s / 142 us |
| Load memory peak (cgroup, incl. page cache) | 19.2 GB | 25.8 GB (at MEM_CAP) | 25.8 GB |
| Import / startup to ready | 680 s / 0.28 s | 77 s / 5.43 s | 78 s / 5.45 s |
| Datadir | 27.7 GB | 6.91 GB | 6.91 GB |

- **disk3 passes Rust at 10 GiB: +27% cold and warm**, every disk3 run
  above Rust's best (24,142). It is +30% cold over M2b, and its RPC now
  answers ~31k calls/s at 50k offered, where both nodes sat at ~24.5k
  before. CPU per transaction falls to 135 us, 2.4x less than Rust.

High-offered row at 10 GiB (TPS=150000 TXGEN_PIPES=4 TXGEN_CPUS=8-23
LOAD_ACCOUNTS=1250 TXGEN_SEND_ARGS='--max-pending 0', node on CPUS=0-7,
N=2 alternating):

| Metric | Rust tempo | **disk3 5a44c733** |
|---|---|---|
| Included cold / warm: tx/s | 18,516 / 18,841 | **29,519 / 24,245** (1.59x / 1.29x Rust) |
| Sent cold / warm (90 s, median of 2) | 2,260,435 / 2,193,355 | 5,837,659 / 3,303,330 |
| Send failed cold / warm (median) | 485,938 / 374,871 (21% / 17%) | 3,073,848 / 1,036,175 (53% / 31%) |
| Offered (RPC answered) cold / warm | 25,116 / 24,371 | 64,863 / 36,704 |
| Block p50 / p99, cold | 292 / 938 ms | 328 / 508 ms |
| Device read per tx, cold / warm | 865 / 323 B | 60 / 3,085 B |
| Node CPU per tx (budget.py) | 455 us | 177 us |

- Under the flood disk3's RPC answers ~65k calls/s cold but refuses half
  of them, and its warm phase includes 18% less than its cold one, reading
  3.1 KB per transaction: the admission path, not the store, sets the
  ceiling here. No pipeline died.

### m4-metal-large at 6a77e583, disk3 M2d (2026-11-28)

Milestone M2d on main 6a77e583. Since M2c:
- disk3's misses are served from a lagging view by default (d8465133);
- checked record-table probes (ca8aa220) and seen-once (7c88bbb1);
- the nonce-feeder and table-fill cuts (327b8b0, 67f8ba3);
- the lone-node gossip fix (0cca20d0), which undoes a lone-node regression
  from e28baa34, so main between e28baa34 and 0cca20d0 has no scoreboard.

Bundle 0.1.0-tempolang+6a77e583a124 against Rust 1.19.0. 10 GiB ran on bench
box 26 and 75 GiB on bench box 27, both EPYC 9254 with direct NVMe and the
`performance` governor on all 48 CPUs. Clock gate: one busy core 4,150 /
4,149 MHz, cores 0-7 all busy 4,050 / 4,055 MHz. 1 s sha3-256 micro on cpu 0:
openssl 181-184 MB/s at 64 B, Python 1.76M hashes/s. A first box, held at
2,499 MHz under the performance governor, failed the gate and was not used.
**Rust and disk3 alternate in every round** (reth then disk3, disk3 then
reth, reth then disk3); startup ran after every load.

At 50k offered (TXGEN_CPUS=8-15, one pipeline), N=3:

| Metric | Rust tempo | **disk3 6a77e583** | disk3 M2c 5a44c733 |
|---|---|---|---|
| Load, cold: tx/s | 23,913 [23,851-23,941] | **32,802 [32,702-32,950]** (1.37x Rust) | 30,575 |
| Load, warm: tx/s | 23,754 [23,610-23,773] | **33,831 [33,828-33,966]** (1.42x Rust) | 30,092 |
| Offered (RPC answered) cold / warm | 24,418 / 24,230 | 35,694 / 35,692 | 31,258 / 30,915 |
| Send failed per phase, cold / warm | 0 / 0 | 9,667 / 9,413 (0.3%) | 0 / 0 |
| Block p50 / p99, cold | 290 / 457 ms | 286 / 428 ms | 294 / 428 ms |
| Block p50 / p99, warm | 291 / 474 ms | 278 / 430 ms | 292 / 429 ms |
| Device read per tx, cold / warm | 424 / 123 B | 8 / 118 B | 22 / 170 B |
| Node CPU, both phases / per tx (budget.py) | 1,399 s / 327 us | 846 s / **141 us** (1.76x over 80) | 740 s / 135 us |
| Load memory peak (cgroup, incl. page cache) | 19.3 GB | 25.8 GB (at MEM_CAP) | 25.8 GB |
| Import / startup to ready | 778 s / 0.28 s | 80 s / 5.61 s | 77 s / 5.43 s |
| Datadir | 27.7 GB | 6.91 GB | 6.91 GB |

- **disk3 is 1.37x Rust cold and 1.42x warm**, with every disk3 run above
  Rust's best (23,941). It is +7% cold and +12% warm over M2c, and its
  block p99 sits below Rust's in both phases.
- CPU per transaction rises 4% (135 to 141 us): disk3 includes 7-12% more
  transactions for 14% more node CPU.

High-offered row at 10 GiB (TPS=150000 TXGEN_PIPES=4 TXGEN_CPUS=8-23
LOAD_ACCOUNTS=1250 TXGEN_SEND_ARGS='--max-pending 0', node on CPUS=0-7,
N=2 alternating):

| Metric | Rust tempo | **disk3 6a77e583** | disk3 M2c |
|---|---|---|---|
| Included cold / warm: tx/s | 18,666 / 18,922 | **30,076 / 32,264** (1.61x / 1.71x Rust) | 29,519 / 24,245 |
| Offered (RPC answered) cold / warm | 25,244 / 24,248 | 110,480 / 106,495 | 64,863 / 36,704 |
| Send failed cold / warm (median) | 470,394 / 374,917 (21% / 17%) | 7,126,707 / 6,578,093 (72% / 69%) | 53% / 31% |
| Block p50 / p99, cold | 291 / 1,195 ms | 342 / 557 ms | 328 / 508 ms |
| Device read per tx, cold / warm | 836 / 325 B | 48 / 317 B | 60 / 3,085 B |
| Node CPU per tx (budget.py) | 452 us | 218 us | 177 us |

- disk3's RPC now answers ~110k calls/s under the flood, about 4.4x Rust's.
  Its warm phase holds its cold rate (32,264 against 24,245 at M2c). No
  pipeline died.

### Cold-heavy load (WORKLOAD=cold) at ac94599e (2026-11-28)

`scripts/storage/load.sh WORKLOAD=cold`: the tip20 preset with its
recipients drawn uniformly from the dump's unsignable holders, so almost
every recipient is a cold key (docs/ENGINE.md section 2). Main ac94599e,
bloat10gf, CPUS=0-7, TXGEN_CPUS=8-15, MEM_CAP=24G, COLD=1, 50k offered, N=3
alternating. Bench box 32: EPYC 9254, performance governor, clock gate one
core 4,150 / cores 0-7 4,064 MHz, loopback conntrack off.

| Metric | Rust tempo | disk3 ac94599e |
|---|---|---|
| Load, cold: tx/s | 5,281 [4,809-5,702] | **killed in all 3 runs** |
| Load, warm: tx/s | 9,356 [8,795-9,539] | not reached |
| Block p50 / p99, cold | 270 / 19,692 ms | 292-297 blocks committed, then killed |
| Block p99, warm | 8,741 ms | |
| Device read per tx, cold / warm | 19.8 / 5.1 KB | |
| Load memory peak (cgroup) | 25.8 GB (at MEM_CAP) | 25.8 GB (at MEM_CAP), then killed |

- **disk3 is killed by the memory cgroup in the cold phase of every run**,
  after 292-297 committed blocks. Each kill is one sx_validator_full
  process: anon RSS 1.2 GB with 4.5 GB of shared memory, or 4.5 GB of anon
  RSS in a forked child. The rest of the cgroup's 25.8 GB is page cache.
  Under the hot load (M2d) the same cgroup also sits at MEM_CAP without a
  kill. So the cold recipients' new records grow disk3's shared tables and
  dirty pages past what reclaim can free in time.
- Rust survives the same load, at about a fifth of its hot-load rate, with
  20-23 s block stalls and ~20 KB read from the device per cold transaction.

### Cold-heavy load at 32bd412c, r3 bounded (2026-11-29)

The same setup at main 32bd412c, which adds r3's restart under the stager
past a memory budget (TL_D3_R3_MIB, default 1,536 MiB per worker). Bench box
35: EPYC 9254, performance governor, clock gate one core 4,150 / cores 0-7
4,064 MHz, loopback conntrack off. N=3 alternating.

| Metric | Rust tempo | **disk3 32bd412c** |
|---|---|---|
| Load, cold: tx/s | 5,417 [5,019-5,812] | **4,530 [4,370-4,535]** (0.84x Rust) |
| Load, warm: tx/s | 8,904 [8,249-9,015] | **5,701 [5,490-5,748]** (0.64x Rust) |
| Block p50 / p99, cold | 272 / 19,688 ms | 350 / 6,083 ms [670-9,077] |
| Block p50 / p99, warm | 286 / 9,977 ms | 335 / 13,882 ms |
| Device read per tx, cold / warm | 18.5 / 5.1 KB | 6.1 / 1.9 KB |
| Node CPU per tx, both phases | ~530 us | ~530 us |
| Load memory peak (cgroup) / OOM kills | 25.8 GB / 0 | 25.8 GB / **0** (3 of 3 OOM at ac94599e) |

- **disk3 now survives the cold-heavy load**, with no OOM kill in 3 runs,
  where every run at ac94599e was killed after ~295 blocks. It stays below
  Rust on this load: 0.84x cold and 0.64x warm.
- **Restart stall (the baseline for an asynchronous restart):** each run
  has 6-7 blocks whose root takes 5.8-20.8 s, against a median of 73-85 ms.
  These are r3's restarts. They total 92-95 s of root time over a ~300 s
  node run (load phases plus setup and drain), 31% of it, in all three runs.
  The warm phase's 13.9 s block p99 is those blocks.
- CPU per transaction is the two nodes' node CPU over both phases divided
  by the transactions included (budget.py has no cold-load axis yet).

### public-mix on the bench box, Rust vs disk3 (2026-11-28)

*Rust cross-check (VERIFICATION.md): 1.13x is at a 6k offer both nodes keep up with, not capacity. At one pipeline's ceiling (TPS=40000, e0265fd8, N=3) Rust leads: bloat1gf 11,723 vs 10,686 (24G), bloat10gf 10,980 vs 5,354.*

**Matched offer, the scoreboard's public-mix row from 2026-11-28.** The
offer is about 1.1x what each node includes under a flood, so both pools take
the mix as offered rather than choosing it. Here that is TPS=6000 with
`--max-pending 0` on both arms (checked in each run's txgen arguments), at
main 1152d182. Bench box 30: EPYC 9254, performance governor, clock gate one
core 4,150 / cores 0-7 4,068 MHz, loopback conntrack off. A first box held
at 2,499 MHz was rejected. Two runs per arm, alternating. A row counts as
matched only if every template's share of included transactions is within
2 points of the offered mix.

| Metric | Rust tempo | **disk3 1152d182** |
|---|---|---|
| Included tx/s | 4,211 / 4,405 | **4,862 / 4,908** (1.13x Rust, median) |
| Mgas/s | 324 / 341 | **369 / 373** (1.12x Rust) |
| Gas per included tx | 72.9k / 73.5k | 72.2k / 72.2k |
| Sent / refused per phase | 539k / 39-57k (7-11%) | 537k / 0-1 |
| Block p50 / p99 | 275-287 ms / 8,823-10,062 ms | 333-338 / 430-443 ms |
| Blocks in the window | 165 / 150 | 284 / 283 |
| Node CPU over the phase | 359 / 350 s | 283 / 283 s |
| Reverts | 0 | 0 |

Share of included transactions by template (%), offered mix (from
mixw.py) beside each arm's two runs:

| Template | Offered | Rust | disk3 |
|---|---|---|---|
| transfer | 35.51 | 35.47 / 35.41 | 35.60 / 35.60 |
| transfer_memo | 55.54 | 55.31 / 55.11 | 55.47 / 55.47 |
| mint | 1.24 | 1.24 / 1.24 | 1.25 / 1.25 |
| mpp_open_only | 3.73 | 3.68 / 3.68 | 3.71 / 3.71 |
| zone_deposit | 2.32 | 2.51 / 2.66 | 2.32 / 2.32 |
| zone_withdraw | 0.43 | 0.47 / 0.50 | 0.44 / 0.44 |
| vault_deposit | 0.74 | 0.80 / 0.84 | 0.74 / 0.74 |
| vault_withdraw | 0.49 | 0.53 / 0.56 | 0.49 / 0.49 |

- **Both rows are matched**: the largest gap is 0.43 points (Rust's
  transfer_memo), and disk3 is within 0.09 points everywhere. With the same
  mix in the blocks, **disk3 includes 1.13x Rust's transactions and 1.12x
  its gas**, and takes every send, where Rust refuses 7-11%. Rust's block
  p99 stays at 8.8-10 s at this rate too.
- The flood rows below (TPS=50000) are now a secondary diagnostic: they
  measure each pool's admission policy and the stalls, not throughput on
  the offered mix.

txgen's default preset public-mix through scripts/storage/load.sh (mixed
presets since 117e4f8: fixed count weights from scripts/storage/mixw.py,
since tempolang's RPC has no eth_simulateV1; the reference node's faucet on
its own RPC port since a3b1e341). Main a3b1e341, bundle
0.1.0-tempolang+a3b1e341421e, bloat10gf, `PRESET=public-mix PHASES=cold`
(the preset's fixture setup runs once per node), CPUS=0-7, MEM_CAP=24G,
COLD=1, 50k offered, txgen's default `--max-pending`. Bench box 28: EPYC
9254, performance governor, clock gate one core 4,150 / cores 0-7 4,050 MHz,
**loopback conntrack off** (raw-table NOTRACK on lo, the bench policy from
this row on). Two runs per arm, alternating (Rust, disk3, disk3, Rust).

| Metric | Rust tempo | **disk3 a3b1e341** |
|---|---|---|
| Included tx/s | 4,875 / 4,600 | **5,218 / 5,209** (1.10x Rust, median) |
| Mgas/s | 445 / 423 | 469 / 468 |
| Sent in the phase | 544,427 / 519,297 | 622,621 / 624,406 |
| RPC answered (offered) | 6,049 / 5,770 tx/s | 6,918 / 6,938 tx/s |
| Block p50 / p99 | 274 / 14,867 ms; 271 / 17,340 ms | 368 / 462 ms; 369 / 451 ms |
| Blocks in the window | 139 / 134 | 269 / 267 |
| Device read per tx | 16.1 / 16.5 KB | 9.3 / 8.9 KB |
| Node CPU over the phase | 336 / 339 s | 295 / 290 s |

- Block composition (txgen's report, both arms alike): transfer 35.5% of
  transactions / 26% of gas, transfer_memo 55.5% / 43%, mint 1.3% / 1.0%,
  mpp_open_only 3.7% / 14.3%, zone_deposit 2.3% / 7%, zone_withdraw 0.4% /
  1.9%, vault_deposit 0.7% / 4.5%, vault_withdraw 0.5% / 2.6%; 82.3-82.8k gas
  per transaction. Against the preset's gas shares (25 / 40 / 1 / 15 / 5 /
  4 / 6 / 4) the zone and vault entries land within 2 points.
- About 2.3% of transfers revert in both arms (5,000-9,000 per run), and
  0.04% of mints; none of the fixture calls revert.
- Neither node takes 50k: both include 5-6k tx/s with about 20% of sends
  not yet included at the window's end, and Rust stalls up to 15-17 s at
  p99. txgen keeps its default `--max-pending` here, which caps tx/s at
  max-pending / inclusion latency, so these rows measure the pair under that
  harness cap. A `TXGEN_SEND_ARGS="--max-pending 0"` run is the next
  public-mix row before it is read as node capacity.

Uncapped, at main 1152d182 (txgen's recipient pool sized from the dump's
holders, which ends the transfer reverts above): the same pair with
`TXGEN_SEND_ARGS="--max-pending 0"` on both arms (checked in each run's
txgen arguments), bench box 29 (EPYC 9254, performance governor, clock gate
one core 4,150 / cores 0-7 4,054 MHz, loopback conntrack off; a first box
held at 2,500 MHz was rejected), two runs per arm alternating:

| Metric | Rust tempo | **disk3 1152d182** |
|---|---|---|
| Included tx/s | 3,787 / 4,138 | **4,833 / 4,817** (1.22x Rust, median) |
| Mgas/s | 522 / 544 | 399 / 399 (0.75x Rust) |
| Gas per included tx | 136k / 129k | 74.9k / 75.1k |
| Sent / refused per phase | 3.22M / 2.61M (81%) | 3.86M / 3.26M (85%) |
| RPC answered (offered) | 35,796 tx/s | 42,848 tx/s |
| Block p50 / p99 | 276 / 7,598-8,827 ms | 368-370 / 521-535 ms |
| Blocks in the window | 163 / 174 | 243 / 243 |
| Node CPU over the phase | 602 / 611 s | 484 / 489 s |

- **Reverts are gone** in both arms (0 of every kind), and disk3's gas per
  transaction falls from 82.3k to 75k.
- **The two nodes include different mixes under the flood.** disk3's blocks
  keep the preset's shape (transfers 91% of transactions, zone and vault
  calls 3.9%). Rust's tilt toward the heavy calls: zone_deposit 18-20% and
  vault calls 10-11% of transactions, 62-64% of gas. So Rust includes 25%
  fewer transactions but 33% more gas, and neither tx/s nor Mgas/s alone
  compares them. Both refuse 81-85% of sends; which sends each pool keeps
  decides the mix.
- Rust still stalls (block p99 7.6-8.8 s); disk3's p99 stays near 530 ms.

### Node-level layout spread: xe over disk3 at 150k, K=4 pads (2026-11-30)

How much code placement alone moves included tx/s at the node level. One m4-metal-large in AMS (EPYC 9254, server
sv_mgWeN6wZO5Yd7, performance governor, loopback NOTRACK, clock gate before every run: cores 0-7 4,050-4,075 MHz). Main
6abe7071, the xe-over-disk3 bundle (`STATE_FILES=xe XE_COLD=disk3`, its defaults) packed four times at TL_TEXT_PAD 0, 928,
1824 and 2784 bytes (the whole program moved; the syms show every function shifted by the pad). scripts/engine/xe_box.sh
d3run: bloat10gf, txgen tip20 at 150k offered (4 pipelines on TXGEN_CPUS=8-23), cold phase 60 s, node CPUS=0-7, MEM_CAP=24G.
Two runs per pad, eight in a shuffled order. The first run's chain was replayed by Rust 1.19.0 (scripts/verify/rust_replay.sh:
302 blocks, every header, root, receipt and bloom matched); the other seven ran without a replay (~20 min each), so this is
a method measurement, not a scoreboard row.

| Pad (bytes) | Included tx/s (2 runs) | Mean | Offered (RPC answered) | Block p50 / p99 | Node CPU / tx |
|---|---|---|---|---|---|
| 0 | 64,502 / 61,631 | 63,066 | 66.3-66.9k | 238-244 / 447-449 ms | 76-79 us |
| 928 | 60,581 / 61,708 | 61,144 | 65.5-66.4k | 236-240 / 448 ms | 79 us |
| 1824 | 62,126 / 61,166 | 61,646 | 65.5-67.1k | 236-242 / 448-454 ms | 79 us |
| 2784 | 60,940 / 62,032 | 61,486 | 65.6-66.5k | 236 / 447-448 ms | 79 us |

- Across pads: mean 61,836, sd_pads 847 (1.4%), range 3.1% (61,144-63,066). Within a pad the two runs differ by up to
  2,870 (pooled noise_sd 1,206, 2.0%), larger than sd_pads: at N=2 per pad the layout effect is not separated from
  run-to-run noise, and no pad stands out beyond it (pad 0's mean rests on one high run).
- These runs are bound by the offer: txgen's four pipelines on 16 cores of the node's box deliver ~66k tx/s, of which the
  node includes ~93%.
- For node-level A/Bs on this method: run-to-run noise (~2%) is the larger term, so an A/B claiming under ~3-4% needs more
  runs per arm (N >= 6, interleaved) whatever the layout; adding K=4 pads costs nothing extra at that N and covers the
  ~1.4% placement term.

### X2 at 386fc444: xe over disk3 (TL_XE_SRC=0 TL_V3_PF=4) vs disk3, UNVERIFIED (2026-11-29)

*Scope: lone validator, tip20 hot shape, two tokens, pathUSD fees; xe over disk3 on the dataset and phases given below. Not a node-vs-node comparison: xe has not run with peers.*

**Unverified and partial.** No chain check ran: the disk3 replayer (scripts/engine/xe_box.sh d3run, verify with VERIFY_STATE=disk3) landed after these runs, and the verified rerun (X2b) will use it. Bundles at main 386fc444 (past the r3 fix 1812e072): `STATE_FILES=xe XE_COLD=disk3` (its defaults TL_XE_SRC=0 TL_V3_PF=4 TL_PAR=0 TL_WARM_BUILD=0, no TL_* set) and `STATE_FILES=disk3`, alternating on the same box. Two m4-metal-large boxes in AMS (EPYC 9254, performance governor, loopback NOTRACK, clock gate before every 150k run: cores 0-7 4,050-4,071 MHz). Both phases, DURATION=90, MEM_CAP=24G, COLD=1. 50k: CPUS=0-7, one txgen pipeline, LOAD_ACCOUNTS=2000, N=3. 150k: W4's txgen (TXGEN_PIPES=8, LOAD_ACCOUNTS=625 each, `--max-pending 0`), node CPUS=0-7 (TXGEN_CPUS=8-23,32-47) or 0-15 (TXGEN_CPUS=16-23,32-47). The 150k cells are cut short: a harness bug repeated each 150k load three times back to back, and the boxes' 2 h ran out; the 16-core row has one 75 GiB run and none at 10 GiB. Rust's rows are M2f's (Rust does not use r3; 8 cores only).

| Cell (cold / warm tx/s) | xe over disk3 | disk3 | Rust (M2f) |
|---|---|---|---|
| 10 GiB, 50k (N=3) | **40,596 / 40,964** [40,229-40,735] | 40,417 / 40,787 [40,082-40,421] | 22,054 / 22,469 |
| 75 GiB, 50k (N=3) | **39,211 / 39,949** [39,032-39,251] | 38,516 / 39,050 [38,259-38,745] | 21,276 / 21,692 |
| 10 GiB, 150k, 8 cores | **59,591 / 44,840 and 59,914 / 47,690** (N=2) | cut off | 18,247 / 18,923 |
| 75 GiB, 150k, 8 cores | 55,208 / OOM-killed (N=1) | 46,059 / OOM-killed (N=1) | 15,864 / 15,848 |
| 75 GiB, 150k, 16 cores | 55,037 / OOM-killed (N=1) | | |

| Median | xe over disk3 10 GiB 50k | disk3 10 GiB 50k | xe over disk3 75 GiB 50k | disk3 75 GiB 50k |
|---|---|---|---|---|
| Block p50 / p99, cold | 337 / 428 ms | 287 / 428 ms | 341 / 428 ms | 289 / 429 ms |
| Node CPU per tx | 96 us | 103 us | 101 us | 109 us |

- At 50k both arms take what one pipeline offers (~42k); xe over disk3 leads by 0.4-1.8% at 7-8% less CPU per transaction.
- At 150k with W4's txgen, xe over disk3 includes 59.6-59.9k cold at 10 GiB (W4 measured 59,023, also unverified), 305 ms block p50; its warm phase falls to 44.8-47.7k, with 43k sends a phase failing in receipt collection after the send.
- At 75 GiB and 150k every warm phase was OOM-killed at MEM_CAP=24G (xe over disk3 at 8 and 16 cores, disk3 at 8): that cell does not fit 24G at this offered rate.

### m4-metal-large at 630a535a, disk3 M2f (2026-11-29)

Milestone M2f on main 630a535a. Since M2e:
- CPU cuts in the front workers, the recovery workers and the mempool process;
- the settle cut;
- pool compaction;
- the RPC receipt fix for big blocks (1aff915a);
- the r3 memory bound (32bd412c).

Bundle 0.1.0-tempolang+630a535aa04d against Rust 1.19.0. Every box is an EPYC 9254 with direct NVMe, the
`performance` governor and loopback conntrack off, and passed the clock gate (one busy core 4,149-4,150 MHz,
cores 0-7 4,049-4,064 MHz). 10 GiB ran Rust and disk3 alternating on bench box 37 (50k N=3, then 150k N=3, startup
last). At 75 GiB one 2 h box does not fit both arms (Rust's import alone took 86 min), so disk3 ran on bench box 42
and Rust on bench box 38, each N=3: the 75 GiB ratio is across two boxes of the same plan. The 50k rows use
LOAD_ACCOUNTS=2000 for both arms (no send failures, no funding failures). Medians of N=3, [min-max]:

| Row | Rust tempo cold / warm | **disk3 630a535a cold / warm** | disk3 M2e 1de3d997 cold / warm |
|---|---|---|---|
| 10 GiB, 50k | 22,054 [21,814-22,232] / 22,469 | **39,407 [39,367-39,484] / 39,713** (1.79x / 1.77x Rust) | 34,931 / 35,113 |
| 10 GiB, 150k | 18,247 [18,108-19,074] / 18,923 | **39,774 [38,628-40,315] / 43,402** (2.18x / 2.29x Rust) | 34,588 / 36,296 |
| 75 GiB, 50k | 21,276 [20,987-21,415] / 21,692 | **37,660 [37,494-37,790] / 36,948** (1.77x / 1.70x Rust) | 34,391 / 34,703 |
| 75 GiB, 150k | 15,864 [15,530-16,197] / 15,848 (N=2) | **38,119 [38,117-38,221] / 37,803** (2.40x / 2.39x Rust) | |

| Metric (median) | Rust 10 GiB 50k | disk3 10 GiB 50k | disk3 10 GiB 150k | disk3 75 GiB 50k | disk3 75 GiB 150k |
|---|---|---|---|---|---|
| Block p50 / p99, cold | 291 / 476 ms | 259 / 408 ms | 274 / 408 ms | 258 / 459 ms | 278 / 518 ms |
| Block p50 / p99, warm | 291 / 476 ms | 257 / 408 ms | 271 / 497 ms | 258 / 573 ms | 271 / 1,163 ms |
| Device read per tx, cold / warm | 523 / 182 B | 14 / 46 B | 35 / 807 B | 59 / 243 B | 300 / 1,335 B |
| Node CPU per tx (budget.py) | 344 us | **112 us** | 121 us | 118 us | 131 us |
| Sends refused per phase | 0 | 0 | 0 | 0 | 0 |
| Load memory peak (cgroup, incl. page cache) | 19.9 GB | 25.8 GB (at MEM_CAP) | 25.8 GB | 25.8 GB | 25.8 GB |

- **disk3 is 1.79x Rust cold at 10 GiB 50k** (+12.8% over M2e, which lost 3-4% to fee-token exhaustion at 1,000
  senders) and **2.18x at 150k** (+15.0% over M2e), where Rust refuses 0.42-0.57M sends a phase and disk3 none.
- CPU per transaction falls from 131 to 112 us at 50k (Rust 344 us).
- 75 GiB holds within 5% of 10 GiB for disk3 at 50k (37,660 against 39,407); at 150k its warm block p99 rises to
  1.16 s and warm reads to 1.3 KB per transaction.
- No OOM and no node exit in any of the 21 loads. Import at 10 GiB: Rust 783 s, disk3 77 s; startup to ready
  0.50 s against 5.18 s (75 GiB disk3: 5.83 s).

**Cold-heavy at 10 GiB (WORKLOAD=cold, 50k offered, N=3 alternating, bench box 43):** disk3 survives every run
(0 OOM, as since 32bd412c) and now leads Rust cold.

| Metric (median) | Rust tempo | **disk3 630a535a** | disk3 32bd412c |
|---|---|---|---|
| Load, cold: tx/s | 5,619 [5,450-5,682] | **6,048 [5,944-7,297]** (1.08x Rust) | 4,530 (0.84x) |
| Load, warm: tx/s | 8,778 [8,230-9,732] | 7,965 [7,260-7,986] (0.91x Rust) | 5,701 |
| Block p50 / p99, cold | 271 / 19,680 ms | 364 / 512 ms | |
| Block p50 / p99, warm | 284 / 9,974 ms | 360 / 12,984 ms | |
| Device read per tx, cold / warm | 19.5 / 5.4 KB | 5.9 / 2.2 KB | |
| Node CPU per tx | 533 us | 419 us | |

- disk3 cold is +33% over 32bd412c and its cold block p99 is 0.5 s against Rust's 19.7 s; its warm phase still
  has multi-second blocks (p99 8-18 s), where the r3 restart stall measured at 32bd412c showed.

### m4-metal-large at 1de3d997, disk3 M2e (2026-11-28)

Milestone M2e on main 1de3d997. Since M2d:
- the single-node RPC hold at 58,000 pending (ef19a84a);
- selection off the serial thread (b5fdf35a);
- seen-once (7c88bbb1);
- pool compaction (6d7f64ea);
- front-worker io_uring (3c781b48);
- two compiler seeds.

Bundle 0.1.0-tempolang+1de3d997a89e against Rust 1.19.0. 10 GiB ran on bench
box 33 and 75 GiB on bench box 34, in parallel. Both are EPYC 9254 with
direct NVMe, the `performance` governor and loopback conntrack off. Clock
gate: one busy core 4,150 / 4,149 MHz, cores 0-7 4,065 / 4,071 MHz. Rust and
disk3 alternate in every round; startup ran after every load.

At 50k offered (TXGEN_CPUS=8-15, one pipeline), N=3:

| Metric | Rust tempo | **disk3 1de3d997** | disk3 M2d 6a77e583 |
|---|---|---|---|
| Load, cold: tx/s | 23,977 [23,867-24,102] | **34,931 [34,775-34,938]** (1.46x Rust) | 32,802 |
| Load, warm: tx/s | 23,628 [23,611-23,790] | **35,113 [35,065-35,170]** (1.49x Rust) | 33,831 |
| Offered (RPC answered) cold / warm | 24,508 / 24,134 | 37,424 / 37,919 | 35,694 / 35,692 |
| Send failed per phase, cold / warm | 0 / 0 | 131,077 / 175,293 (2.9% / 3.8%) | 9,667 / 9,413 |
| Block p50 / p99, cold | 291 / 465 ms | 282 / 430 ms | 286 / 428 ms |
| Block p50 / p99, warm | 292 / 437 ms | 283 / 434 ms | 278 / 430 ms |
| Device read per tx, cold / warm | 423 / 124 B | 8 / 108 B | 8 / 118 B |
| Node CPU per tx (budget.py) | 326 us | **131 us** (1.64x over 80) | 141 us |
| Load memory peak (cgroup, incl. page cache) | 19.5 GB | 25.8 GB (at MEM_CAP) | 25.8 GB |
| Import / startup to ready | 772 s / 0.50 s | 77 s / 5.4 s | 80 s / 5.61 s |

- **disk3 is 1.46x Rust cold and 1.49x warm**, +6.5% cold and +3.8% warm
  over M2d, with every run above Rust's best.
- CPU per transaction falls 7%, from 141 to 131 us.
- **The 3-4% send failures in the 50k rows are the load, not the node:**
  txgen's 1,000 senders on bloat10gf can fund about 3.2M transactions, and
  at ~35k included/s a 90 s phase plus its drain sends 3.35-3.43M. Every
  failure is "insufficient funds for gas * price + value" at the end of a
  phase, so disk3's 50k numbers here are slightly understated. From the
  next scoreboard on, the 50k rows run LOAD_ACCOUNTS=2000 for both arms;
  the 150k row (4 x 1,250 senders) already has 0 failures.

High-offered row at 10 GiB (TPS=150000 TXGEN_PIPES=4 TXGEN_CPUS=8-23
LOAD_ACCOUNTS=1250 TXGEN_SEND_ARGS='--max-pending 0', node on CPUS=0-7,
N=2 alternating):

| Metric | Rust tempo | **disk3 1de3d997** | disk3 M2d |
|---|---|---|---|
| Included cold / warm: tx/s | 18,665 / 18,676 | **34,588 / 36,296** (1.85x / 1.94x Rust) | 30,076 / 32,264 |
| Offered (RPC answered) cold / warm | 25,581 / 23,907 | 36,008 / 37,664 | 110,480 / 106,495 |
| Send failed cold / warm (median) | 509,379 / 366,957 | 0 / 0 | 7.1M / 6.6M |
| Block p50 / p99, cold | 294 / 680 ms | 307 / 430 ms | 342 / 557 ms |
| Node CPU per tx (budget.py) | 455 us | 141 us | 218 us |

- **Under the flood disk3 now includes as much as at 50k** (34.6-36.3k),
  +15% cold over M2d. Its RPC holds sends rather than refusing them, so the
  node answers only what it can include (~36k calls/s, against ~110k at
  M2d), and CPU per transaction drops from 218 to 141 us.

### NVMe 4 KiB random reads on the bench box (2026-11-26)

fio 3.36 on bench box 9's data disk (Samsung PM9A3 MZQL23T8HCLS,
3.84 TB, XFS), a 64 GiB file written first, `--rw=randread --bs=4k
--direct=1 --ioengine=io_uring`, 25 s per point, clat percentiles:

| jobs | QD | IOPS | p50 | p99 | p99.9 |
|---|---|---|---|---|---|
| 1 | 1 | 15,059 | 60 µs | 71 µs | 81 µs |
| 1 | 8 | 114,289 | 64 µs | 102 µs | 122 µs |
| 1 | 32 | 225,796 | 136 µs | 181 µs | 214 µs |
| 1 | 64 | 226,987 | 277 µs | 322 µs | 354 µs |
| 1 | 256 | 225,719 | 1,122 µs | 1,172 µs | 1,221 µs |
| 8 | 1 | 116,945 | 61 µs | 101 µs | 120 µs |
| 8 | 8 | 688,252 | 81 µs | 183 µs | 249 µs |
| 8 | 32 | 1,103,570 | 177 µs | 840 µs | 1,335 µs |
| 8 | 64 | 1,107,595 | 404 µs | 1,172 µs | 1,761 µs |
| 8 | 256 | 1,108,014 | 1,794 µs | 2,572 µs | 3,162 µs |

- One submitting thread saturates at ~226k IOPS from QD 32; eight reach the
  device's ~1.1M at QD 32. Unloaded latency is 60 µs. disk2 at 7,236 cold
  tx/s and 1,318 B per transaction reads ~9.5 MB/s, ~2,300 4 KiB reads/s:
  1% of one thread's ceiling, so the disk is not the cap.
```
fio --name=r --filename=F --size=64G --rw=randread --bs=4k --direct=1 --ioengine=io_uring \
  --iodepth=QD --numjobs=J --group_reporting --time_based --runtime=25
```

### NVMe writes on a second bench box (2026-11-28)

fio 3.36 on bench box 31's data disk (Micron 7450 MTFDKCB3T8TFR, 3.84 TB,
XFS; not the Samsung PM9A3 above), performance governor:

| Test | Result |
|---|---|
| 4 KiB sequential append, fdatasync after every write (`--rw=write --fdatasync=1 --ioengine=sync`, 1 job, 30 s) | 24,303 writes/s; write p50/p99/p99.9 2.7 / 5.0 / 14.1 us; **fdatasync p50/p99/p99.9 46 / 59 / 91 us** |
| 64 KiB sequential append, the same | 28,037 writes/s (1.75 GB/s); write 6.2 / 10.4 / 19.3 us; **fdatasync 26 / 60 / 65 us** |
| 1 MiB sequential write, io_uring QD32, direct, 30 s, N=3 | **5,135 MB/s** median [5,090-5,161] |

- A block's one WAL record plus its fdatasync costs well under 100 us at
  p99.9 on this disk, against a ~300 ms block. Sequential write bandwidth
  is ~5.1 GB/s, against ENGINE.md's estimate of ~24 MB/s of WAL at 100k tx/s.

## Networked: 4 validators, where the time goes (2026-11-30; DEV and TL_ONLY rows, not results)

scripts/netbench/stages.py splits each height's interval into build, propagate, verify and the
vote rounds, and reports each validator's us per transaction by stage and its link use
([engine/netbench_stages.md](engine/netbench_stages.md)). **Not network-bound:** the next
leader's verify is 45-50% of the interval and the leader's build 37-43%, propagate is 6-7%, and the
links carry under 1% of 12.5 Gbit/s.

| run | tx/s | interval = build + propagate + verify + rest (ms) | status |
|---|---|---|---|
| AWS 4 x c6id.8xlarge, xe-d3 e16c2469, 50k offered, run 46511974476 (2 phases) | 29,758 / 30,183 | 441 = 162 + 28 + 219 + 32; 460 = 171 + 30 + 234 + 26 | DEV: N=1, not replayed; mempool process 1.00 cores (33.3 us/tx) |
| same harness, Rust 1.19.0 untuned, run 46515631381 | 13,173 / 12,856 | | reference arm, untuned |
| bench box, 4 xe validators f37d377d, ab.sh landed, N=3 | 32,409 | 704 = 259 + 48 + 357 + 33 | TL_ONLY: four agree on every digest |
| same, TL_XE_VERIFY=1 | 35,980 (+11.0%) | 629 = 268 + 44 + 280 + 36 | TL_ONLY |
| AWS xe-d3, runs 46537266192 (us-east-1) and 46537284054 (us-west-2), 2 phases each | 29,108 / 31,219; 30,746 / 32,362 | 394-492 = 127-184 + 22-32 + 182-246 + 25-61 | DEV: unknown build (a 10-character ref the workflow could not resolve ran the empty-sha bundle) |
| Rust 1.19.0 tuned (verify/aws-tuned: deferred verification, shared execution cache), runs 46533732581, 46533734003, 46533905343, us-east-1 | median 17,121 (run means 17,121, 17,464, 16,918) | | reference arm, N=3 |
| bench box, 4 xe validators aa6f9e12, ab.sh landed, N=3 | **46,891** | 544-561 = 195-204 + 40-42 + 261-270 + 39-44 | Rust 1.19.0 replay all_ok 3 of 3 |
| same, TL_BP_V=2 TL_BP_CH3=0 | **27,888 (-40.1%)** | 1,002-1,037 = 184-194 + 494-524 + 279-293 + 35-55 | Rust 1.19.0 replay all_ok 3 of 3: loss |
| AWS xe-d3 aa6f9e12, A/B in one run each, N=3 (2 us-east-1, 1 us-west-2) | 30,957 vs 20,301 with TL_BP_V=2 TL_BP_CH3=0 (-34%) | 438 = 159 + 28 + 218 + rest; 1,135 = 213 + 482 + 351 + rest | DEV: aws_replay.sh rejects even Rust's own AWS chain at block 1, so no AWS chain is replayed yet; 22.6% of short ids unresolved |

## Networked: AWS 4 validators (2026-11-27)

tempoxyz/tempo-multi-region-benchmark's bench-e2e-multi-region workflow on
its test branch tempolang-bench-test, driven by `scripts/netbench/aws.sh`:
4 validators in us-east-1 (c6id.8xlarge) plus a load generator, bloat 10
GiB restored from a block snapshot and regenesis to the 4-validator set,
txgen `tip20` at 50,000 tx/s offered for 90 s, 1,000 senders,
max-concurrent-requests 2,000 (500 per validator), hardfork T13. Each run
has two phases (baseline-1 and feature-1) of the same build. Throughput is
txgen's successful sends per second (each a transaction the validators
included; `inclusion_failed` counts the ones that did not land).

To run it the test branch gained `tempolang:disk3@REF` (82de964), and its
post-regenesis ValidatorConfigV2 check, which reads raw slots through
`db state --format json`, now skips tempolang bundles, which keep no slot
preimages by default (e4e8311); the first smoke failed there before any
load. aws.sh packs disk3 by default and has SMOKE=1 (0d4c01f2), names its
files per run and polls each run (e433ec7f).

**Smoke, disk3 at 5a44c733 (M2c)**, [run 46106864857](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46106864857):

| Phase | Included tx/s | Sent (90 s) | Send failed | Inclusion failed | RPC latency p50 / p99 | Blocks |
|---|---|---|---|---|---|---|
| baseline-1 | 12,902 | 1,161,193 | 0 | 530 | 1.25 / 170 ms | 301 |
| feature-1 | 12,704 | 1,143,350 | 0 | 2,906 | 1.22 / 169 ms | 315 |

- disk3 runs as a 4-validator network end to end: consensus, 300+ blocks
  in each 90 s phase, every send accepted. 12.7-12.9k tx/s networked
  against 30.6k on one bench-box node. The Rust rows come from the 6-run
  matrix (3 rounds alternating disk3 and Rust, dispatched after this smoke).

**6-run matrix, disk3 at 5a44c733 vs Rust 1.19.0** (2026-11-27, same setup;
three rounds alternating which goes first; two phases per run, so 6 phases
each). Runs: r1-disk3 [46108663798](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46108663798),
r1-rust [46110575078](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46110575078),
r2-rust [46115136508](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46115136508),
r2-disk3 [46116713033](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46116713033),
r3-disk3 [46118255475](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46118255475),
r3-rust [46119761778](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46119761778); all succeeded.

| Metric (median [min-max] over 6 phases) | Rust tempo | **disk3 5a44c733** |
|---|---|---|
| Included tx/s | 14,284 [12,987-14,387] | **12,881 [12,535-12,958]** (0.90x Rust) |
| Sent in 90 s | 1,285,566 | 1,159,316 |
| Send failed | 0 [0-117] | 0 [0-0] |
| Inclusion failed | 0 [0-0] | 0 [0-1,459] |
| RPC latency p50 / p99 | 0.79 / 75 ms | 1.24 / 172 ms |
| Blocks in the phase | 337 [333-346] | 301 [289-320] |

- **Networked, disk3 is 10% behind Rust**, where on one bench-box node it
  is 27% ahead. Neither network takes the 50k offered: both include
  13-14k tx/s with no send failures, so the offered rate is set by the send
  path (2,000 concurrent requests over 4 validators) and the RPC's latency,
  not the node's capacity: disk3's RPC answers in 1.24 ms p50 / 172 ms p99
  against Rust's 0.79 / 75 ms, and makes 11% fewer blocks per phase. W2
  leads the profiling.
- **Correction (W2): the matrix measured the harness, not
  the nodes.** txgen's `bench send` keeps `--max-pending 50000` by default,
  and a slot frees only when its transaction is seen in a block, so tx/s =
  50,000 / inclusion latency on both arms (3.95 s disk3, 3.78 s Rust: 12.7k
  and 13.2k). The 50k offered was never reached. The 0.90x is a ratio of
  inclusion latencies, not of capacity. The next networked matrix runs with
  `SEND_ARGS="--max-pending 0"` on both arms (aws.sh, and the test branch's
  c27e7b5 routes it to `bench send`), as every bench-box row already does,
  after W2's gossip A/B lands.
- **Gossip A/B (W2; docs/engine/netbench_gap.md): every
  transaction gossiped (TL_GOSSIP_DEEP=0) takes disk3 from 12,904 / 13,071
  to 15,782 / 15,428 tx/s** (runs [46123986949](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46123986949)
  and [46123955563](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46123955563),
  the two phase orders, same matrix setup with the default --max-pending
  50,000), above every Rust phase above (12,987-14,387). The binary's
  default stops gossiping a validator's own clients' transactions past
  16,384 pending: on AWS that pinned 54% of transactions to the validator
  that took them, so leaders built from their own pools (107 of 142 blocks
  under the selection cap) and pinned transactions waited for their
  validator to lead (inclusion p99 11.1 s vs 3.4 s), and peers recovered
  their senders while verifying (26.9 vs 18.6 us/tx). The harness now
  exports TL_GOSSIP_DEEP=0 (scripts/harness/tempo); disk3's block interval
  is now 311 ms + 37 us x the previous block's transactions, against Rust's
  266 ms + 38 us.

- Each run's validator logs and metrics: the run artifact
  `tempo-bench-e2e-multi-region-results/cloud-artifacts/us-east-1/validator-N/`
  (tempo-node.log and the rest) and
  `s3://tempo-benchmark-artifacts-934822761402-us-east-1/runs/bench-e2e-multi-region-<run id>-1/artifacts/validator-N/`;
  txgen's per-second samples in `{baseline-1,feature-1}/txgen-report.samples.ndjson.gz`.
  Rerun: `GO=1 ROUNDS=3 TL_REF=5a44c733b01b7a232d3228c634ef778b07ab2733 sh scripts/netbench/aws.sh`
  (SMOKE=1 for one tempolang run; without GO it prints the workflow inputs).

**Uncapped 6-run matrix, disk3 at f44592f5 (always-gossip, e28baa34) vs
Rust 1.19.0** (2026-11-28, run by W2): the matrix setup
plus bench-args `--max-pending 0` on both arms (bench-args.json lists it in
all 12 phases). Before it, W2's always-gossip A/B gave disk3 15,428-15,782
tx/s against 12,904-13,071 without it (capped harness). Runs: r1-disk3
[46132013511](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46132013511),
r1-rust [46132044886](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46132044886),
r2-rust [46133502899](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46133502899),
r2-disk3 [46133533527](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46133533527),
r3-disk3 [46134788742](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46134788742),
r3-rust [46134818589](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46134818589).
Uncapped, txgen's `tps` is its send rate (26-34k/s, 0.6-1.8M sends refused
per phase), so the rows give **included** tx/s (txgen-report
`run_stats.avg_tps`: the blocks' transactions over 90 s; scripts/netbench/breakdown.py).

| Metric (median [min-max] over 6 phases) | Rust tempo | **disk3 f44592f5** |
|---|---|---|
| Included tx/s | 13,357 [12,988-13,561] | **13,804 [13,420-13,983]** (1.03x Rust) |
| Sends accepted per phase | 1.26M | 1.71M |
| Blocks / tx per block | 166 / 7,264 | 102 / 12,124 |
| Block interval p50 | 541 ms | 909 ms |
| Interval model | 247-332 ms + 29-41 us/tx | 196-285 ms + 50-55 us/tx |
| Inclusion latency p50 / p99 | 4.7 / 10.0 s | 8.8 / 19.0 s |
| RPC latency p50 / p99 | 0.67 / 99 ms | 1.73 / 102 ms |
| Build | 256-260 ms (35-37 us/tx) | 304-310 ms (execute ~207) |
| Peer path | newPayload 155-160 ms (22 us/tx) | arrival to next build 511-528 ms (40-71 ms + 37-39 us/tx) |

- **Uncapped, disk3 is 3% ahead of Rust networked**, and both networks are
  now capped by their block pipeline, not txgen. disk3 accepts 36% more
  sends into a deeper pool (TL_POOL_PENDING 120k), so its blocks are larger
  and slower and its inclusion latency is twice Rust's. Its cap is the peer
  path: each validator admits ~1.7M sends plus every peer's gossiped copy on
  the thread that verifies, so intake competes with verification (W3).
  Analysis: [docs/engine/netbench_gap.md](https://github.com/tempoxyz/tempolang/blob/main/docs/engine/netbench_gap.md), "Uncapped matrix" (9eb42f08).

**RPC hold A/B on a network** (2026-11-28, run by W2):
main 9eb42f08 plus loop accounting and vxlog, against the same build with the
RPC holding sends at 64,000 pending (pool cap 72,000). Matrix setup,
uncapped (`--max-pending 0`), both phase orders; included tx/s:

| Run | main (hold at 110,000 / cap 120,000) | **hold at 64,000 / cap 72,000** | Change |
|---|---|---|---|
| [46138760593](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46138760593) (main first) | 13,688 | **14,702** | +7.4% |
| [46138792431](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46138792431) (hold first) | 12,997 | **14,179** | +9.1% |

- The hold's median of 14,441 is **1.08x the uncapped matrix's Rust**
  (13,357).
- Why: at 110,000 each validator accepted ~1.70M sends per phase but
  included ~1.24M. The consensus mempool ring (MP_N 131,072 positions,
  holes included) filled up: validator 1 hit full 162-173k times and refused
  212-282k per phase. So peers' transactions arriving later in blocks had
  been refused locally, and verify had to recover their senders.
- With the hold, full and refused fall to 0-161 and 0-1,602. Peer verify
  drops to 22-23 us/tx (28-29 on main), arrival to verdict to 419-428 ms
  (510-519), interval p50 to 810-816 ms (906-923), and inclusion p50 to 4.2 s
  (9.0).
- The cost: RPC p99 rises from ~0.1 s to ~2 s, because sends wait at the
  hold instead of being refused.
- `scripts/harness/tempo` uses 64,000 / 72,000 only with `--trusted-peers`,
  so single-node loads keep 110,000 / 120,000. Analysis:
  [docs/engine/netbench_gap.md](https://github.com/tempoxyz/tempolang/blob/main/docs/engine/netbench_gap.md),
  "The RPC hold on a network".

**Verify-path A/B on a network** (2026-11-28, run by W2). ON is main fa7a8adb:
- 3455bdfb: no TL_PAR verify workers over disk3;
- fa7a8adb: TCP_NODELAY on the consensus connections;
- 714ece8f: the vx split;
- plus the RPC hold, loop accounting and vxlog.

OFF is the same build with 3455bdfb and fa7a8adb reverted. The setup is
the matrix's, uncapped (`--max-pending 0`, checked in bench-args.json), in
both phase orders.

| Run / phase | Arm | Included tx/s | tx/block | Interval p50 | Arrival to verdict | Exec (vx) | Arrival to node_verify |
|---|---|---|---|---|---|---|---|
| [46149787794](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46149787794) ph1 | ON | **19,361** | 12,271 | 642 ms | 277 ms | 255 ms | 1.4 ms |
| 46149787794 ph2 | OFF | 14,535 | 12,001 | 835 ms | 457 ms | 274 ms | 160 ms |
| [46149816023](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46149816023) ph1 | OFF | 14,929 | 11,583 | 807 ms | 436 ms | 257 ms | 157 ms |
| 46149816023 ph2 | ON | **19,889** | 13,162 | 665 ms | 294 ms | 270 ms | 0.8 ms |

- **ON is +33% in both orders.** Its median of 19,625 included tx/s is
  **1.47x the uncapped matrix's Rust** (13,357) and 1.36x the RPC hold
  alone (14,441).
- Inclusion latency: p50 2.8 s against 3.9 s OFF, and p99 5.5 s against
  8.8-9.3 s.
- **Verify wait:** the wait from a block's arrival to node_verify drops from
  157-160 ms to 0.8-1.4 ms. No block took the parallel-verify path (vpx 0/0
  on every block, against 327-348 OFF). The loop's block handling falls from
  8.5-8.7% of its time to 1.5%.
- **Block interval:** 171-174 ms + 37 us/tx ON, against 277-320 ms +
  41-42 us/tx OFF. It splits into build ~304-315 ms, delivery ~39 ms
  (46-51 ms OFF) and the next leader's arrival-to-build ~300 ms.
- **Arrival to verdict** is exec plus ~23 ms: ~21.5 ms in node_verify on
  full blocks, of which the hint hashing is 3.5 ms (the hint covers 81-84%
  of transactions).
- Analysis: [docs/engine/netbench_gap.md](https://github.com/tempoxyz/tempolang/blob/main/docs/engine/netbench_gap.md).

**N2 matrix, disk3 at 8b92e4ee vs Rust 1.19.0** (2026-11-28, run by W2). This
is the matrix setup uncapped (`--max-pending 0`, checked in all 12 phases),
with three rounds alternating. Runs: r1-disk3
[46208516795](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46208516795),
r1-rust [46208547562](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46208547562),
r2-rust [46210645223](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46210645223),
r2-disk3 [46210676046](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46210676046),
r3-disk3 [46213424816](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46213424816),
r3-rust [46213453699](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46213453699).
Round 3's first attempt (46211927887, 46211957044) failed before load, when
AWS had no capacity for the load generator.

| Metric (median [min-max] over 6 phases) | Rust tempo | **disk3 8b92e4ee** |
|---|---|---|
| Included tx/s | 13,320 [13,159-13,380] | **20,876 [20,692-21,439]** (1.57x Rust) |
| Accepted sends/s | 13,930 | 21,579 |
| Refused per phase | ~1.65M | 0 |
| Inclusion latency p50 / p99 | 4.62 / 9.28 s | 2.64 / 6.40 s |
| Block interval p50 | 541.5 ms | 658 ms |
| Blocks per 90 s / tx per block | 166 / 7,200 | 140.5 / 13,406 |
| RPC latency p99 | 104 ms | 935 ms |

- **disk3 is +51% over the uncapped matrix** (13,804 at f44592f5); Rust
  holds at 13,320 (13,357 then).
- disk3 includes almost everything it accepts, so its RPC hold at 64,000
  pending is now its cap. Sends wait there instead of being refused, which
  is the 935 ms RPC p99. W2's next A/B is that hold, 64,000 against 96,000
  pending.

**N3 matrix, disk3 at d31c6a21 vs Rust 1.19.0** (2026-11-29, run by W2). Same
setup as N2: uncapped (`--max-pending 0`), three rounds alternating. Runs:
r1-disk3 [46285119316](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46285119316),
r1-rust [46285127702](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46285127702),
r2-rust [46287881583](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46287881583),
r2-disk3 [46287890649](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46287890649),
r3-disk3 [46289635696](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46289635696),
r3-rust [46289644274](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46289644274).

| Metric (median [min-max] over 6 phases) | Rust tempo | **disk3 d31c6a21** |
|---|---|---|
| Included tx/s | 13,187 [13,012-13,541] | **25,381 [24,884-26,589]** (1.92x Rust) |
| Accepted sends/s | 13,859 | 25,758 |
| Refused per phase | 1.5-1.8M | 0 |
| Inclusion latency p50 / p99 | 4.76 / 10.0 s | 1.72 / 3.77 s |
| Block interval p50 | 541.5 ms | 523.5 ms |
| Tx per block | 7,096 | 12,821 |
| RPC latency p99 | 104 ms | 622 ms |

- **disk3 is +22% over N2** (20,876 at 8b92e4ee, 1.57x Rust); Rust holds at
  13,187 (13,320 in N2).
- The load generator is not the cap. txgen's generate step defaults to 2
  signing workers. With 16 signing workers, offered 80,000 tx/s and 4,000
  concurrent requests, Rust was sent 32-34k/s and still included ~13.5k,
  while disk3 accepted only ~25k/s (its RPC hold). So disk3's cap in this
  setup is its admission path. Networked runs use `--signing-workers 16`
  from N3 on.

*Rust cross-check (VERIFICATION.md): N3b's Rust arm predates the benchmark repository's Rust tuning (default pools, no maxperf build, immediate consensus verification) and refused half its sends. Rerun at b803e214: this harness 29,228 vs 13,282 (2.20x); tuned Rust arm 28,949 vs 17,080 (**1.69x**). Rust 1.19.0 re-executed all 20 exported disk3 tip20 phases all_ok.*

**N3b matrix, disk3 at acb97057 vs Rust 1.19.0** (2026-11-30, run by W2),
the rerun of N3 past 1812e072 (N3 is withdrawn with every pre-fix result).
4 validators in us-east-1, uncapped (`--max-pending 0`), 16 signing workers,
offered 80,000 tx/s with 4,000 concurrent requests, 90 s phases, three
rounds alternating (round 2 Rust first). Runs:
r1-disk3 [46343669884](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46343669884),
r1-rust [46343683374](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46343683374),
r2-rust [46343696856](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46343696856),
r2-disk3 [46347935394](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46347935394),
r3-disk3 [46347951472](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46347951472),
r3-rust [46347967057](https://github.com/tempoxyz/tempo-multi-region-benchmark/actions/runs/46347967057).

| Metric (median [min-max] over 6 phases) | Rust tempo | **disk3 acb97057** | disk3 N3 d31c6a21 (withdrawn) |
|---|---|---|---|
| Included tx/s | 13,431 [13,357-13,565] | **28,874 [27,133-30,329]** (2.15x Rust) | 25,381 |
| Sends/s txgen made | 31,786 | 28,948 | 25,758 |
| Accepted sends/s | 14,042 | 28,948 (every send) | 25,758 |
| Refused per phase | 1.40-1.63M | 0 | 0 |
| Inclusion latency p50 / p99 | 4.32 / 9.02 s | 0.89 / 1.89 s | 1.72 / 3.77 s |
| Block interval p50 | 542.5 ms | 324 ms | 523.5 ms |
| Tx per block | 7,303 | 9,754 | 12,821 |
| RPC latency p99 | 104 ms | 79 ms | 622 ms |

- **Roots cross-checked.** In every disk3 phase the four validators finalize
  the same block digest at every height (640, 632, 661, 675, 654 and 668
  heights; a digest commits to the header's state root), and none found a
  peer's block invalid (463-507 peer blocks each, re-executed with the
  state root compared). The withdrawn N3 runs pass the same check, so the
  1812e072 aliasing did not show there.
- **disk3 is bound by the load generator here.** It accepted every send and
  included 99.6% of them; txgen made ~29k sends/s to it (27.3-30.5k) and
  31.8k to Rust, which refused half. disk3's RPC p99 is 79 ms, so its hold
  does not engage. Its cap in this setup is above 28.9k; measuring it needs
  more load than one load generator gives.
- Rust holds at 13,431 (13,187 in N3).

## 75 GiB: bloat75gf, Rust tempo vs disk2 (2026-11-24)

Stage 3 (docs/DISK_NODE.md §9 step 7) at 75 GiB, with the method of
"Current" above; 100 GiB is its own section below
(scripts/storage/stage100.sh).

- Two boxctl m4-metal-small boxes in FRA, one per implementation, created
  together (a box lives at most 2 h, which one import of each and their
  loads do not fit): Rust on an AMD EPYC 4244P, disk2 on an EPYC 4245P
  (6 cores / 12 threads, 46 GB RAM, two 894 GB NVMe each, `SD` on the
  second, XFS with reflinks). Same plan, different machines: the ratio is
  across two hosts of one model.
- bloat75gf: `SIZE_MIB=76800 BLOAT_BALANCE=16777215`, generated on each
  box with the same arguments (1,264,291,332 slots, 80.9 GB dump; same
  counts on both).
- Rust tempo 1.19.0; disk2 bundle 0.1.0-tempolang+9660aeb139f4 (main
  9660aeb1 with the import index room of 60975970, which main 709e99f9's
  importer lacks: it halts at exit 107 past ~63 GiB).
- `CPUS=0-7`, `TXGEN_CPUS=8-11`, `MEM_CAP=24G`, `COLD=1`, txgen `tip20`
  at 50,000 tx/s offered, 90 s cold then warm, 1,000 senders a phase.
  One import each (disk2: two), then loads N=3 on the same box, then
  startup (Rust after its loads; disk2's on its first import, before a
  re-import for the loads).

```
# per box, as root (load.sh at 314d5384 raises txgen's nofile to the hard limit)
SIZE_MIB=76800 BLOAT_BALANCE=16777215 sh scripts/storage/setup.sh bloat75gf
sh scripts/storage/run.sh bloat75gf "import disk" <reth | tempolang@disk2>
DURATION=90 TPS=50000 READY_TIMEOUT=1800 sh scripts/storage/run.sh bloat75gf load <impl>   # x3
sh scripts/storage/run.sh bloat75gf startup <impl>
```

| Metric | Rust tempo | tempolang disk2 |
|---|---|---|
| **Load, cold: tx/s** | **25,807 [25,705-25,852]** | **3,178 [3,140-3,203]** (8.1x behind) |
| **Load, warm: tx/s** | **24,930 [24,790-25,004]** | **3,178 [3,142-3,181]** (7.8x behind) |
| Cold Mgas/s | 1,350 | 166 |
| Block p50 / p99, cold | 295 / 398 ms | 319 / 737 ms |
| Block p50 / p99, warm | 297 / 392 ms | 328 / 692 ms |
| Device read per transaction, cold / warm | 393 / 213 B | 1,858 / 410 B |
| Funding failures | 0 | 0 |
| Node CPU, both phases | 1,318 s | 576 s |
| Peak RSS under load (process tree) | 0.35 GB | 34.9 GB (cgroup peak 15.2 GB) |
| **Import wall time** | 3,730 s | **753 s [742-763]** (5.0x faster) |
| Import peak RSS | 25.2 GB | 6.74 GB |
| Write amplification (device / dump) | 7.97x | 2.22x |
| **Datadir** | 197.3 GB (156 B/slot) | **48.3 GB (38.2 B/slot)** |
| Startup to ready | 0.22 s | 4.70 s [4.59-4.81] |

**disk2 at d8630e8c on an m4-metal-large (2026-11-25)**, same box as the
10 GiB large-box rows above, N=3 (Rust's 75 GiB row above was on an
m4-metal-small; no Rust 75 GiB run fit this box's 2 h after the 10 GiB
matrix):

| Metric | disk2 d8630e8c, m4-metal-large |
|---|---|
| Load, cold / warm: tx/s | 2,168 [2,163-2,169] / 2,277 [2,276-2,310] |
| Block p50 / p99, cold | 391 / 2,372 ms |
| Device read per tx, cold / warm | 2,238 / 466 B |
| Import / datadir | 785 s / 48.3 GB |
| Startup to ready | 4.99 s |

From 10 to 75 GiB d8630e8c loses 18% (2,656 to 2,168 cold), with d8630e8c's
regression (above) in both.

**disk2 at main 5f46c19d (d8630e8c reverted) on an m4-metal-large
(2026-11-25)**, bench box 4, N=3: cold **4,509 [4,417-4,890]**,
warm **4,856 [4,753-4,911]** tx/s; block p50/p99 cold 380 / 1,090 ms; device
read per tx 1,225 / 217 B cold / warm; import 765 s into 48.3 GB; startup
5.10 s. From 10 to 75 GiB it loses 17% (5,401 to 4,509 cold); against the
m4-metal-small Rust 75 GiB row (25,807 cold) that is 5.7x, across two hosts.

**disk2 at main 5aea7b1b on an m4-metal-large (2026-11-25)**, bench box 5,
N=3: cold **4,958 [4,901-4,959]**, warm **4,960 [4,918-4,993]** tx/s (+10% / +2%
over 5f46c19d); block p50/p99 cold 383 / 1,059 ms; device read per tx 1,111 /
212 B; import 767 s into 48.3 GB; startup 4.96 s. From 10 to 75 GiB it loses
10% cold (5,512 to 4,958).

**disk2 at main 09ebed8a (2026-11-25)**, bench box 6 (EPYC 9254, PERC
SSDs), N=3: cold **5,285 [5,245-5,313]**, warm **5,307 [5,280-5,346]** tx/s
(+7% over 5aea7b1b's 4,958 on another box); block p50/p99 cold 378 / 1,035
ms; device read per tx 1,472 / 286 B; import 789 s into 48.3 GB; startup
4.65 s. From 10 to 75 GiB it loses 18% cold (6,439 to 5,285).

**disk2 at main cda3d973 (2026-11-25)**, bench box 7 (EPYC 9254,
direct NVMe), N=3: cold **5,469 [5,446-5,487]**, warm **5,508 [5,498-5,537]**
tx/s (+10% over 5aea7b1b's 4,958 on the same disk type); block p50/p99 cold
380 / 983 ms; device read per tx 904 / 190 B; import 779 s; startup 4.94 s.
From 10 to 75 GiB it loses 18% cold (6,653 to 5,469).

**disk2 at main 5e0501a8 (2026-11-26)**, bench box 8 (EPYC 9254,
direct NVMe), N=3: cold **5,533 [5,526-5,548]**, warm **5,562 [5,497-5,587]**
tx/s (+1% over cda3d973); block p50/p99 cold 386 / 980 ms; device read per tx
1,019 / 191 B; import 744 s; startup 3.52 s. From 10 to 75 GiB it loses 18%
cold (6,751 to 5,533).

**disk2 at main 0b4faae4 (2026-11-26)**, bench box 9 (EPYC 9254,
direct NVMe), N=3: cold **6,053 [6,052-6,066]**, warm **6,035 [5,987-6,050]**
tx/s (+9% over 5e0501a8); block p50/p99 cold 382 / 919 ms; device read per tx
924 / 177 B; import 679 s; startup 2.90 s. From 10 to 75 GiB it loses 16%
cold (7,236 to 6,053).

**disk2 at main 29247689 (2026-11-26)**, bench box 10 (EPYC 9254,
direct NVMe), N=3: cold **7,054 [7,039-7,118]**, warm **6,850 [6,808-6,853]**
tx/s (+17% cold, +14% warm over 0b4faae4); block p50/p99 cold 369 / 898 ms;
device read per tx 157 / 159 B; import 694 s; startup 3.00 s. From 10 to
75 GiB it loses 17% cold (8,533 to 7,054).

**disk3 at a12cc61c, M1 (2026-11-26)**, bench box 11 (EPYC 9254,
direct NVMe), N=3: cold **6,727 [6,657-6,737]**, warm **6,690 [6,659-6,705]**
tx/s; block p50/p99 cold 369 / 920 ms; device read per tx 813 / 161 B;
import 680 s; datadir 48.3 GB; startup 2.88 s. From 10 to 75 GiB it loses
20% cold (8,366 to 6,727). disk2 at 29247689 on another box of this model
did 7,054 cold.

**disk3 at a2a67cf6, M1b (2026-11-26)**, bench box 12 (EPYC 9254,
direct NVMe, same server as M1), N=3: cold **7,436 [7,415-7,442]**, warm
**7,308 [7,277-7,376]** tx/s (+11% cold over M1's 6,727, and above disk2's
7,054 at 29247689); block p50/p99 cold 366 / 968 ms; device read per tx
148 / 146 B; import 674 s; datadir 48.3 GB; startup 3.30 s. From 10 to
75 GiB it loses 20% cold (9,342 to 7,436).

**disk3 at a8c3e36b, M2a (2026-11-27)**, bench box 13 (EPYC 9254,
direct NVMe, performance governor, clock gate passed), N=3: cold **18,363
[18,328-18,579]**, warm **18,642 [18,175-18,655]** tx/s (2.5x M1b's 7,436);
block p50/p99 cold 300 / 882 ms; device read per tx 55 / 54 B; import 636 s;
datadir 48.3 GB. The load cgroup's peak reached MEM_CAP (25.8 GB, page
cache included) in all three runs, without an OOM kill. From 10 to 75 GiB it
loses 6% cold (19,597 to 18,363), against 20% at M1b.

**Rust tempo 1.19.0 at 75 GiB beside M2a (2026-11-27)**, bench box 18
(EPYC 9254, direct NVMe, performance governor; clock gate one core 4,149
MHz, cores 0-7 4,068 MHz; sha3 micro 1.761M / 1.747M Python hashes/s at
start / end), same caps, N=3 (all three loads ran): cold **23,566
[23,520-23,883]**, warm **23,517 [23,445-23,552]** tx/s; block p50/p99 cold
289 / 475 ms; device read per tx 439 / 236 B; node CPU 1,395 s; load cgroup
peak 19.5 GB; import 5,174 s; datadir 197.3 GB; startup 0.27 s. **disk3 M2a
is 0.78x Rust cold and 0.79x warm at 75 GiB** (18,363 / 18,642), against
0.82x cold at 10 GiB: Rust loses 2% from 10 to 75 GiB (24,030 to 23,566),
disk3 6%. disk3 imports 8.1x faster (636 s) into a quarter of the datadir.

**disk3 at 147db04c, M2b (2026-11-27)**, bench box 15 (EPYC 9254,
direct NVMe, performance governor, clock gate passed), N=3: cold **21,446
[21,208-21,502]**, warm **21,610 [20,866-21,685]** tx/s (+17% over M2a's
18,363); block p50/p99 cold 322 / 451 ms; device read per tx 50 / 292 B;
import 621 s; datadir 48.3 GB; startup 5.82 s (RSS 9.0 GB). **0.91x Rust
cold and 0.92x warm at 75 GiB** (23,566 / 23,517 on bench box 18),
against 0.78x at M2a. The load cgroup peak sits at MEM_CAP (25.8 GB, page
cache included) in all three runs, without an OOM kill. From 10 to 75 GiB
disk3 loses 9% cold (23,600 to 21,446), Rust 2%.

**disk3 at 5a44c733, M2c (2026-11-27)**, bench box 17 (EPYC 9254,
direct NVMe, performance governor, clock gate passed), N=3: cold **27,873
[27,861-27,994]**, warm **27,150 [27,037-27,260]** tx/s (+30% over M2b's
21,446); block p50/p99 cold 300 / 438 ms; device read per tx 52 / 536 B;
node CPU 142 us/tx (1.78x over the 80 us budget); import 615 s; datadir
48.3 GB; startup 5.81 s (RSS 9.0 GB). **1.18x Rust cold and 1.15x warm at
75 GiB** (23,566 / 23,517 on bench box 18), the first 75 GiB row
ahead of Rust. The load cgroup peak sits at MEM_CAP (25.8 GB, page cache
included) without an OOM kill. From 10 to 75 GiB disk3 loses 9% cold
(30,575 to 27,873), Rust 2%.

**disk3 at 6a77e583, M2d (2026-11-28)**, bench box 27 (EPYC 9254, direct
NVMe, performance governor, clock gate passed), N=3: cold **33,302
[32,235-34,032]**, warm **32,515 [32,106-33,949]** tx/s (+19% over M2c's
27,873); block p50/p99 cold 282 / 529 ms; device read per tx 34 / 511 B;
node CPU 144 us/tx (1.80x over the 80 us budget); import 640 s; datadir
48.3 GB; startup 5.81 s (RSS 8.9 GB). **1.41x Rust cold and 1.38x warm at
75 GiB** (23,566 / 23,517 on bench box 18). The load cgroup peak sits at
MEM_CAP (25.8 GB, page cache included) without an OOM kill. disk3 now holds
its 10 GiB rate at 75 GiB (32,802 cold at 10 GiB, 33,302 at 75 GiB); Rust
loses 2%.

**disk3 at 1de3d997, M2e (2026-11-28)**, bench box 34 (EPYC 9254, direct
NVMe, performance governor, clock gate passed), N=3: cold **34,391
[34,389-34,697]**, warm **34,703 [34,266-34,728]** tx/s (+3.3% over M2d's
33,302); block p50/p99 cold 281 / 517 ms; device read per tx 35 / 518 B;
node CPU 136 us/tx; import 625 s; datadir 48.3 GB; startup 6.0 s (RSS 8.9
GB). **1.46x Rust cold at 75 GiB** (23,566 on bench box 18). The load cgroup
peak sits at MEM_CAP without an OOM kill. disk3 holds its 10 GiB rate at
75 GiB (34,931 to 34,391, -1.5%).

- **From 10 to 75 GiB Rust loses 2% (26,300 to 25,807 cold) and disk2
  29% (4,460 to 3,178)**, so the gap widens from 5.9x to 8.1x on this box
  model. disk2's blocks hold their ~320 ms cadence but its p99 doubles (420
  to 737 ms), and each transaction reads 1,858 B cold against 2,505 B at
  10 GiB: the loss is not more device reads per transaction.
- **Import and size scale for disk2**: 38.2 B per slot (39.8 at 10 GiB),
  5.0x faster than Rust, a quarter of its datadir, 3.6x less written.
- disk2's process-tree RSS counts shared mappings once per worker (the
  cgroup peak, 15.2 GB, is what it held); no OOM kill in either.
- Box-only issues met on the way, fixed or worked around: tempo's txgen
  pipeline `ulimit -Sn unlimited` (fixed in load.sh, 314d5384); the box
  needs `git` (tempo's helpers.nu calls it); a disk2 load on a copy of a
  datadir that startup ran exits 64, so startup runs last.

## Pipelined disk2 (TL_PIPE=1): the build bench, mode B (2026-11-27)

W3's pipeline (docs/ARCHITECTURE.md "Pipelined propose", DISK_NODE.md 9.7): block N+1 executes on N's post-state while a forked sealer roots N; N is sealed when its root is attached.

An m4-metal-large bench box (EPYC 9254, 48 threads; datasets on a PERC H755N virtual disk, not direct NVMe, root md mirror resyncing), main 3f2287c5 plus the v2 flat-merge build fix (tree 26975be1). Two bundles from the same tree: STATE_FILES=disk2 (d2) and STATE_FILES=disk2 PIPE_PROPOSE=1 (d2pp, bin/PIPE turns TL_PIPE=1 on). bloat10gf generated and imported on the box; ROUNDS=1 NONCE=expiring scripts/storage/buildbench.sh, CPUS=0-7 MEM_CAP=24G COLD=1 TXGEN_CPUS=8-15, rotated d2 d2pp | d2pp d2 | d2 d2pp, N=3 per arm.

The pipelined P line is not comparable field by field: its t is the block it seals, while x, s and the ft_* fields are the next block's, executed in the same call. So the rate here is the wall time between consecutive full blocks (t >= 1000, P line w= stamps), the same for both arms: what a lone validator sustains, consensus included.

| Arm | tx/s between full blocks (3 runs) | mean ± sd | wall us/tx (median of runs) | txs/block p50 | root wait p50 / p90 (us) | seal p50 (us) |
|---|---|---|---|---|---|---|
| disk2 | 6,579, 6,736, 6,564 | 6,626 ± 95 | 141.6 | 2,890-2,971 | 39,542-41,010 / ~48,000 (on-thread root) | 29,429-29,950 |
| disk2 pipelined | 10,287, 9,956, 9,652 | 9,965 ± 318 | 91.4 | 4,608-4,990 | 9,215-13,817 / 272,065-322,281 (attach wait) | 2,440-3,129 |

- **+50% builder rate, no overlap between arms** (9,652 worst pipelined vs 6,736 best plain). Every full pipelined block but one was executed a call ahead (pre=3: 25/25, 27/27, 27/28 pairs).
- **The roots left the thread**: PS lines (per run) 33-35 deferred, all rooted by the sealer, 0 on the node, 0 refused or dropped, 52-53 finalized from kept layers, no root-ahead rounds on the node. The seal is 3 ms instead of 30.
- **What caps it now: the sealer's root.** 14-17 of 33-35 attaches waited, 2.34-2.35 s in all per run; the p90 attach wait of ~0.3 s is a root slower than the next block's execution (~5k-tx blocks, no root-ahead). disk3 with r3 as the root replaces this sealer (engine item 4).
- buildbench's own RESULT line reads exec 93-96 -> 32-33 and build 114-118 -> 50-54 us/tx, but those mix two blocks' fields (above); the wall rate is the claim.
- Not measured: the RPC feed (FEED=rpc), load.sh, 75 GiB.

```
# bundles (box): STATE_FILES=disk2 [PIPE_PROPOSE=1] sh scripts/harness/pack.sh /data/bundles/tl-d2[pp]
SD=/data/storage CPUS=0-7 MEM_CAP=24G COLD=1 TXGEN_CPUS=8-15 TXGEN_TEMPO_BIN=<txgen 853e77f>/release/txgen-tempo   TL_FRONT_D2=... TL_FRONT_D2PP=... ROUNDS=1 NONCE=expiring sh scripts/storage/buildbench.sh tempolang@d2[pp] bloat10gf
python3 -I scripts/storage/bbrate.py   # wall rate between consecutive full blocks from each run's blocks file
```


## Pipelined disk3 (TL_PIPE=1, r3 roots): the build bench, mode B (2026-11-27)

W3's pipeline on disk3 (docs/engine/disk3.md section 10): block N's root runs in r3's workers while N+1 executes; N is sealed at attach.

An m4-metal-large bench box (FRA; EPYC 9254, 48 threads; datasets on a direct Samsung PM9A3 3.84 TB NVMe), main e32d73e0. Two bundles from that tree: STATE_FILES=disk3 (d3, TL_D3_R3=1 by default) and STATE_FILES=disk3 PIPE_PROPOSE=1 (d3pp, bin/PIPE turns TL_PIPE=1 on). bloat10gf generated and imported on the box; ROUNDS=1 NONCE=expiring scripts/storage/buildbench.sh, CPUS=0-7 MEM_CAP=24G COLD=1 TXGEN_CPUS=8-15, rotated d3 d3pp | d3pp d3 | d3 d3pp, N=3 per arm. Rate as in "Pipelined disk2" above (scripts/storage/bbrate.py: wall time between consecutive full blocks; the pipelined P line's x, s and ft_* fields are the next block's).

| Arm | tx/s between full blocks (3 runs) | mean ± sd | wall us/tx, median pair | txs/block p50 | P-line root_us p50 / p90 | seal_us p50 |
|---|---|---|---|---|---|---|
| disk3 | 14,389, 14,147, 14,496 | 14,344 ± 179 | 69.9-73.9 | 3,642-3,973 | 66,078-77,803 / 113,332-127,953 | 18,625-22,618 |
| disk3 pipelined | 23,513, 23,000, 25,930 | 24,148 ± 1,565 | 50.6-61.1 | 4,305-4,386 | 22,078-23,442 / 33,783-34,686 | 1,922-1,958 |

- **+68% builder rate, no overlap between arms** (23,000 worst pipelined vs 14,496 best plain); every full pipelined block was executed a call ahead (pre=3: 20/20, 20/20, 19/19).
- **Roots**: PD lines per run 45-47 deferred, 26-29 attached by r3, 0 refused; only 3-4 attaches waited on r3 (43-122 ms in all per run). The pipelined P line's root_us (~22 ms p50) is the attach including the keep of the block into v2's layer (d3s_keep), which still runs on the serial thread: the next piece to move, with seal and finalize (docs/engine/disk3_profile.md's 7.5 + 5.3 us/tx).
- Seal 2 ms instead of ~20.
- Build bench, not load.sh: it has no RPC intake or txgen at load time, so these rates are the builder's, not a scoreboard row. Not measured: load.sh, FEED=rpc, 75 GiB.


## Pipelined disk3 under load: no win yet (2026-11-27)

The build bench's +68% ("Pipelined disk3" above) does not carry to txgen's load. An m4-metal-large bench box (FRA2; EPYC 9254, direct PM9A3 NVMe), main 04433a8f (disk3 bundles run W1's stager, TL_D3_STX=1). Bundles: STATE_FILES=disk3 (d3) and STATE_FILES=disk3 PIPE_PROPOSE=1 (d3pp), plus a test build d3pk, which is d3pp with the cadence kept (node/pipe_glue.tl without its "vg_block_ms = 0 while the pool has entries", not on main). Command: GROUP=w3load ROUNDS=3 DURATION=90 TPS=50000 scripts/storage/run.sh bloat10gf load, rotated, CPUS=0-7 MEM_CAP=24G COLD=1 TXGEN_CPUS=8-23. d3pk ran three rounds right after the d3/d3pp rounds, on the same box.

| Arm | cold tx/s (3 runs) | cold mean ± sd | warm tx/s (3 runs) | warm mean ± sd | block p50 / p99 ms (cold) | txs per block (run p50) |
|---|---|---|---|---|---|---|
| disk3 | 17,049, 16,753, 16,585 | 16,795 ± 235 | 17,823, 18,108, 17,971 | 17,967 ± 142 | 308-312 / 420-436 | 1,840-2,212 |
| disk3 pipelined (no cadence) | 12,095, 13,201, 12,987 | 12,761 ± 587 | 6,804, 6,359, 5,989 | 6,384 ± 408 | 50-51 / 420-422 | 832-863 |
| disk3 pipelined, cadence kept (test build) | 16,457, 16,605, 16,493 | 16,518 ± 77 | 16,842, 16,804, 16,572 | 16,739 ± 146 | 192-196 / 458-621 | 1,615 |

- **The pipeline's zero cadence loses under load:** -24% cold, -64% warm. Under RPC load the pool always holds entries, so the pipelined node cuts a block every ~51 ms with ~850 transactions. Each block's fixed costs (consensus round, JOURNAL.cand fdatasync, finalize ~4 ms) then dominate. In the warm phase txgen's offered rate falls to ~7k with send failures.
- **With the cadence kept it ties:** -1.7% cold, -6.8% warm against plain disk3. Both arms sit at ~16.5-18k, where txgen's offered rate tracks inclusion (17.4-19.2k offered). The cap under load is intake (RPC, admission, classification), not the build's serial step the pipeline shortens. A pipelined selection waits on arrivals: PP lines show sel_us up to ~220 ms for a few dozen transactions.
- **What follows:** pipelined disk3 stays off by default (pack.sh unchanged). The pipeline pays under load only after intake leaves the serial path (engine item 3) and the cadence policy is fixed (keep the node's cadence, or close a block at a size or deadline rather than at every call).


## Pipelined disk3 with the cadence rule, at main 3676ce55: still no win (2026-11-28)

The load A/B again, now that intake is no longer the cap (admission prefetch off, 5a44c733) and the pipeline keeps the node's cadence (db532afa). An m4-metal-large bench box (FRA, sv_bBmw0KyKw59VR; EPYC 9254, 3,568 MHz average all-core under a 48-way spin, governor set to performance; datasets on a direct PM9A3 NVMe). The first box offered, sv_3xMV0xwdyamQp, was deleted unused: docs/PERF.md records it as ~10x slow under all-core load. Bundles from main 3676ce55: STATE_FILES=disk3 (d3) and STATE_FILES=disk3 PIPE_PROPOSE=1 (d3pp), both with the stager on (TL_D3_STX=1). Arms rotated d3 d3pp | d3pp d3 | d3 d3pp, CPUS=0-7 MEM_CAP=24G COLD=1, run with scripts/storage/run.sh bloat10gf load.

| Offered | Arm | cold tx/s (runs) | cold mean ± sd | warm tx/s (runs) | warm mean ± sd | block p50 / p99 cold, warm (ms) |
|---|---|---|---|---|---|---|
| 50k (TXGEN_CPUS=8-15, M2c's method), N=3 | disk3 | 33,117, 32,644, 32,603 | 32,788 ± 285 | 33,120, 32,771, 32,910 | 32,933 ± 176 | 281-285 / 427-434, 282-284 / 428 |
| 50k, N=3 | disk3 pipelined | 33,035, 33,002, 32,981 | 33,006 ± 27 | 33,267, 33,614, 32,872 | 33,251 ± 371 | 279-282 / 428-437, 282-295 / 479-631 |
| 150k (TXGEN_PIPES=4 TXGEN_CPUS=8-23 LOAD_ACCOUNTS=1250 --max-pending 0), N=2 | disk3 | 28,580, 29,113 | 28,846 ± 377 | 31,202, 31,086 | 31,144 ± 82 | 343-349 / 586-637, 347 / 540-542 |
| 150k, N=2 | disk3 pipelined | 27,530, 27,741 | 27,635 ± 149 | 29,861, 29,936 | 29,898 ± 53 | 350-359 / 565-574, 340-341 / 459-496 |

- **At 50k it ties** (+0.7% cold, +1.0% warm, arms overlap). Both arms sit near txgen's answered rate (~34-35.7k), so the offered load caps them. Plain disk3 here is 7% above M2c's 30,575 / 30,092, on a different box at a lower clock-gate.
- **At 150k, where the node is the cap, it loses: -4.2% cold, -4.0% warm, no overlap** (pipelined best 27,741 < plain worst 28,580 cold; 29,936 < 31,086 warm). Node CPU over both phases is 1,246 s vs 1,226 s (+1.6%).
- Per-stage us/tx on the pipelined serial thread (scripts/engine/budget.py, full blocks after block 20; 150k / 50k): execute 16.83 / 13.54, select 4.50 / 3.44 (lane merge 3.74 / 2.77), finalize 2.75 / 2.25 (commit 1.88 / 1.54), attach 1.19 / 0.80 (all of it the keep into the stager: r3's wait is 0), broadcast 0.80 / 0.78, done 0.41, post 0.17, seal 0.13, glue 0.19. Total of stages 26.96 / 21.55. Every stage is within its ratchet.
- What the pipeline saves on this config is small: r3's root wait (0 here; 5.6% of the plain thread in docs/engine/disk3_profile.md) and the seal (0.13). It pays the keep at attach (1.2 us/tx) and executes on a provisionally sealed overlay. The serial step is execution plus selection plus finalize, which no pipeline overlap removes on one thread. So pipelined disk3 stays off by default: pack.sh unchanged.


## Pipelined disk3 at 150k offered, and the deferred root with peers (TL_PIPE_NET): both lose (2026-11-30)

docs/engine/disk3.md section 10.1 has the method and the full tables. An m4-metal-large bench box (EPYC 9254,
FRA, server sv_ogXka9rlX0JdB, 48 busy loops 3,572 MHz), main 807f595c, bloat10gf, 150k offered with
TXGEN_PIPES=4 LOAD_ACCOUNTS=1250 --max-pending 0 (the disk3 M2c high-offered method), rotated, N=3:

- **disk3 pipelined (TL_PIPE=1) -12.2% cold, -13.5% warm, no overlap**: 46,972 -> 41,234 cold
  (worst d3 46,560 > best d3pp 41,658), 48,351 -> 41,807 warm. Root on the leader's path 20.6 -> 14.6 ms a
  block, of it the attach's wait 17.1 ms (the stager keep); interval 309 -> 316 ms mean; txgen offered
  ~51k -> ~43k.
- **AWS, 4 validators, TL_PIPE_NET=1 (wip/w3-pipe-net) against TL_PIPE=1, both orders: -13.1% and -12.0%**
  (32,576 -> 28,320 and 32,190 -> 28,314 tx/s; runs 46436808394, 46436835811). N's root wait falls to
  ~3 ms and the proposer's roots halve (11.6-12.0 -> 6.0 ms), but the vote waits for the next block's
  whole build (~280 ms p50), so pa_ms rises 384-409 -> 442-471 ms. Not landed.

## Method

- Host: dev-georgios (32 cores, 62 GB RAM, NVMe md RAID). It is shared: other
  jobs (nanocode-sim) ran during some rounds, so the 1-minute load average at
  the start of every run is listed below.
- Matched resources for both implementations: `CPUS=0-7` (taskset), `MEM_CAP=24G`
  (cgroup v2 memory.max in a delegated cgroup, `SB_CG_ROOT`), `COLD=1` (page
  cache dropped before each run). txgen runs on cores 8-15, off the nodes'.
- Dataset: `setup.sh bloat10g` (`SIZE_MIB=10240`, 4 TIP-20 tokens, seed 42):
  one 11.1 GB state dump (10,606 MiB) and genesis, imported by both.
- tempolang: `STATE_FILES=disk` validator bundle (state read from the datadir
  v1 store, `TL_DATADIR_V1=1`), built from the main commit in the table.
- Load (`scripts/storage/load.sh`): the imported datadir copied, regenesis to a
  one-validator devnet, the node started with the argv of tempo's own
  `bench-e2e.nu`, then tempo's txgen pipeline (`tip20` preset: TIP-20 transfers,
  expiring nonces, 1,000 funded accounts, 8 signing workers) at 50,000 tx/s
  offered for 90 s, twice: cold (just after start), then warm (same node,
  after the cold backlog drained). Metrics from the node's own blocks over RPC,
  blocks after the first 5.
- N=3 per implementation, alternating reth / tempolang. Medians, with
  [min-max] ranges. No run was dropped.
- CPU frequency governor on bench boxes (m4-metal-large): from 2026-11-26
  14:34 HST every scoreboard box runs the `performance` governor on every
  core, set before the first run and recorded in its row. Under the image's
  default `schedutil`, cores idle at 1.5 GHz between runs, and W2 measured
  up to 30% run-to-run variance for one config, against under 1% with
  `performance`. Earlier bench-box rows ran `schedutil`: M1b
  (a2a67cf6) recorded it, and rows from 5aea7b1b to M1 (a12cc61c) used the
  same image without changing the governor. Compare rows across boxes or
  governors with that in mind; each row's Rust column, on the same box, is
  the matched reference.
- Loopback conntrack (engine decision, 2026-11-29): conntrack/nftables on loopback costs ~1.9 us/tx in the front workers alone, so every bench arm (disk3, xe, xe over disk3, in-memory, Rust) runs with raw-table NOTRACK on lo (`iptables -t raw -A PREROUTING -i lo -j NOTRACK`, `-A OUTPUT -o lo -j NOTRACK`), set before the first run and recorded with the box's clock files. The bench boxes have done this since bench box 28 (public-mix at a3b1e341, 2026-11-28), and scripts/engine/xe_box.sh's setup always has. Earlier bench-box rows (M2d and before) and rows from stage100.sh or bench-box loads run elsewhere had conntrack on.
- Chain-import verifier independence (engine decision, 2026-11-29): the verifier must compute roots without r3 (its own trie), or a bug in r3 would pass on both sides. Every STATE_FILES=full bundle packed with scripts/node-devnet/build-validator.sh's default links r3 (FULL_R3=1), and r3 runs in it only when TL_FULL_R3=1 is in the verifier process's own environment (the default between 2211b723 and 9dfdcc94). A verified row counts when its verify bundle's commit is after 9dfdcc94, TL_FULL_R3 reached the verifier at most as an xe_box.sh run argument (which verify does not inherit), and its verify logs do not contain 'state_full: r3 roots'. Until xe_box.sh pins this itself, bench verify bundles are packed fresh at the run's commit with FULL_R3=0 (store/state_r3_none.tl) and run with TL_FULL_R3=0; each verified row states its verifier's build and environment.
- Code layout (engine decision, 2026-11-29, from docs/PERF.md's layout study at d159a072): where the linker places the text alone moves xe micro-benchmarks 2.5-6% (an A/A at K=8 pads: xe_kern 20k parts=7 range 2.46%, 1M parts=7 3.0-3.5%, 1M parts=0 5.4-6.0%) and replay 0.2-0.4% (sd_pads inside its ~1% run noise). So xe_kern, xe_sys and r3_bench A/Bs run scripts/bench-box/layout-ab.sh with K >= 8 text pads (TL_TEXT_PAD) and N >= 4 rounds per pad, interleaved and shuffled, and call a win or loss only when ci95_pads (the pad as a random effect) excludes 0. Replay A/Bs run scripts/bench-box/ab.sh with N=8, plus K >= 4 pads for effects under 0.5%. Every such row reports sd_pads, runs on a fast server (clock gate passed) and records the server id and MHz. Whether node-level included tx/s needs pads too is being measured (xe over disk3 at 150k, K=4 pads): until then a node-level A/B claiming under ~3% says it ran at one layout.
- Per-transaction CPU budget (from 2026-11-27): every bench-box
  scoreboard runs `python3 -I scripts/bench-box/budget.py <results.jsonl>`,
  which derives node CPU per included transaction per load run (load.cpu_ms
  over both phases, divided by (cold + warm tx/s) x 90 s) and exits 1 when
  disk3's median exceeds scripts/bench-box/budget.txt's
  `node_cpu_us_per_tx` (80: ENGINE.md's 100k tx/s on 8 cores). Rust is
  printed for reference (~326-338 us/tx at 10 GiB, matching ENGINE.md's
  332). disk3 so far, 10 GiB at 50k: M1 488, M1b 473, M2a 160, M2b 142
  us/tx (1.78x over); 75 GiB M2b 151; 150k-offered M2b 169.
- Profiling: do not attach `perf record -g` to the disk2 validator during a
  load. It roughly halves disk2's rate on bloat10gf (about 4.5k against
  about 9k tx/s), so the profile shows a thread waiting for work. Sample its
  state from /proc instead: `PROFILE_PERF=0 sh scripts/storage/stage100.sh
  load ...` writes the thread's state, wait channel, faults and schedstat
  ("Disk2's validator thread at ~9k tx/s" below).

## Commands

```
export SD=~/rsb/sd TL_FRONT=<bundle> TL_DATADIR_V1=1 CPUS=0-7 MEM_CAP=24G COLD=1 \
  SB_CG_ROOT=/sys/fs/cgroup/user.slice/user-1000.slice/user@1000.service/app.slice \
  TXGEN_TEMPO_BIN=<txgen>/release/txgen-tempo TXGEN_BENCH_BIN=<txgen>/release/bench
sh scripts/storage/setup.sh bin   # also nu >= 0.117.0 and uv into $SD/bin when missing (txgen's pipeline; load.sh stops early without them)
SIZE_MIB=10240 sh scripts/storage/setup.sh bloat10g
STATE_FILES=disk sh scripts/harness/pack.sh "$TL_FRONT"
for r in 1 2 3; do for i in reth tempolang; do
  GROUP=s2 sh scripts/storage/run.sh bloat10g "import disk startup" $i; done; done
for r in 1 2 3; do for i in reth tempolang; do
  DURATION=90 TPS=50000 GROUP=s2 sh scripts/storage/run.sh bloat10g load $i; done; done
```

## 10 GiB, single node (main 73f14eba, 2026-11-21)

| Metric | Rust tempo | tempolang |
|---|---|---|
| Import wall time | 519 s [506-521] | 864 s [861-871] |
| Import entries/s | 335k [333k-343k] | 201k [200k-202k] |
| Import CPU | 702 s | 783 s |
| Import peak RSS | 14.1 GB | 4.26 GB |
| Device bytes written | 90.0 GB | 75.8 GB |
| Write amplification (device / dump) | 8.10x | 6.82x |
| Datadir on disk | 27.7 GB | 33.9 GB |
| Bytes per slot | 159.5 | 194.9 |
| Startup to ready | 0.265 s [0.256-0.270] | 0.272 s [0.269-0.283] |
| Startup bytes read | 183 MB | 23 MB |
| Steady RSS after start | 0.32 GB | 1.01 GB |
| **Load, cold: tx/s** | **2,246 [2,211-2,248]** (funding-capped: see the funded re-baseline, 2026-11-23) | **615 [600-618]** |
| Load, cold: Mgas/s | 117.5 | 32.2 |
| Load, cold: block p50 / p99 | 468 / 1,226 ms | 551 / 1,052 ms |
| Load, cold: disk read per tx | 5.9 KB | 34.8 KB |
| Load, warm: tx/s | 201 [200-201] (funding-capped, see below) | 720 [710-723] |
| Load, warm: block p50 / p99 | 465 / 1,291 ms | 551 / 1,032 ms |
| Load, warm: disk read per tx | 2.0 KB | 8.7 KB |
| Node CPU over both phases | 540 s | 73 s |
| Peak RSS under load | 0.35 GB | 1.20 GB |
| OOM kills | 0 | 0 |

The import cgroup peak reached the 24 GiB cap for both (it counts page cache);
neither was OOM killed. Load averages at run start: import 1.1-3.7, load 2.4-16.6
(tempolang's load rounds overlapped other jobs: 7.7, 16.6, 11.2; Rust's 2.4, 4.4,
5.7).

### Reading it

- **Import:** tempolang uses 30% of the memory and writes 16% less, but takes
  1.67x as long at 10 GiB (1 GiB: 76 s vs 77 s). Its datadir is 22% bigger.
- **Load:** on state read from disk, tempolang includes 3.7x fewer transactions
  than Rust when cold, while each transaction reads 5.9x more from disk. Its
  blocks hold steady at about 550 ms, so the cap is the work per transaction
  inside the block, not the block pacing. The in-memory tempolang node did
  5,586 tx/s on 512 MiB state (tempoxyz/jempo docs/NETBENCH-HAND-3CLIENT.md), so the gap is the disk
  read path (state_disk.tl over eng.tl: no eviction-aware prefetch, a cold
  page fault per account and slot).
- **Offered load:** txgen offers 50k tx/s. Rust's RPC rejected 95% (cold) and
  99.6% (warm) of submissions; tempolang's RPC applies backpressure (68k sent,
  67k included). **Rust's warm figure is a txgen/pool artifact, not storage:**
  its blocks carry about 100 transactions while 4.5M were offered. It stays in
  the table as measured and needs its own investigation before it is quoted.

### Datadir v1 default

Not yet. v1 is the only format the disk node runs on and it imports with
less memory and writing, but the disk node is 3.7x behind Rust under cold
load at 10 GiB, and reads 5.9x the bytes per transaction. Make it the default
once the disk read path closes that gap; until then `TL_DATADIR_V1=1` stays
opt-in.

## Kv page pool and one root per block (2026-11-22)

Change: `node/state_disk.tl`'s engine RAM budget 512 -> 4096 MiB (kv's page
pool 256 MiB -> 2 GiB, its dirty budget 32,768 -> 262,144 pages), and the
root reuse: `sdk_final` commits the batch `st_persist_root` already staged
and rooted when every input `sdk_stage` reads is byte for byte what it was
then (`sdk_pack`: the lists and the listed records' fields), instead of
staging again and recomputing the same root.

Where the time went before it (main 95e989cd, profiled cold run: perf record
on cores 0-7, syscall tracepoints, the node's P and F lines):

- The validator thread was on CPU 79% of a 60 s cold window, not waiting
  (the 73 s "node CPU" above undercounts). In that window it made 587k
  4 KiB preads (2.4 GB, mostly page-cache hits, 15 s), wrote 6.2 GB
  (1.0M pwrites) and ran 641 fdatasyncs (7.1 s).
- A block of ~900 transactions cycled in ~1,460 ms: the cadence wait
  ~540 ms, execution ~150, state root ~115, then the commit at
  finalization (F - P) ~630 ms, followed by two near-empty blocks. The
  commit checkpointed every block (the 256 MiB pool is smaller than one
  block's dirty pages plus the tree's internal pages, ~120 MB of
  copy-on-write pages per block) and recomputed the root the build had
  just computed (eng_compute, ~8% of the thread).
- RPC admission waits for the validator thread (txgen keeps 500 requests
  in flight), so every busy millisecond of build or commit is lost
  intake: in a cold run ~11k of ~60k sent transactions expired
  (expiring nonces) before a block took them.

Measured (dev-georgios, 
[stdout cut after its first 131072 bytes: the command printed 169559 bytes in all, stdout and stderr together, and /tmp/nanocode/local/tasks/btj8l7n4x.output holds them]

## Rust replay verify, first run: Rust tempo accepted every block of a 150k xe chain (2026-11-30)

N=1, a verifier measurement, not a tx/s row. One m4-metal-large (FRA, server sv_XDO7NYJGD5Pgw, EPYC 9254; xe_box.sh gate
4,060 MHz all-core on CPUs 0-7 before and after), main 3dea43ab (after da80e1c2, which made Rust's replay verify's
default). scripts/bench-box/setup.sh, `sudo -E bash scripts/engine/xe_box.sh setup`, `FULL_R3=1 STATE_FILES=xe xe_box.sh
pack`, then `xe_box.sh run` with MEM_CAP=24G and the xe scoreboard's env (TL_XE=3 TL_XE_SRC=1 TL_FULL_R3=1 TL_PAR=0
TL_WARM_BUILD=0 TL_XE_ACCTS=262144 TL_RPCW=8 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000), bloat1gf, 150k offered.

| | blocks | result | wall |
|---|---|---|---|
| the run | finalized 324 (222 in the cold phase), 6,654,383 txs, up to 31,890 a block | tx/s 106,229 cold, block p50/p99 288/428 ms, no OOM | 60 s phase |
| Rust's replay (tempo-reth 1.19.0, 697ea978, stage100's release) | rust_blocks 324 = verify_n 324 | rust_import_ok=1, all_ok, Rust's block 324 hash = the run's finalized 13d3b46b...; no first_bad | rust_wall_s 1,391 |
| tempolang's full validator (mpt_mem against the producer's r3) | 324 | import_ok=1, all_ok | 119 s |

- `xe_box.sh show` printed tps=106228.8 (no label): the first row Rust tempo verified.
- Block 1 links to block 0 over the init alloc (rust_replay.sh's block0=merged), not to the devnet genesis's own header
  (0x93e22e3c...): the merged-genesis path is the one a real xe chain takes.
- Rust's wall: about 84 s importing bloat1gf into its base datadir (once per binary) and regenesis, 54 s for block 1
  (the first pipeline run indexes the dump's history), then about 4 s a full block, one pipeline run each: about 12x
  the tempolang validator's replay. RR_CHUNK would cut it at the cost of per-block state roots.
- What the run exposed: `xe_box.sh setup` (root) left $SD root's after stage100 formats /data, so `xe_box.sh pack` as
  the box user could not write its bundle. setup now hands $SD back to the sudo user, and pack refuses an unwritable
  directory up front (tests/harness/guards.sh pack_owner).

<!-- end: docs/REAL_STATE.md; add new rows and sections above this line -->
