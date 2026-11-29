# Real-state benchmark

(Nov 28 2026: datadir v1 (Store Format 2: store/kv.tl, trie_db.tl, eng.tl, eng_layers.tl, filedisk.tl, warm.tl), the STATE_FILES=disk node over it (node/state_disk.tl, node/store_load.tl) and their drivers and tests were deleted; datadir v2 (STATE_FILES=disk2) and disk3 replaced them. What this document says about them is history.)

tempolang against Rust tempo (reth v1.19.0, `Tempo Version: 1.19.0`) on bloated
state: the same dump imported by both, then node startup and sustained txgen
load on one lone validator each.

## xe TL_XE=3: the pipeline's hot segment on the kernel, builder bench (2026-11-29)

m4-metal-large (EPYC 9254), performance governor, 4.04 GHz all-core on CPUs 0-7 (before and after), main 7994e09, scripts/node-build/bench.sh XE_PIPE=1 (the STATE_FILES=xe pipeline's propose path), TXG=1 ACCOUNTS=1000 PER=48 FEED=4000 VALID=25, TASKSET=4 (one core), 48,000 transfers, three arms interleaved, N=3:

| arm | builder tx/s (RESULT tx_per_s) | exec tx/s (exec_tx_s) | per hot tx |
|---|---|---|---|
| TL_XE unset (the seam: build-mode imp_execute, senders recovered inside it) | 24,475 / 24,369 / 24,501 | 27,478 / 27,320 / 27,457 | |
| TL_XE=1 (X-M1: gather -> kernel -> write-back inside imp_execute) | 27,037 / 26,888 / 27,125 | 30,716 / 30,429 / 30,778 | gather 0.83, kernel 0.17, write-back 0.21 us |
| **TL_XE=3** (hot segment on the kernel over persistent arenas, one write per key) | **74,792 / 74,780 / 74,577** | **111,179 / 111,690 / 110,027** | records 8.0 us (sender recovery: the builder's v0 records carry no sender), kernel + keys 0.30, emit 0.62 (receipts 0.21) |

Chains are identical to TL_XE unset on every input of tests/node/xe_x3. With admission filling XR's sender, replay hash, seen key, account indexes and token columns (ADMIT), the 8.0 us/tx of record completion leaves L and its exec window is ~0.9 us/tx.

## xe X-M1: the serial kernel inside the offline builder (2026-11-29)

m4-metal-large (EPYC 9254), performance governor, ~4.06 GHz all-core on CPUs 0-7, main 6bab3e5, scripts/engine/xe_m1_bench.sh (A_CPU=4, N=3 interleaved, ACCOUNTS=1000 PER=48 FEED=4000 VALID=25, 48,000 transfers in 4,000-tx blocks), exec window = imp_execute less the state and receipts roots, microsecond timer. Chains with TL_XE=1 and unset are cmp-identical (tests/node/xe_m1), and the shadow mode agrees on all 48,000 transactions.

| input | today's serial path (fast lanes) | xe (TL_XE=1) | xe: gather / kernel / write-back |
|---|---|---|---|
| TXG=1 (txgen tip20 preset) | 5.343 us/tx (5.333-5.351) | **1.639 us/tx (1.638-1.645)**, 3.26x | 0.681 / 0.171 / 0.201 us/tx |
| MIX "0 0 0 0 1" (expiring) | 5.157 (5.145-5.557) | **1.616 (1.612-1.618)**, 3.19x | 0.665 / 0.169 / 0.198 |

Instructions (deterministic, development machine): TXG 64,882 -> 21,455 per tx (gather 6,262, kernel 1,371, write-back 3,557, the import's own ~10.3k). The rest of the 1.64 us is the import's loop, receipts and their trie puts. Analysis: docs/EXEC_ENGINE.md section 1; design: docs/engine/xe_m1.md.

## xe X-M0: microbenchmarks for the in-memory execution engine (2026-11-28)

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

### public-mix on the bench box, Rust vs disk3 (2026-11-28)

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

Measured (dev-georgios, 10 GiB dump, CPUS=0-7, MEM_CAP=24G, COLD=1,
TL_DATADIR_V1=1, N=3 per arm, arms interleaved in one session with the
order rotated per round; medians [min-max]):

| Arm | Cold tx/s | Warm tx/s | Cold block p50 / p99 | Warm p99 | Load avg at start |
|---|---|---|---|---|---|
| main 95e989cd | 600 [521-612] | 700 [622-720] | 551 / 1,192 ms | 1,120 ms | 2.2, 2.3, 6.4 |
| pool only | 569 [562-750] | 847 [832-857] | 501 / 1,906 ms | 1,985 ms | 8.6, 9.4, 7.2 |
| root reuse only | 493 [471-660] | 758 [710-790] | 537 / 1,114 ms | 984 ms | 9.8, 9.1, 7.3 |
| **both (this change)** | **783 [619-823]** | **892 [869-926]** | 486 / 1,674 ms | 1,713 ms | 10.3, 9.4, 4.4 |

- Both vs main, paired by round: cold +98 / +182 / +211 tx/s (mean +164,
  95% interval [18, 310]), warm +270 / +206 / +169 (mean +215, [88, 342]).
  Against the 2026-11-21 baseline (615 / 720): cold +27%, warm +24%.
  Rust tempo's 2,246 cold is still 2.9x away.
- Blocks with transactions (P and F lines, medians over the runs): main
  ~900 transactions, execution 144-156 ms, root 110-117 ms, commit 600-794
  ms, cadence wait ~540 ms; both: ~530 transactions, execution 75-81 ms,
  root 56-61 ms, commit 118-177 ms, wait ~410 ms. The commit falls 4x and
  blocks come every cadence instead of one full block in three.
- p99 block time rises (cold 1,192 -> 1,674 ms): a checkpoint now writes
  up to 262,144 dirty pages at once, every few blocks, instead of a
  smaller one every block.
- Import and datadir are unchanged (this change is the node's read and
  commit path only): one import this session took 832 s and left a
  33.9 GB datadir (main).
- Disk read per transaction is not comparable this session: md3 was
  shared with other jobs reading up to 3.5 GB/s (100% busy), and
  load.sh counts the whole device (medians: main 58.5 KB cold, both
  42.9 KB; minima 51.8 / 41.0 KB).
- In-memory numbers: `state_disk.tl` is linked only into STATE_FILES=disk
  builds; the STATE_FILES=full validator and follower built with and
  without this change are byte-identical (sha256), so landed tx/s and
  replay Mgas/s cannot move.
- Correctness: a check build that recomputed the root next to every reuse
  matched all 408 reused commits of a full cold + warm run;
  tests/node/state_disk/run.sh (disk vs full, restart) passes.

txgen needs `UV_OFFLINE=1` on dev-georgios now: its spec reader resolves yq's
dependencies through uv, and the newest argcomplete is blocked by the
package policy (the load then fails with txgen exit 1).

Next (ranked): intake, since admission waits for the validator thread
(answer or admit RPC requests while a build or commit runs, so fewer
transactions expire); the commit off the critical path (a forked writer,
or the checkpoint's writes and fsyncs overlapped with the next block);
fewer Preimages puts (a stored record already has its preimage); the
build's root (~60 ms per block, trie paths cached across blocks).

## No Preimages put for a record already stored (2026-11-22)

Change: `store/eng.tl`'s eng_stage_recs puts the Preimages entry
(keccak(x) -> x) of an account only when it was not stored before the
batch (A_WAS 0), and of a slot only when its table-2 entry was not in the
view the batch stages over. A preimage is written with every record and
never deleted, so a stored record already has it: the skipped puts wrote
the same bytes and dirtied a random Preimages leaf each (about 3 of the 5
slots a TIP-20 transfer writes are balances that already exist). eng_dst's
canary 8 (a new slot of a stored account left without its preimage) shows
the DST catches a missing one: slot iteration reads raw keys from
Preimages, as `db state` does.

Measured on main add25d71 vs this change (dev-georgios, same method, N=5
per arm interleaved, order rotated; the node's own bytes from
/proc/<pid>/io, sampled every 2 s, over each phase):

| Arm | Cold tx/s | Warm tx/s | Cold p50 / p99 | Node read/tx cold / warm | Node write/tx cold / warm |
|---|---|---|---|---|---|
| main add25d71 | 698 [438-735] | 843 [583-882] | 498 / 3,238 ms | 26.4-38.4 / 7.5-9.7 KB | 68-85 / 63-83 KB |
| **this change** | **791 [510-807]** | **857 [823-906]** | 484 / 2,767 ms | 20.3-28.9 / 3.9-4.7 KB | 65-70 / 63-74 KB |

- Cold, paired by round: +73 / +72 / +75 / +272 / +81 tx/s (mean +115, 95%
  interval [5, 224]). Warm: +7 / +281 / +61 / -20 / -26 (interval
  includes zero: no warm claim).
- Warm reads per transaction halve (7.5-9.7 -> 3.9-4.7 KB), as the
  read-path study predicted for the Nonce precompile's random Preimages
  leaves.
- Host load averages at run start were 2.5-49 (other jobs; md3 shared):
  main 9.0, 9.0, 39.8, 49.0, 9.6; this change 2.5, 8.1, 10.7, 9.4, 10.1.
  p99 this session is ~3 s for both arms, against 1.7 s for main in the
  quieter session above: p99 tracks the host as much as the node.
- Import is unchanged (the bulk loader does not stage records); the
  STATE_FILES=full validator and follower do not link eng.tl.

## Intake: 6 front workers, retry cut, smaller checkpoints (2026-11-22)

Change (disk store only, except the retry gate):

- `node/val_rpc.tl`: TL_RPCW's default is 6 over a disk store (VR_FR_KD;
  2 otherwise, unchanged). A front worker holds one request until the
  validator's thread admits its calls between network polls, so k bounds
  what one poll admits; over a disk store the thread is busy longer per
  block, and with 2 workers RPC answers took about one block cycle (txgen
  keeps 500 requests in flight: ~76k sent per cold phase, ~850 answered/s).
- `node/propose.tl` (pr_retry_fits): after a build struck a transaction,
  pr_end selected again and re-executed the whole block under the same
  deadline, which had usually passed, so imp_execute ran one transaction
  and cut the rest: a 1-transaction block after 200-800 ms of execution.
  It now re-executes only when the last execution's time still fits before
  the deadline, else seals the block it built. With 6 workers the bigger
  backlog struck more transactions: 58-74 retries and 29-90 near-empty
  slow blocks (t <= 10, x >= 100 ms; 8-33 s of a run) per run, against
  4-37 retries and 13-24 such blocks (2.6-4.3 s) with the gate.
- `node/state_disk.tl` + `store/eng.tl` (eng_config_dirty): the node's kv
  dirty-page budget is 131,072 pages, a quarter of its 2 GiB pool (kv's
  default, half the pool, is kept for the import). Bigger blocks made the
  checkpoints that drive p99 bigger (6 workers alone: cold p99 +443 ms).
- `store/trie_db.tl`: TD_ICAP 262,144 -> 2,097,152 root items and TD_UCAP
  64 -> 256 MiB (virtual until used): a ~2,900-transfer block (2n new Nonce
  precompile slots in one trie, ~100 items per transfer) halted the node
  with exit 94. Blocks past ~20,000 such transfers would still halt it (a
  gap: the cap is not derived from the block gas limit).

Measured (same method: dev-georgios, 10 GiB dump, CPUS=0-7, MEM_CAP=24G,
COLD=1, TL_DATADIR_V1=1, arms interleaved, order rotated, N=5 per arm;
base = main af17abdb with the trie caps, which change nothing at 2
workers). Session s9 (load average at start: base 7.4, 7.4, 5.7, 5.0, 1.7;
6 workers + gate 2.6, 6.8, 6.6, 3.3, 6.0; this change 5.8, 2.3, 6.5, 6.7, 5.0):

| Arm | Cold tx/s | Warm tx/s | Cold p50 / p99 | Warm p99 | Node read/tx cold / warm | Node write/tx cold |
|---|---|---|---|---|---|---|
| base | 807 [792-816] | 861 [857-921] | 491 / 2,678 ms | 2,591 ms | 20.6 / 3.9 KB | 68.0 KB |
| 6 workers + retry gate | 1,167 [1,149-1,186] | 872 [852-901] | 469 / 3,223 ms | 2,770 ms | 15.8 / 3.8 KB | 60.5 KB |
| **this change** (+ dirty budget) | **1,095 [1,064-1,157]** | **940 [875-960]** | 469 / 2,548 ms | 2,475 ms | 16.6 / 3.8 KB | 75.1 KB |

- This change vs base, paired by round: cold +275 / +303 / +319 / +248 /
  +347 (mean +299, 95% interval [251, 346]); warm +43 [-39, 124] (no
  claim); cold p99 -223 [-545, 100], warm p99 -160 [-494, 174] (no
  regression). Against the 2026-11-21 baseline (615 / 720): cold +78%,
  warm +31%; Rust tempo's 2,246 cold is 2.1x away.
- 6 workers + gate without the budget: cold +361 [334, 388] but cold p99
  +443 [142, 743]: not landed. The budget costs it 63 cold tx/s [3, 122]
  and buys cold p99 -665 ms [-808, -523].
- Node writes per cold transaction rise about 10% (68.0 -> 75.1 KB: smaller
  checkpoints rewrite the tree's upper pages more often); reads per
  transaction fall 19% (bigger blocks share pages).
- Earlier sessions, same arms (s5, s6, s8): 6 workers alone cold +325 /
  +372 / +264 tx/s but warm -118 / -86 / -32 (s6: [-133, -39]); the
  warm loss was the retry cut (above): 6 workers + gate vs 6 workers in
  s8 warm +65 [-19, 150]. A 65,536-page budget (s6) cut cold p99 by 1.2 s
  but cost 222 cold tx/s.
- Blocks (P/F lines, medians, cold): base ~430-500 transactions, execution
  73-76 ms, root 55 ms, F-P ~100 ms; this change ~300-370 at p50 and
  ~600 mean (bimodal), execution 132-141 ms, root 86-96 ms, F-P 167-193
  ms. The deadline now cuts transactions out of blocks (cut 600-2,000 per
  run): execution, the root and cold reads are the limit, not intake.
- Confirmation of the built-in default (session s10, this change's exact
  build without any TL_RPCW in the environment vs base, N=5): cold 799 [793-803] -> 1,097 [1,040-1,118]
  tx/s, +291 [255, 327]; warm 872 [802-878] -> 929 [898-961], +68 [4,
  133]; cold p99 2,736 -> 2,740 ms (paired -118 [-269, 34]), warm p99
  -46 [-480, 388]; node reads per cold transaction -4.1 KB [-4.5, -3.7],
  writes +6.3 KB [4.9, 7.7]. Load averages at start: base 1.8, 1.9, 6.9,
  6.8, 5.8; this change 5.5, 7.4, 9.4, 1.9, 2.5.
- In-memory numbers: state_disk.tl, eng.tl and trie_db.tl link only into
  STATE_FILES=disk builds. val_rpc.tl's default stays 2 there (st_fetch
  0). pr_retry_fits changes the full validator only when a re-execution
  after a struck transaction would not fit before the build deadline
  (those blocks were cut to one transaction); not measured on the box.
- Import and datadir unchanged: the import keeps kv's default budget
  (eng_config_dirty is set only by state_disk.tl), and nothing here
  touches the bulk loader.

Next (ranked): cold reads in the build (execution 0.4 ms per transaction
cold, page-at-a-time preads; TL_PAR building is off on the validator by
default, untested here); the commit and checkpoints off the critical path
(F-P mean 330-430 ms, p99 still 2.5 s); the build root (86-96 ms); RPC
admission still on the validator thread (the split mempool process is
off over a disk store because a forked view of the store goes stale).

## Root overlay ranges, abort-clean commit lists, growable trie buffers (2026-11-22)

Where the time went first (main f23dbfe7, one profiled cold run: perf at
499 Hz on cores 0-7 for 60 s, the validator's main thread only, symbols
from tlc build0 syms):

- The validator thread was on CPU 78% of the window and waiting 22%, most
  of that in fdatasync (the per-commit log syncs and the checkpoints'
  syncs: 467 calls, 12.8 s). Shares of its on-CPU samples:
  td_trie_root 30% (the build's root 25.8%, the commit computing it again
  4.4%), kv_commit 26.6% (applying the batch to the tree 14.8%, the
  checkpoint 11.0%, of which fdatasync's own writeback 6.8%), RPC admission
  15% (pl_exec 11.2%; a 0x76 transaction's sender is recovered on this
  thread, 2.3%), the build's execution without its root about 9%, and the
  kernel side of 139k page preads 10.9%.
- Inside the root, 8% of the thread went to searching the overlay:
  td_region asked td_changed (a binary search over the whole overlay with
  prefix compares) for each of the 16 children of every changed branch.
- The commit staged and rooted every block a second time: RPC admission
  executes each transaction in a block it aborts (node/rpc_pool.tl
  pl_exec), and every record it wrote stayed on state_disk.tl's commit
  lists, so sdk_final's lists no longer matched the ones the build rooted
  (no root reuse) and the next root walked those unchanged records' paths.

Change:

- store/trie_db.tl: td_region and td_emit_leaves take the overlay range
  [olo, ohi) of the keys under the prefix; a branch splits it among its
  children by scanning nibble plen (the range is sorted), so a child with
  no changed key costs one compare instead of a binary search.
- node/state_disk.tl: an aborted block leaves the commit lists as they
  were when it began. The block's first listing marks the lists' lengths
  (sdk_mark, while state.tl's st_in_block is 1); st_persist_abort drops
  every record listed after the mark (its value is the store's: it was not
  listed, so not written since the last commit, and the abort's revert put
  it back), destroys included. The root reuse then holds after admission.
- store/trie_db.tl: the root's item stream and its node puts and deletes
  grow (mremap, doubling, in high-water blocks) instead of halting at
  TD_ICAP / TD_UCAP (exit 94 / 95). A block's root is now bounded only by
  what bounds its writes: the block gas limit and store/eng.tl's staged
  batch caps (exit 9 before any root). tests/store/trie_db_dst.sh roots
  300,000 new keys in one trie (past both initial buffers, 262,144 items
  and 8 MiB of puts) and checks the root against the bulk import's
  streaming builder (td_sb_*); a fixed cap halted there.

Measured (dev-georgios, 10 GiB dump, CPUS=0-7, MEM_CAP=24G, COLD=1,
TL_DATADIR_V1=1, N=5 per arm interleaved in one session with the order
rotated per round; base = main f23dbfe7; the root ranges alone (W1) and
with the abort-clean lists (W1+W2, this change without the buffer fix,
which changes nothing below its old caps; the measured W2 marked the lists
from a begin hook in state.tl, the landed one at the block's first listing:
the same mark)). Session s7a, load averages at
start: base 7.3, 2.8, 5.8, 9.6, 8.5; W1 13.9, 7.2, 2.9, 6.2, 1.8; W1+W2
2.0, 6.0, 6.6, 3.9, 3.9:

| Arm | Cold tx/s | Warm tx/s | Cold p50 / p99 | Node read/tx cold | Node write/tx cold | Included, cold + warm |
|---|---|---|---|---|---|---|
| base f23dbfe7 | 1,101 [1,046-1,129] | 928 [896-930] | 468 / 2,514 ms | 16.4 KB | 73.8 KB | 185.9k-187.4k |
| W1 root ranges | 1,139 [1,114-1,193] | 883 [858-910] | 477 / 2,443 ms | 16.0 KB | 75.5 KB | 187.4k-187.9k |
| **W1+W2 (this change)** | **1,173 [1,106-1,207]** | 858 [807-912] | 467 / 2,510 ms | 15.6 KB | 74.4 KB | 187.5k-188.2k |

- This change vs base, paired by round: cold +91 / +86 / +11 / +106 / +60
  tx/s (mean +71, 95% interval [24, 117]); cold p99 -43 ms [-360, 274],
  warm p99 -5 ms [-314, 304]; node reads per cold transaction -734 B
  [-1,141, -326]. W1 alone +53 [-25, 131], W2 over W1 +18 [-63, 99]:
  neither alone excludes zero.
- Blocks (P/F lines, medians over the 5 runs, cold): transactions per
  block mean 593 -> 645, execution with its root mean 145 -> 133 ms, root
  93 -> 82 ms (p50 89 -> 71), F-P mean 396 -> 383 ms.
- **Warm tx/s is capped by the load's funding, not the node.** Every run
  included 186k-188k transactions over both phases together; the warm
  phase ends with txgen's accounts out of fee token (most of its failures
  are "insufficient funds for gas * price + value: have ~27,000 want
  30,000", -32003): a run that includes more cold leaves less for warm
  (this change: warm -61 [-113, -9] for +1.1k transactions in all). The
  warm figures here and in the sections above compare equally funded
  runs, not warm throughput; a warm comparison needs txgen's accounts
  funded for the whole load.
- In-memory numbers: state_disk.tl links only into STATE_FILES=disk
  builds; full builds link trie_db.tl only for store_load.tl's reads of a
  v1 store at startup (no root is computed there), so their per-block
  path is unchanged.
- Import and datadir unchanged: the bulk import builds its tries with the
  streaming builder (td_sb_*), not td_region, and writes no commit lists.

Next (ranked by the profile): the checkpoint off the critical path (the
thread waits in fdatasync 22% of the time; an overlapped checkpoint needs
the log to keep the commits made while it is in flight, a Store Format
change); kv's batch apply (14.8%: a descent per record, sorted batches
could share them); admission's 0x76 sender recovery in the front workers
(2-4%); page reads at random (fadvise RANDOM, readahead off) and a faster
sd_copy are in session s7b.

## Readahead and page copies: no win (2026-11-23)

Three follow-ups to the profile above, each on top of the root ranges and
abort-clean lists (W2, main 7aac5ec1's node), same method:

- **Page reads at random** (fadvise POSIX_FADV_RANDOM on the datadir after
  eng_open: no readahead around a missed page). One round (session s7b,
  stopped): cold 975 tx/s against W2's 1,166 in the same round, node reads
  per cold transaction 16.5 against 15.7 KB. The default window (md3's
  read_ahead_kb 256) fetches pages that later reads use: a bulk-imported
  tree's leaves and internal pages lie in key order, and a trie's nodes
  under one prefix are adjacent keys. Not pursued.
- **Twice the readahead** (POSIX_FADV_SEQUENTIAL; session s7c, N=5): cold
  -9 tx/s [-118, 100], cold p99 +232 ms [112, 353]: no gain, worse p99.
- **sd_copy four words a step** (filedisk.tl: kv's page and entry copies
  were ~19 instructions a word; session s7c, N=5): cold -38 tx/s
  [-138, 63], cold p99 +281 ms [-118, 680]: no measurable gain (the copy
  is ~6% of the thread but most of it is entry-sized, not page-sized).
- W2 itself in s7c: cold 1,203 [1,115-1,370] tx/s, p50 469 ms, p99 2,260
  ms (load averages at start 6.6, 3.0, 7.1, 5.7, 1.7), in line with s7a's
  1,173.

## Funded warm phase; checkpoint tails off the block path (2026-11-23)

Two changes, measured together against main f04dd52d's node in one
session (s42).

**The load funds each phase on its own** (scripts/storage/load.sh). The
dump gives the first 10,000 accounts of txgen's mnemonic 1,000,000 of each
token, and a TIP-20 transfer pays ~5,230 pathUSD in fees, so 1,000 senders
carry ~191k transactions. Both phases used the same 1,000, so warm ran out
of fee token after ~187k included in all ("insufficient funds", -32003) and
measured what cold had left. Now phase k signs from accounts
[1,000 k, 1,000 (k + 1)): cold keeps bench-e2e.nu's own range (cold
figures stay comparable with every earlier row and with Rust's), warm uses
the same spec with the users pool moved. Each phase reports
funding_failures (txgen's insufficient-funds rejections). In s42 every
cold phase had 0 and every warm phase 9-25 of ~150k (0.01%: random sender
choice exhausts a few accounts at ~150k). Warm figures from here on are not
comparable with the warm figures above (858-940 tx/s): those were
funding-capped.

Two consequences for the goals:

- **Rust's 2,246 cold tx/s is itself the funding cap of this load.** Its
  three cold runs included 203k transactions each (fee ~4,900 per
  transaction there) with 4.2M insufficient-funds rejections, and warm
  then included 18k (the 201 tx/s in the first table): Rust spent its
  1,000 senders' balance in the cold phase. With 1,000 senders no
  implementation can pass ~191k-204k included per phase (~2,100-2,250 tx/s
  over 90 s); beating 2,246 needs both implementations measured with more
  senders (LOAD_ACCOUNTS=2000 gives each phase 2,000 of the 10,000 funded
  accounts), which changes the workload and needs Rust re-measured.
- tempolang's warm phase now runs at ~1,650 tx/s, about 150k included,
  within ~20% of the cap: a warm gain past ~1,900 tx/s will show up as
  funding_failures first.

**Checkpoint durability tails off the block path** (store/kv.tl,
store/filedisk.tl; on for the node through eng_config_defer, which
state_disk.tl sets). A commit over the dirty budget wrote every dirty page,
then waited for fdatasync, the superblock, fdatasync, the gen marker,
fdatasync before returning (the profile above: 22% of the validator
thread waiting, mostly here). The checkpoint now writes its pages and free
list, hands the tail to a syncer process (forked at open, sharing only the
file; it dies with the node, PR_SET_PDEATHSIG) and returns; the next
commit or checkpoint waits for it before writing anything. The device sees
the same writes in the same order, so the format and recovery do not
change (docs/STORAGE.md 3.5). The in-flight checkpoint is a session the
compiler checks (KvCkpt): a KvQuiet token, made only once no checkpoint is
in flight, is what lets a commit write the log, and starting a checkpoint
consumes it (writing the log after kv_ck_begin is error 123, a log write
without one 121, a begun checkpoint never ended 124). kv_dst runs every
odd seed deferred under a small dirty budget and reads the whole store
while a checkpoint is in flight (200 seeds, 22,073 crashes, 0 violations;
a tail that skips the superblock is caught, 92 violations in 40 seeds);
eng_dst runs every even seed deferred; kv_file adds a kill pass with the
syncer process (30 kills, 0 violations).

Measured (dev-georgios, 10 GiB dump, CPUS=0-7, MEM_CAP=24G, COLD=1,
TL_DATADIR_V1=1, both arms with this load.sh, interleaved, order rotated,
N=5 per arm; load averages at start: main 5.7, 7.1, 2.5, 1.6, 4.5; this
change 3.2, 7.2, 9.5, 2.6, 4.8):

| Arm | Cold tx/s | Warm tx/s | Cold p50 / p99 | Warm p99 | Node read/write per cold tx |
|---|---|---|---|---|---|
| main f04dd52d | 1,360 [1,346-1,408] | 1,632 [1,590-1,651] | 474 / 1,843 ms | 1,705 ms | 14.1 / 73.8 KB |
| **this change** | **1,395 [1,370-1,436]** | 1,646 [1,631-1,678] | 464 / 1,133 ms | 905 ms | 13.7 / 73.5 KB |

- Paired by round: cold +10 / +48 / +43 / +28 / +30 tx/s (mean +32, 95%
  interval [14, 50]); cold p99 -659 ms [-856, -462]; warm p99 -730 ms
  [-946, -514]; warm +27 [-10, 64] (no claim).
- Blocks (P/F lines, cold, per run): blocks with transactions 180-189 ->
  200-203; block interval (P-P) mean 485-508 -> 448-458 ms, p99
  1,590-1,843 -> 820-986 ms; F-P p99 1,607-2,247 -> 1,117-1,343 ms. The
  commit that starts a checkpoint no longer stalls the next block; the
  checkpoint's page writes (still on the thread) remain.
- main itself measured 1,360 cold this session against 1,173-1,203 in the
  sessions above (same node; the host was quieter): compare arms within a
  session.
- In-memory numbers: kv.tl, filedisk.tl, eng.tl and state_disk.tl link
  only into STATE_FILES=disk builds; load.sh is the disk benchmark's.
- Import and datadir unchanged: the bulk import never sets
  eng_config_defer (its checkpoints stay synchronous), and the format is
  the same.

Next (ranked): the checkpoint's page writes and the commit itself (F-P
mean ~280 ms: kv's batch apply, a descent per record, and writing up to
131,072 pages on the thread); the build root (~75-80 ms mean); RPC
admission's 0x76 sender recovery on the validator thread; and, before any
cold claim against Rust, a re-baseline of both implementations with more
funded senders.

## Funded re-baseline: Rust tempo is ~25x ahead (2026-11-23)

Rust tempo's 2,246 cold tx/s (first table, and every "N x away" since) was
the load's funding cap, not Rust's speed. This section re-measures both
implementations on a load that neither runs out of.

- **More senders on bloat10g do not un-cap it.** The dump gives 10,000
  signable accounts 1,000,000 pathUSD each (~186 transfers per sender at
  ~5,230 a transfer). With LOAD_ACCOUNTS=5000 (each phase its own 5,000,
  ~930k transfers), Rust included all 932k fundable transfers of the cold
  phase in 97 s (9,627 tx/s, 3.03M insufficient-funds rejections) and all
  929k of the warm one in 41 s (22,524 tx/s): still capped.
- **More senders also change what cold means.** Each sender's balances
  are state the cold phase reads first: with 5,000 senders tempolang did
  611 cold tx/s against 1,053 with 1,000 in the same session (single runs,
  load averages 15.0 and 8.5 at start). Earlier rows all used 1,000.
- **bloat10gf: the same dump, funded.** `scripts/storage/setup.sh` takes
  `BLOAT_BALANCE` (generate-state-bloat `--balance`). bloat10gf is
  bloat10g with every holder's balance 16,777,215 instead of 1,000,000:
  still a 3-byte value, so every stored size is unchanged (the datadirs
  are 27.7 / 33.9 GB, as on bloat10g); the phases keep 1,000 senders each
  (cold first-touches the same accounts as every earlier row); each sender
  now carries ~3,200 transfers, ~3.2M per phase.

```
SIZE_MIB=10240 BLOAT_BALANCE=16777215 sh scripts/storage/setup.sh bloat10gf
TL_FRONT=<bundle> GROUP=g sh scripts/storage/run.sh bloat10gf "import disk startup" reth tempolang
# then per run, arms interleaved and rotated per round (dev-georgios: UV_OFFLINE=1)
DURATION=90 TPS=50000 READY_TIMEOUT=1800 GROUP=g sh scripts/storage/run.sh bloat10gf load reth
DURATION=90 TPS=50000 READY_TIMEOUT=1800 GROUP=g sh scripts/storage/run.sh bloat10gf load tempolang
```
(with the environment of "Commands" above: CPUS=0-7, MEM_CAP=24G, COLD=1,
TL_DATADIR_V1=1, SB_CG_ROOT, the txgen binaries; LOAD_ACCOUNTS default 1000).

Measured (dev-georgios, bloat10gf, CPUS=0-7, MEM_CAP=24G, COLD=1, 1,000
senders per phase, N=3 per implementation interleaved in session s51 with
the order rotated per round; medians [min-max]; load averages at start:
Rust 16.7, 5.8, 3.0; tempolang 6.4, 1.7, 11.1):

| Metric | Rust tempo | tempolang (main f900ca1b) |
|---|---|---|
| **Load, cold: tx/s** | **34,663 [34,637-35,490]** | **1,326 [1,318-1,373]** |
| Load, warm: tx/s | 33,405 [26,908-34,700] | 1,628 [1,621-1,633] |
| Cold block p50 / p99 | 309 / 923 ms | 464 / 1,138 ms |
| Warm block p50 / p99 | 316 / 911 ms | 495 / 1,085 ms |
| Included, cold / warm | 3.15M / 3.05M | 123k / 150k |
| Cold Mgas/s | 1,813 | 69.4 |
| Insufficient-funds rejections, cold / warm | 4,098 [2,310-56,088] / 1 [0-4,547] | 0 / 0 |
| Other rejections, cold / warm | none | 238-575 / 82-245 (`valid_before` too close, connection errors) |
| Node CPU, both phases | 1,278 s | 93 s |
| Peak RSS under load | 0.35 GB | 2.13 GB |
| Device read per cold transaction | 0.47 KB | 18.5 KB (the node's own: 14.0 KB) |
| Import wall time (one run each) | 529 s | 864 s |
| Datadir | 27.7 GB | 33.9 GB |

- **Rust tempo includes 26x tempolang's cold rate**: blocks of ~11,900
  transfers every ~310 ms against ~620 every ~450 ms. Its warm rate is
  its cold one: 3M transfers in a phase amortize the first reads (0.47 KB
  read per transaction).
- **Rust is at the edge of this funding too.** It spends 98-100% of the
  phase's ~3.2M fundable transfers; the 2,310-56,088 insufficient-funds
  rejections (0.07-1.7% of sent) come at the end of the phase, as random
  senders run dry. Its cold figure can be at most a few percent low; an
  exact one needs more fee token per sender (a 4-byte balance changes
  reth's encoded slot sizes, so not here). With 2,000 senders per phase
  instead (6.4M fundable; one run, session s52, load average 13.3 at
  start) Rust included 2.74M cold at 29,170 tx/s and 2.68M warm at 28,660
  with no rejection of any kind: funding does not hold it back, and its
  rate is ~30-35k tx/s either way.
- **The 2,246 of the first table, and every "N x away" since, was the
  funding cap** (203k included in 90 s, then 4.2M rejections): the gap to
  Rust was ~15x larger than it said.
- tempolang on bloat10gf matches bloat10g (cold 1,326 here, 1,360-1,395
  in session s42 on the same code): the balances' values change nothing
  it does. Import and datadir are bloat10g's (same sizes, same code).

## A commit's preimage leaves read ahead, its log flushed on the syncer (2026-11-23)

Where a block's commit went (main, a build that prints each commit's
staging, log write + fdatasync, apply and checkpoint times and its page
loads; bloat10g, 1,000 senders; blocks of more than 3,000 trie-node
records): 250 ms mean = staging 61 (median 19: 22% of these blocks root
their batch again, see Next) + log 28 + apply 121 + checkpoint 41. The
apply loaded 1,287 pages per block from disk, nearly all leaves of
Preimages (table 7): every new slot (one expiring-nonce entry per
transfer) puts `keccak(slot) -> slot` there, a key that lands anywhere in
~170M entries no read of the block touched; the off-CPU trace put 36% of
the validator's cold read waits (73% of warm) in that apply.

Two changes (store/kv.tl, filedisk.tl, eng.tl; node/state_disk.tl):

- **Preimage leaves read ahead.** Before it writes its log, kv_commit
  walks its batch and, for the tables `kv_pf_tables` names, starts each
  record's leaf read (`kv_pf`: the internal nodes load as a get loads
  them, the leaf page gets `posix_fadvise(WILLNEED)`). The node names
  Preimages only (`eng_config_prefetch(128)`): the other tables' leaves
  were read by the block's execution and root. A hint: the store, the
  batch and the log are what they were.
- **The log's flush on the syncer.** The commit's `fdatasync` goes to the
  checkpoint tails' syncer process while the commit applies its batch,
  and `kv_log_wait` waits for it before the commit returns (session
  `KvLog`, docs/STORAGE.md 3.5): acknowledged commits are as durable as
  before, the device sees the same writes in the same order.

Instrumented (bloat10g, single runs): prefetching every table cut the
apply from 121 to 36 ms but the walk itself cost 27 ms; Preimages only,
apply 41 ms and ~13 ms of walk (with the internal pages it loads); with
the flush on the syncer the log step fell from 28 to 2.6 ms and the
commit's median from 175 to 99 ms.

Measured (dev-georgios, bloat10gf, CPUS=0-7, MEM_CAP=24G, COLD=1,
TL_DATADIR_V1=1, N=5 per arm interleaved with Rust in session s51, order
rotated per round; load averages at start: main 6.4, 1.7, 11.1, 6.4, 7.5;
this change 8.0, 9.2, 11.4, 7.6, 8.7):

| Arm | Cold tx/s | Warm tx/s | Cold p50 / p99 | Warm p99 | Node read / write per cold tx |
|---|---|---|---|---|---|
| main f900ca1b | 1,318 [1,307-1,373] | 1,621 [1,323-1,633] | 467 / 1,220 ms | 1,116 ms | 14.1 / 74.6 KB |
| **this change** | **1,532 [1,440-1,581]** | **1,865 [1,754-1,907]** | 440 / 989 ms | 1,039 ms | 12.9 / 74.7 KB |

- Paired by round: cold +205 / +197 / +263 / +130 / +139 tx/s (mean
  +187, 95% interval [119, 254], +14%); warm +302 [208, 395]; cold p99
  -66 ms [-253, 122]; warm p99 -113 ms [-201, -26].
- Blocks (P and F lines, cold, per run): finalization after proposal
  (F-P) p50 150-172 -> 90-104 ms, mean 293-330 -> 232-254 ms; transactions
  per block mean 601-623 -> 677-716; the cadence (P-P mean 445-475 ms)
  is unchanged: the gain is fuller blocks.
- Funding: no insufficient-funds rejection in any run (bloat10gf).
- In-memory numbers: kv.tl, filedisk.tl, eng.tl and state_disk.tl link
  only into STATE_FILES=disk builds; the STATE_FILES=full validator and
  follower built with and without this change are byte-identical
  (sha256), so landed tx/s and replay Mgas/s cannot move.
- Import and datadir unchanged: the bulk import sets neither (its
  commits are synchronous, nothing names a table to prefetch).
- Against the re-baseline above: cold 1,532 is 1/23 of Rust tempo's
  34,663.

Next (ranked by these runs):

- **One block root, not two, when the next block is built first.** 22% of
  the big blocks root their batch twice: when a block's build ends after
  the cadence, the next proposal is built (and stages the lists again,
  eng_abort) before this block's finalization is processed, so sdk_final
  finds its rooted batch gone and recomputes the root, ~160 ms (35 ms a
  block on average). On a network of validators every block is built
  before its parent finalizes, so every commit would. Keep the rooted
  batch of an unfinalized block across the next build (eng's block layers,
  or the staged batch and trie updates kept beside the snapshot).
- **Empty slots in the cadence.** 36% of the cold blocks carry fewer than
  100 transfers (10 on average; this change's instrumented run) while
  ~18% of admitted transfers expire
  in the pool (valid for 10 s): a proposal right after a big block finds
  the arrivals still with the RPC front workers, and selection stops at
  the first one pending (RCW_WAIT_MS). Intake and classification now cap
  the rate more than the commit.
- The checkpoint's page writes (41 ms a big block, ~17,000 pages), and
  the build's root (~80 ms a block).

## Ceiling: the in-memory node on the same load, and where Rust tempo's CPU goes (2026-11-23)

How much of the gap to Rust tempo is the disk store, and how much the
validator loop, intake and load path every tempolang node shares? The
STATE_FILES=full validator (the in-memory node of the harness builds,
docs/PERF.md's ~31.6k landed tx/s) run on the same load as the disk node.

- **It does not fit bloat10gf under the cap.** With a v0 datadir (the dump
  linked, `F <dump>` in the node input: the whole state loaded into the
  node's tables at start) the node was OOM-killed at MEM_CAP=24G while
  loading: RSS 25.4 GB after 9.0 of the dump's 11.1 GB (~2.8 bytes of RSS
  per dump byte, so at least ~31 GB for all of it); dev-georgios has ~32
  GB free beside its other jobs, so no larger cap was safe. The largest
  dataset run is therefore `bloat1gf`: `SIZE_MIB=1024
  BLOAT_BALANCE=16777215 sh scripts/storage/setup.sh bloat1gf` (22.8M
  slots, a 1.46 GB dump, the same funding as bloat10gf), imported by Rust
  tempo, the disk node (v1) and as a v0 datadir.
- **TL_PAR does not enter.** On a lone validator neither node runs blocks
  on TL_PAR workers (`par blocks/rep/run 0/0/0` in both: the validator's
  default workers verify peers' blocks, and builds stay sequential,
  TL_PAR_BUILD 0), so the disk node "at the in-memory node's TL_PAR
  settings" is the disk node as measured. What the in-memory node has
  that the disk node turns off is TL_SPLITVAL (admission in its own
  mempool process; off over a disk store, whose forked view goes stale)
  and in-memory state and tries.

Measured (dev-georgios, bloat1gf, CPUS=0-7, MEM_CAP=24G, COLD=1, 1,000
senders per phase; main 0e85fb91; N=3 per arm, interleaved, order rotated
per round (session s61); medians [min-max]; load averages at start: Rust
12.7, 8.0, 8.5; in-memory 3.3, 12.5, 13.7; disk 7.5, 23.6, 13.6):

| Metric | Rust tempo | tempolang in memory (STATE_FILES=full) | tempolang disk (STATE_FILES=disk) |
|---|---|---|---|
| **Load, cold: tx/s** | **30,678 [29,587-31,276]** | **16,927 [13,788-19,328]** | **1,659 [1,334-1,665]** |
| Load, warm: tx/s | 30,514 [30,503-30,560] | not measured (below) | 1,985 [1,702-1,995] |
| Cold block p50 / p99 | 315 / 1,046 ms | 380 / 574 ms | 437 / 1,153 ms |
| Node CPU, both phases | 1,229 s | 267 s (warm phase hung) | 109 s |
| Transactions per block, cold (mean) | ~11,200 | ~6,450 | ~760 (37% of blocks under 100, both phases) |
| Build per transaction (P lines: execution + roots + seal) | - | 36 us (root 9) | 147 us (root 89) |

- **The disk store is 10x, the shared path 1.8x.** On the same 1 GiB state
  and the same loop the in-memory node includes 10.2x the disk node's
  cold rate, and Rust tempo 1.8x the in-memory node's. The disk node is
  as slow at 1 GiB as at 10 GiB (1,659 here, 1,532 on bloat10gf): the
  state's size is not what limits it.
- The in-memory node is cap-bound: its blocks hold what the 300 ms build
  deadline fits (selection cap c = transactions t), ~6,800 at 36 us each.
  It is sensitive to the host's load (13,788 at load 13.7, 19,328 at 3.3).
  After the cold phase its RPC stopped answering (blocks empty, txgen's
  sender waiting on its requests) with the cgroup's OOM flag set: the
  validator's tables, the mempool process's copy and the RPC's block ring
  pass 24 GB in the warm phase, so warm is not a number here.
- **The disk node's validator thread is saturated**, not idle. A
  main-thread profile on bloat10gf (perf, 60 s of the cold phase, host
  load 15-28 at the time; the thread on CPU 95% of the window): the build 46% (state root 31: the
  trie walk td_region 22.5, of it kv lookups of trie nodes 10.4 and kv
  seeks 6.4; execution 11.5), finalization 26% (kv_commit 16.7: applying
  the batch 7.3, checkpoint pages 5.7; the second root of a block built
  before its parent finalized 5.5), RPC admission 15% (pl_exec of every
  arriving transaction 11.2, of it the expiring-nonce slot reads ~5),
  the rest 13%. That is ~640 us of the thread per included transfer: the
  node's 93-109 s of CPU is one saturated thread plus mostly idle
  workers. Its near-empty blocks after big ones follow from that thread
  having had no time to admit, not from the selection stopping at a job
  still with a recovery worker (17-27 such stops in a whole run of ~460
  blocks).
- **Front workers, single runs**: TL_RPCW=16 (rfr_start's cap) cold
  1,567, warm 1,985, as main; 48 workers (the cap raised to RWP_MAX)
  1,776 / 2,131, above every main run of the day (1,320-1,541 cold). One
  run each: a lead, not a claim (Next below).

Where Rust tempo's CPU goes (bloat10gf, one run, cold 28,172 / warm
28,390 tx/s; per-thread CPU from /proc/<pid>/task over both phases, 366
s, 1,193 s of CPU, 3.3 cores on average; thread names with digits
folded):

| Threads | CPU s | Share | What |
|---|---|---|---|
| tokio-rt (20) | 419 | 35.1% | the async runtime: the RPC and the transaction pool's validation |
| rayon (8) | 193 | 16.2% | the parallel work pool |
| prewarm (8) | 116 | 9.7% | the block's transactions executed ahead to load their state |
| storage (16) + proof-strg (32) + proof-acct (32) | 186 | 15.6% | the state root's storage and account proof workers |
| payload-builder | 59 | 5.0% | building the block (sequential execution) |
| persistence | 54 | 4.5% | writing finalized blocks to the database, off the block path |
| mdbx-rs-txn-mgr, builder-roots, sparse-trie, state-ovly (4), txpool maintenance, engine, trie-hashing | 113 | 9.5% | the rest of the block path |

- Rust's serial chain (payload builder, engine, sparse trie, builder
  roots: ~105 s) is a tenth of its CPU. Intake runs on 20 threads, state
  is loaded by 8 prewarm threads while the block executes, the storage
  roots run on ~80 proof and storage workers, and persistence has its
  own thread: what tempolang's disk node does on one thread, in order.

### A write-through cache of trie nodes: no cold win (not landed)

The root's kv lookups of trie nodes (10.4% of the thread above) read the
same upper nodes of the same tries every block. A direct-mapped cache in
front of tdb_get for tables 3 and 4 (eng_layers.tl, checked code: an entry
holds what kv holds for its key; the trie-node puts and deletes eng_commit0
stages land in it as staged under the batch's tag and count once the kv
commit is in, fills wait while a batch is staged, and every open, close,
reopen, layer commit and import empties it; on in state_disk.tl only). An
invalidate-only first version gained nothing (a commit rewrites every node
on a changed path, so invalidation emptied exactly what the next root
reads); written through, 54% of lookups hit with 65,536 entries and 73.5%
with 262,144 (instrumented single runs). eng_dst passes with the cache on
odd seeds and catches its canary (a staged write that leaves the entry as
it was); the node's gates passed (1,100/0, state_disk, trie_db_dst,
kv_file).

Measured (dev-georgios, bloat10gf, same method as above; T = main
0e85fb91, C = the cache; medians [min-max]):

| Session | Arm | Cold tx/s | Warm tx/s | Cold / warm p99 |
|---|---|---|---|---|
| s64 (65,536 entries, N=5; load 4.3-14.7) | T | 1,417 [1,320-1,531] | 1,809 [1,754-1,870] | - |
| | C | 1,468 [1,445-1,481] | 1,802 [1,772-1,838] | - |
| s65 (262,144 entries, N=6; load 2.9-9.7) | T | 1,480 [1,446-1,541] | 1,786 [1,749-1,841] | 1,187 / 1,130 ms |
| | C | 1,491 [1,396-1,533] | 1,851 [1,747-1,906] | 1,137 / 1,111 ms |

- Paired by round: s64 cold +45 [-40, 129]; s65 cold -1 [-56, 54], warm
  +54 [-4, 113]. No cold claim, so it is not landed (the patch is kept
  with the climb's notes on dev-georgios, ~/rsb/climb/l6-ncache.patch).
- Why cold does not move: in the cold phase the thread's page reads are
  first touches (sd_pread 9.8% of the thread cold, 3.2% warm), which a
  cache of committed nodes cannot save; warm, where the nodes repeat, is
  where it gains.

Next (ranked by the profiles above):

- **Preimages under their account.** Every new slot (two expiring-nonce
  entries per transfer) puts keccak(slot) -> slot into Preimages, keyed by
  the slot's hash alone: a random leaf of ~170M entries per put, read on
  the commit's path (lead 5's prefetch only overlaps it). Rust tempo's
  slots sit under their account (0.47 KB read per cold transaction against
  18.5). Keying table 7 like table 2 (keccak(address) | keccak(slot)), or
  the raw slot beside the value in table 2, makes those puts land on the
  account's few hot pages; a datadir format change and a re-import.
- **Intake past 16 front workers.** rfr_start caps TL_RPCW at 16; with the
  cap at RWP_MAX and 48 workers one run did cold 1,776 / warm 2,131 (16
  workers: 1,567 / 1,985). rpc_workers.tl is shared with the in-memory
  node, so it needs a box A/B (bench-box/ab.sh); the member's box quota
  was full today.
- The root over the disk store (31%): a trie kept in memory across blocks,
  of which the cache above is the first piece, or storage roots in
  parallel workers; admission off the validator thread (15%: the split
  mempool over the store, through eng's block layers so a forked view is
  not stale); the commit's apply and checkpoint off the block path (17%);
  one root per block (5.5%).
- The in-memory node's warm phase at 24 GB (above): its RPC stops answering
  once the process tree passes the cap.

## io_uring batched page reads: microbenchmark (2026-11-23)

store/uring.tl (docs/DISK_NODE.md 3.3): random 4 KiB-aligned reads of the
bloat10gf dump (`~/rsb/sd/bloat10gf/state_bloat.bin`, 11.1 GB, read-only)
from one process, by pread one at a time against the ring at QD 1, 16, 64
and 256. This measures the read primitive, not the node: nothing in the
node calls it yet.

- dev-georgios, kernel 6.8.0-149, md3 (RAID1 of two Samsung PM9A3 960 GB,
  read_ahead_kb 256). `CPUS=0-7`. Each arm in a fresh delegated cgroup with
  memory.max 2 GiB, so the page cache the run may hold is a fifth of the
  file (the method's 24G would cache the whole dump), and `COLD=1`
  (drop_caches and fadvise DONTNEED of the file before each arm). 400,128
  reads per arm (batches of 256; every arm of a round reads the same
  offsets), N=3 rounds, arms rotated, serialized under
  `flock ~/rsb/heavy.lock`. Load averages (1 min) at the start of the arms:
  6.6, 4.8, 3.2, 3.2, 3.0 (round 1), 3.0, 2.1, 2.1, 1.9, 1.9 (round 2),
  1.9, 1.9, 1.9, 1.9, 1.9 (round 3).

```
flock ~/rsb/heavy.lock sh scripts/storage/uring_bench.sh ~/rsb/sd/bloat10gf/state_bloat.bin
# N=3 ITEMS=400000 CAP=2147483648 CPUS=0-7; each arm runs
# uring_test 4 FILE 400000 <qd> <0 pread | 1 ring> <seed>
```

| Arm | Reads/s, median [min-max] | vs pread |
|---|---|---|
| pread, one at a time | 15,894 [15,878-16,166] | 1.00x |
| ring, QD 1 | 16,075 [15,954-16,079] | 1.01x |
| ring, QD 16 | 197,852 [197,510-199,157] | 12.4x |
| ring, QD 64 | 302,713 [298,934-304,391] | 19.0x |
| ring, QD 256 | 348,157 [347,655-349,569] | 21.9x |

- At QD 1 the ring costs nothing over pread (~62 µs per read either way):
  the gain is queue depth alone. QD 64 reads 19x as fast from one process;
  QD 256 adds 15% more. mojempo exp-uring's 413-520k at QD 64 were on its
  own hardware and a 400 GB file.
- The cgroup's io.stat counted 3.09 GB read per arm for the 1.64 GB asked
  (1.88x, every arm alike). That is double counting, not readahead: the
  script sums io.stat over every device, and a read is charged on md3 and
  again on the RAID1 member NVMe device that serves it. One ring arm at QD
  64 with io.stat printed per device (`~/rsb/uring/iostat.sh`, 51,200
  reads, the same cgroup and COLD=1, load average 12.0 from other work, so
  its rate is not a result) counted md3 (9:3) 207,912,960 B in 50,742 ios,
  nvme0n1 102,723,584 and nvme3n1 105,189,376, which sum to md3's exactly:
  0.99x of the 209.7 MB asked reached md3, ~4 KiB per io. So the arms above
  read ~0.94x of the asked bytes from the device and the rest from the page
  cache. A second set with POSIX_FADV_RANDOM (next item) counted the same.
  Peak cgroup memory 1.57 GB, under the 2 GiB cap.
- With POSIX_FADV_RANDOM on the file (`ADV=1`, the same command and
  method, N=3; load averages 4.4, 3.4, 2.2, 2.4, 2.4 / 2.4, 1.6, 1.5, 1.5,
  1.5 / 1.3, 1.4, 1.4, 1.4, 2.6): pread 16,108 [16,077-16,184], ring QD 1
  16,074 [15,964-16,118], QD 16 198,631 [198,506-198,834], QD 64 303,629
  [302,357-304,069], QD 256 352,935 [350,185-353,418]: no change, so the
  ring needs no readahead hint.
- What it means for the design (est.): at Rust's ~0.12 cold page per
  transaction and ~11,900 transactions a block, a block's ~1.4k first-touch
  pages take ~4.6 ms of device time as one QD 64 batch, against ~88 ms read
  one at a time on the serial thread.

## M3 roots: batched rehash and root workers, microbenchmark (2026-11-23)

store/v2_root.tl (docs/DISK_NODE.md 4.2): the state root of datadir v2 per
block, timed in one process over the bloat10gf v2 datadir. This measures
v2_root_pending, not the node; the node's load runs come after.

- Datadir: the bloat10gf import that `tempolang@disk2` made on dev-georgios
  (main 709b0e95's tool, `~/rsb/sd/dd/tempolang@disk2-bloat10gf`, 6.9 GB,
  173.8M leaves in five tries with buckets), copied to `~/rsb/m3/b10.v2` and
  opened read-only: each block is staged, rooted and aborted.
- Blocks (store/drivers/v2_root_bench.tl, seed 9, 12 blocks per run): 4,000
  new slots (random raw keys into the five owners with buckets, weighted by
  their leaves: a random holder of a token, or a ring slot) and 666 account
  nonce updates (about a 700-transfer block); and 24,000 slots and 4,000
  accounts. Every arm printed the same 12 roots for each block size (the
  serial v2.tl path, and R = 1, 2, 4, 8 at both commits).
- dev-georgios, `CPUS=0-7` (taskset), each run under
  `flock ~/rsb/heavy.lock`, the file's page cache dropped before each run
  (`dd iflag=nocache count=0`: cold). N=3 rounds, the 10 arms rotated.
  Load averages (1 min) at the start of the 60 runs: 1.8 to 10.0 (other
  agents' non-heavy work).

```
flock ~/rsb/heavy.lock ~/rsb/m3/rb3.sh s1b v2rb.s1 v2rb.s2b
# each arm: taskset -c 0-7 v2_root_bench b10.v2 12 SLOTS SLOTS/6 R 9 REF
```

Median of the runs' median ms per block [min-max of the three]:

| Arm | 4,000 slots | 24,000 slots |
|---|---|---|
| v2.tl serial roots (709b0e95's path) | 596 [595-598] | 3,075 [3,070-3,113] |
| aa43f8df, R=1 | 520 [519-530] | 2,621 [2,593-2,621] |
| aa43f8df, R=2 | 285 [284-286] | 1,405 [1,403-1,407] |
| aa43f8df, R=4 | 165 [165-165] | 816 [815-818] |
| aa43f8df, R=8 | 104 [104-105] | 509 [506-511] |
| 59c24b41, R=1 | 497 [493-497] | 2,515 [2,512-2,535] |
| 59c24b41, R=2 | 265 [264-266] | 1,318 [1,315-1,330] |
| 59c24b41, R=4 | 146 [146-146] | 735 [731-745] |
| 59c24b41, R=8 | 85 [84-88] | 427 [426-435] |

- At R=8, 59c24b41 roots a 4,000-slot block 7.0x as fast as the serial path
  and 1.22x as fast as aa43f8df. The 4,000 dirty slots land in ~4,000
  buckets of ~40 leaves each, so the rebuild hashes ~59 nodes per slot
  (236k keccak256_many messages a block).
- Where the time goes at R=8 with 4,000 slots (the bench's own counters,
  medians over the three runs; worker 0 is the calling process). Worker 0's
  share is 61 ms a block, of which building is 4.4 ms; the rest is cold page
  reads, one pread at a time per worker. Then the parent's serial tail:
  applying results and fixing the levels above the buckets took 30.6 ms at
  aa43f8df and 11.1 ms at 59c24b41 (batched per level with
  keccak256_many), planning the jobs 6.4 ms (page refs from the RAM
  index, staged leaves copied), and v2.tl's account pre-pass about 1 ms.
- Warm (the same bench, arms and blocks, page cache kept: one untimed pass
  at R=8 over the same blocks first; `~/rsb/m3/rb3w.sh w1b v2rb.s1
  v2rb.s2b`, N=3 rotated, load averages 3.0 to 12.9), median ms per block
  [min-max]: serial 222 [222-223] / 1,287 [1,285-1,291]; aa43f8df R=1 142
  [142-159] / 807 [807-808], R=2 94 [93-94] / 494 [492-495], R=4 67
  [66-67] / 338 [336-339], R=8 53 [53-54] / 261 [260-262]; 59c24b41 R=1
  121 [121-133] / 727 [720-739], R=2 73 [73-75] / 411 [408-414], R=4 47
  [47-48] / 255 [254-260], R=8 33 [33-41] / 179 [178-220] (4,000 / 24,000
  slots). Warm, 59c24b41 at R=8 is 6.7x the serial path for 4,000 slots
  and 7.2x for 24,000; every arm printed the same 12 roots per size.
- Cold reads dominate these runs. In the node, a block's dirty buckets are
  mostly on pages its execution just read, so the root sees warm pages; a
  warm series follows. Next steps, from these counters: batched page reads
  in the gather (store/uring.tl, QD 64), decoding only a bucket's key range
  of a page (v2_decode decodes the whole page and checks its checksum a
  second time), planning in the workers, and root-ahead.

## Intake: 32 front workers, the split mempool over the disk store (2026-11-23)

docs/DISK_NODE.md §6.2 (M5, intake and admission). Two questions: how many
front workers the disk node should run now that TL_RPCW may pass 16, and
whether admission (pl_exec of every arriving transaction, 15% of the
validator thread in "Ceiling") can leave the validator thread before v2's
reader epochs exist.

Changes (main 9ba9d28c, 4dddebac, 5b075f3c, 3d7d997a, and the default here):

- `node/rpc_workers.tl`: TL_RPCW's cap is RWP_MAX - 1 (63; the last slot's
  header line is the hold word), and the hold counters sum every worker.
- `node/val_rpc.tl`: TL_RPCW's default over a disk store is 32 (VR_FR_KD;
  was 6). The in-memory node keeps 2.
- `TL_SPLITVAL=1` over a disk store: the split mempool process reads the v1
  store as a forked reader (`eng_reader_on`, `kv_reader_on`; a page the owner
  reused since is caught by its checksum and the read runs again over the
  newest superblock), and hands every account and slot it read to the
  validator ahead of the transaction (`store/warm.tl`, ready-ring type 3).
  Off by default. DISK_NODE.md §6.2.1 has the design and why the values are
  right.

Method: dev-georgios, bloat10gf, `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`,
txgen tip20 at 50,000 tx/s, 90 s cold then warm, `TL_DATADIR_V1=1`; arms
interleaved with the order rotated per round, Rust tempo (697ea978) in the
same session; every run under `flock ~/rsb/heavy.lock` (four other agents
queued on it). Bundle: main b191980d with the first three commits (ad9c6bb4:
the cap raised, the split mempool without warm entries). Arms: W6 (6 front
workers, main's default), W32 (`TL_RPCW=32`), S6 and S32 (`TL_SPLITVAL=1`, 6
or 32 workers, without warm entries), R (Rust). Session in2: N=3 for W6 and
W32, N=2 for S6, S32 and R (their third round was dropped to save the queue
for the next session). Load averages (1 min) at start: W6 6.75, 10.20,
6.81; W32 126.12, 5.72, 6.82 (the first W32 run started under another job's
burst); S6 3.00, 8.37; S32 5.09, 7.78; R 7.79, 4.33. Medians [min-max]:

| Arm | Cold tx/s | Warm tx/s | Cold p50 / p99 | Warm p99 | Read/tx cold | cgroup peak | CPU |
|---|---|---|---|---|---|---|---|
| W6 | 1,548 [1,228-1,560] | 1,871 [1,791-1,879] | 452 / 1,353 ms | 1,080 ms | 15.8 KB | 12.6 GB | 102 s |
| **W32** | **2,011 [1,934-2,105]** | **2,406 [2,369-2,470]** | 431 / 1,321 ms | 1,207 ms | 14.4 KB | 14.4 GB | 163 s |
| S6 | 1,819 [1,805-1,832] | 2,099 [2,095-2,102] | 685 / 1,284 ms | 1,076 ms | 14.0 KB | 18.3 GB | 230 s |
| S32 | 1,835 [1,793-1,877] | 2,039 [2,032-2,046] | 685 / 1,330 ms | 1,149 ms | 13.4 KB | 18.5 GB | 237 s |
| R | 33,729 [33,706-33,751] | 32,883 [32,737-33,030] | 308 / 1,005 ms | 1,003 ms | 0.48 KB | 23.1 GB | 1,269 s |

- **32 front workers.** W32 against W6, paired by round: cold +877 / +451 /
  +386 (mean +571, 95% interval [-90, 1,233]), warm +614 / +490 / +599 (mean
  +568 [399, 736]). Warm is a claim, cold is not at 95% (every pair
  positive; the first W6 run did 1,228, the lowest of the day). It costs
  memory and CPU: cgroup peak +2.0 GB [0.9, 3.1], CPU +61 s [50, 72] per run
  (32 processes waking every 5 ms while their requests wait). A pilot
  session with the cap alone (in1, main f5a3dd96, single runs): W6 1,567 /
  1,845, W32 2,083 / 2,427 and 1,890 / 2,400, 48 workers 1,932 / 2,340
  (cold / warm), so 48 is not better than 32.
- **The split mempool without warm entries loses to W32**: S32 - W32 cold
  -223 [-1,351, 905], warm -349 [-492, -205]; S6 - W32 warm -289 [-564,
  -13]. Admission does leave the validator thread: its `vr_poll` time (the
  stats line's `rpcw` ms) is 18.7-19.9 s per run with 6 workers and
  24.5-25.1 s with 32, against 0.20-0.21 s of `spv_pump` with the split
  (the mempool process is busy 36.5-37.3 s instead). But the build gets
  slower: from the P lines (blocks after the 5th), execution per
  transaction is 134-180 us (W6) and 165-174 (W32) against 216-222 (S6,
  S32), root 89-115 and 101-105 against 120-123, and blocks are fewer and
  bigger (251-256 blocks of ~1,500 transactions against 367-388 of
  730-1,100) with cold p50 685 ms against 431-452. The split also costs
  3.9-4.1 GB more cgroup memory (the mempool process's own tables and kv
  pool). The first guess, that admission had been the build's prewarm (its
  pl_exec put every record the build reads into the validator's tables),
  led to the warm entries (3d7d997a); session in3 below does not support
  it.
- In-memory node: box A/B (scripts/bench-box/ab.sh on m4-metal-small FRA,
  4 validators, 60,000 tx/s offered): b191980d against ad9c6bb4 (cap and
  split, without warm entries): landed N=3 -264 tx/s [-1,723, 1,194] and N=6
  -33 [-381, 316], replay N=3 -9.6 Mgas/s [-101, 82]; against cdc646fe (the
  four commits): landed N=5 +163 [-354, 680], replay N=5 +18 [-3.5, 40.0].
  No regression. The default change touches only the disk node (st_fetch),
  so it was not run on the box separately.
- A check build of the split with warm entries (`SDK_WCK=1`: every entry the
  validator uses is read from the store as well, exit 61 on a difference;
  bloat1gf, 45 s phases, `TL_SPLITVAL=1 TL_RPCW=32`): no difference over
  235,150 entries used (382,158 taken), 0 too new for the view; cold 1,974,
  warm 2,507 tx/s (the check doubles those reads; not a speed number).

## Datadir v2, M1: layout, parallel import and the disk2 node (2026-11-23)

Milestone M1 of docs/DISK_NODE.md (§9.1): datadir v2 (store/v2.tl: FS and
FA pages, a page index in RAM, bucketed tries with summaries above the
bucket depth, synchronous copy-on-write commits), its parallel import
(store/v2_import.tl) and the `STATE_FILES=disk2` validator
(node/state_disk2.tl, v1's binding over v2), on v1's in-order block
pipeline. Bundle: `STATE_FILES=disk2 sh scripts/harness/pack.sh` at main
d4dfb20a (0.1.0-tempolang+d4dfb20ab4d3), before M2's WAL and delta layers
(c91ed8ac), run as `tempolang@disk2` so its datadir is its own
(`$SD/dd/tempolang@disk2-bloat10gf`).

- dev-georgios, kernel 6.8.0-149, the method above: `CPUS=0-7`,
  `MEM_CAP=24G`, `COLD=1`, bloat10gf, txgen `tip20` at 50,000 tx/s offered
  for 90 s cold then warm, 1,000 senders a phase. Every run serialized under
  `flock ~/rsb/heavy.lock` with the other builders' runs. Load rounds
  interleaved with Rust tempo and rotated: round 1 Rust then tempolang,
  round 2 tempolang then Rust, round 3 Rust then tempolang. Load averages
  (1 min) at the start: imports 7.1, 15.0, 4.4; loads Rust 4.8, 6.6, 7.0,
  tempolang 2.0, 2.8, 4.5. Other jobs (nanocode-sim) used the host
  throughout.

```
export SD=~/rsb/sd TL_FRONT_DISK2=<disk2 bundle> TL_DATADIR_V1=1 CPUS=0-7 MEM_CAP=24G COLD=1 \
  SB_CG_ROOT=... TXGEN_TEMPO_BIN=... TXGEN_BENCH_BIN=... UV_OFFLINE=1
flock ~/rsb/heavy.lock sh scripts/storage/run.sh bloat10gf "import disk startup" tempolang@disk2   # x3
flock ~/rsb/heavy.lock env DURATION=90 TPS=50000 READY_TIMEOUT=1800 \
  sh scripts/storage/run.sh bloat10gf load reth            # and tempolang@disk2, x3 each, rotated
```

| Metric | Rust tempo | tempolang v1 disk | **tempolang v2 (M1, d4dfb20a)** |
|---|---|---|---|
| Import wall time | 519 s [506-521] (bloat10g, N=3); 529 s (bloat10gf, one run) | 864 s | **101 s [96.9-104]** |
| Import CPU | 702 s | 783 s | 398 s [398-399] |
| Import peak RSS (the tool's own) | 14.1 GB | 4.26 GB | 1.83 GB |
| Device bytes written by the import | 90.0 GB | 75.8 GB | 25.1 GB [25.1-25.6] (2.26x the dump) |
| **Datadir** | 27.7 GB | 33.9 GB | **6.91 GB** (39.8 B/slot) |
| Startup to ready | 0.265 s | 0.272 s | 3.53 s [3.52-3.54] |
| Startup bytes read | 183 MB | 23 MB | 470 MB |
| **Load, cold: tx/s** | **33,752 [33,647-34,430]** | 1,326 [1,318-1,373] | **424 [401-443]** |
| Load, warm: tx/s | 33,536 [33,064-33,578] | 1,628 [1,621-1,633] | 432 [407-438] |
| Cold block p50 / p99 | 313 / 980 ms | 464 / 1,138 ms | 555 / 1,502 ms |
| Warm block p50 / p99 | 319 / 890 ms | 495 / 1,085 ms | 571 / 1,536 ms |
| Included, cold / warm | 3.1M / 3.1M | 123k / 150k | 41.5k / 41.2k |
| Device read per cold transaction (md3, every process) | 540 B [532-688] | 18.5 KB | 38.4 KB [37.1-66.3] |
| The node's own read per cold / warm transaction | | 14.0 KB / | 26.0 KB / 1.57 KB (round 3, /proc/<pid>/io over the phases' blocks) |
| Node CPU, both phases | 1,300 s | 93 s | 173 s [172-180] |
| Peak RSS under load | 0.35 GB | 2.13 GB | 4.48 GB |
| OOM kills | 0 | 0 | 0 |

tempolang v2's column and Rust's load rows are this session's. Rust's
import, datadir and startup rows are the first table's (bloat10g, whose
stored sizes are bloat10gf's), and v1's column is the funded re-baseline
above (main f900ca1b, same method; its import, datadir and startup the
first table's): neither was rerun here.

- **Import and datadir beat Rust**: 5.1x faster than Rust's import (8.5x
  v1's), with less CPU (398 s against 702) and 28% of Rust's device writes;
  the datadir is a quarter of Rust's (6.91 GB against 27.7). The root is v1's,
  0x992c75...b3f8, over the same 173,772,156 entries. 101 of the 103 s are
  eng_bulk_dump (header walk, the forked workers' hash and spool, their
  sort, pages and bucket summaries, the index); block 0's commit takes
  0.9-2 s. A first import at 709b0e95 took 133.6 s: its block-0 commit
  grew the file one fallocate per page (31.3 s), which d4dfb20a removed.
  The datadir is 39.8 B per slot against the design's ~44 (est.).
- **The load is ~3x slower than v1's and ~80x slower than Rust.** M1's root
  and commit are synchronous, as designed, but this is further below v1
  than "pipeline-bound" suggested. A 20 s perf profile of the cold phase
  (bloat1gf, the same binding; symbols from `tlc build0 syms`,
  scripts/prof.sh) puts **v2_root_pending at 73% of the validator thread**:
  every root rebuilds each dirty bucket from its leaves (v2_build's leaf
  rehash 47%, decoding the bucket's pages in v2_read_leaves 19%), and the
  same state is rooted up to three times per block (at the block's begin,
  st_begin_one's state_root, 13-15%; at the build's end; and again inside
  v2_commit at finality, 23-28%) because the next block's staging drops the
  rooted batch. Reusing an unchanged rooted batch in the binding (tried,
  not landed) changed nothing measurable (bloat1gf 372 / 432 tx/s against
  388 / 385): by then the state differs. That is M2's one root per block and
  M3's batched rehash (keccak256_many), root workers and resident top.
- **A dirty bucket costs its leaf count.** A per-block engine bench (since
  deleted; store/drivers/v2_root_bench.tl times roots now) on a
  hosted Hand (two owners of 1.6M slots, 1,800 slot writes a block): root
  1.1 s with ~390 leaves per bucket (18k page reads, 235k branch hashes)
  against 0.11 s with ~24 (`TL_V2_BUCKET=32`); commit ~0.1 s either way
  (Hand numbers). bloat10gf's token tries have ~40 leaves per bucket (D = 5).
- **Reads:** the node itself read 26.0 KB per cold transaction (round 3),
  above v1's 14.0: every root reads each dirty bucket's pages again through
  pread, and v2 keeps no page cache of its own. Warm it reads 1.57 KB. The
  device figure counts every process on md3 (38.4 KB median).
- **Startup** is 3.5 s against v1's 0.27: open reads every index chunk and
  TT page (470 MB) and rehashes the summaries above each bucket depth.
  Memory under load is 4.48 GB: the summaries of five tries at D = 4-5
  (80 bytes each) and the level arrays.
- A bloat1gf smoke on the same bundle: import 12.0 s (v1 74.5 s), the same
  root as v1 (0xe50a6d...66e1), 1.02 GB datadir (44.6 B/slot), startup
  0.41 s.

## M3 roots: disk2 load with root workers (2026-11-23)

The disk2 node (`STATE_FILES=disk2`) with store/v2_root.tl's root workers
at `TL_V2_ROOTW=1` and `4`, against Rust tempo, on the REAL_STATE.md
method: dev-georgios, bloat10gf, `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`,
txgen `tip20` at 50,000 tx/s offered, 90 s cold then 90 s warm, N=3 rounds
with the three arms rotated, each run under `flock ~/rsb/heavy.lock`.
Bundle `~/rsb/m3/tl-disk2` (0.1.0-tempolang+59c24b4133bb: main 59c24b41,
before M2's WAL and delta layers, so every block commits synchronously).
Load averages (1 min) at the start of the runs: round 1 Rust 2.35, R=1
8.91, R=4 8.72; round 2 R=1 6.08, R=4 7.25, Rust 9.98; round 3 R=4 8.95,
Rust 8.38, R=1 5.34 (other agents' work on the host).

```
~/rsb/m3/loads.sh   # per run: flock ~/rsb/heavy.lock ~/rsb/m3/load.sh <tag> <impl> [TL_V2_ROOTW=n]
# load.sh: GROUP=m3-<tag> DURATION=90 TPS=50000 sh scripts/storage/run.sh bloat10gf load <impl>
```

Medians [min-max] of the three runs:

| Arm | Cold tx/s | Warm tx/s | Cold block p50 / p99 ms | Warm block p50 / p99 ms | Cold / warm read B per tx |
|---|---|---|---|---|---|
| Rust tempo | 33,321 [33,258-33,955] | 33,842 [32,342-33,899] | 315 / 993 | 319 / 954 | 648 / 253 |
| disk2, R=1 | 743 [717-752] | 750 [696-770] | 525 / 1,486 | 550 / 1,545 | 24,722 / 1,965 |
| disk2, R=4 | 1,454 [1,451-1,509] | 1,522 [1,505-1,544] | 540 / 1,081 | 550 / 1,246 | 15,187 / 1,052 |

- Four root workers double the node: 1.96x cold and 2.03x warm, with
  ranges that do not overlap. That is why `V2R_DEF` is 4 (7d9b0d34, from
  rounds 1-2; round 3 agrees). The disk2 node at M1 (d4dfb20a, serial
  roots) did 424 cold in the "Datadir v2, M1" section.
- Still 4.4% of Rust's cold rate. The block p50 sits at the 550 ms
  cadence (`VG_BLOCK_MS`) in every disk2 arm: blocks are paced, and each
  carries ~800 transfers. The root is not yet off the serial chain (no
  root-ahead), a block built before its parent finalized roots twice
  (DISK_NODE.md 4.1), 59c24b41 commits synchronously, and cold reads cost
  15-25 KB per transaction against Rust's 0.65 KB.
- Ranges per run: R=4 cold p99 837-1,207 ms, warm read 400-3,451 B/tx;
  R=1 warm read 514-11,421 B/tx (one round's warm phase read far more).

## Build path: the lane walk, idle forks and the cadence (2026-11-23)

M6 (docs/DISK_NODE.md 6.3) on the in-memory node (STATE_FILES=full), the
stand-in for the serial build path every tempolang node shares, on the
"Ceiling" load: bloat1gf, txgen tip20 (every transfer an expiring nonce,
the loose nonce lane in node/propose.tl).

What capped it before (main b191980d, single runs s1-s3; P lines of the
validator, means over blocks with transactions):

- **Blocks were capped by classification, not execution.** Each selection
  spent cls_us 44-50 ms, half of VG_SEL_MS, classifying arrivals, so a
  block took ~4,000-4,700 transfers against a fitted cap of ~10,800, built
  in ~170 ms, and the validator then waited 225 ms of each ~440 ms view for
  the cadence (pace_ms). The classification was placing arrivals on the
  loose lane: pr_link_to walked from the lane's end past every dead entry
  a block left there, so each arrival walked the whole tail (docs/BUGS.md;
  the offline builder met 544,719,998 entries placing 80,000 such
  transfers, a third of its build: docs/PERF.md).
- **With the walk fixed the node ran out of memory.** The fix alone (one
  run, s1) and with the cadence change (one run, s2) both had their
  mempool process OOM-killed at MEM_CAP=24G after ~85 s of the cold phase
  while including ~24k tx/s (per-second sums of the P lines). Per-process
  PSS (smaps_rollup every 5 s): the validator 1.3 -> 7.1 GB, its mempool
  process (node/spv.tl) 1.3 -> 4.9 GB, seven idle children (two recovery
  workers each for the validator and the mempool process, the mempool
  process's two front workers, the metrics process) 1.4 GB each, all
  holding the ~13 GB state (st_init's pool and tables, 8.4 + 4.6 GB RSS)
  as it was at their fork. Every page the validator and the mempool
  process wrote was copied while the idle children kept the original.
  Fixed by forking them without the state (MADV_DONTFORK of state.tl's
  fixed range, node/val_harness.tl vh_fork_idle).

Measured (dev-georgios, bloat1gf, CPUS=0-7, MEM_CAP=24G, COLD=1, the cold
phase only: `PHASES=cold`, as the in-memory node's warm phase is not a
number, "Ceiling"; 1,000 senders, 50,000 tx/s offered for 90 s; sessions
s5 and s6, arms rotated per round, every run under
`flock ~/rsb/heavy.lock`; medians [min-max]). B is main b191980d
(validator sha256 697ac102...), L the lane fix and the idle forks on it
(b1d80611, validator 8e367d2c...; the landed commits moved vh_fork_idle
from val_glue.tl into val_harness.tl, so their validator has the same
functions of the same sizes in another order), Rust tempo as "Ceiling".
Load averages at the start (1, 5, 15 min): L 1.94, 8.50, 12.07 / 11.77,
15.47, 13.04 / 16.09, 17.10, 12.58; Rust 2.32, 5.87, 7.81 / 6.76, 6.42, 7.38 /
9.66, 8.48, 9.24; B
8.52, 10.44, 10.97 / 13.74, 16.18, 12.67 / 7.20, 7.23, 8.92.

| Metric | Rust tempo | B: main | L: lane fix + idle forks |
|---|---|---|---|
| **Cold tx/s** | **34,751 [28,390-35,159]** | **12,042 [9,661-15,241]** | **22,422 [22,080-22,452]** |
| Block p50 / p99 | 309 / 932 ms | 429 / 481 ms | 340 / 571 ms |
| Transactions per block (mean) | 11,708 | 4,973 | 8,295 |
| Node CPU, cold phase | 642 s [544-660] | 150 s [130-176] | 231 s [230-233] |
| OOM | 0 of 3 | 0 of 3 | 0 of 3 |

```
# dev-georgios, ~/rsb/bp2; each arm's bundle packed from its worktree
sh scripts/harness/pack.sh ~/rsb/bp2/tl-<arm>
export SD=~/rsb/sd TL_FRONT=<bundle> TL_FRONT_MEM=<bundle> TL_DATADIR_V1=0 CPUS=0-7 MEM_CAP=24G COLD=1 \
  SB_CG_ROOT=/sys/fs/cgroup/user.slice/user-1000.slice/user@1000.service/app.slice \
  TXGEN_TEMPO_BIN=<txgen>/release/txgen-tempo TXGEN_BENCH_BIN=<txgen>/release/bench UV_OFFLINE=1 PHASES=cold
flock ~/rsb/heavy.lock env DURATION=90 TPS=50000 GROUP=bp2-<tag> \
  sh scripts/storage/run.sh bloat1gf load tempolang@mem    # or reth
```

- **L includes 1.86x B's cold rate** (medians) and every L run the same
  ~2.0M transactions in ~240 blocks: it is bound by its own view, not the
  host's load, where B moved 9.7k-15.2k with it. Rust tempo includes 1.55x
  L's. The process tree's PSS peaked at 21.6 GB in L's run (s5 r0) for
  2.0M transactions, against 21.0 GB for B's 1.0M (s3).

Where L's view goes (s5, P lines, means over blocks with transactions;
B's from s3 for comparison):

| Per block | B | L |
|---|---|---|
| Transactions (fitted cap) | 4,674 (10,846) | 8,318 (11,610) |
| Build (b=) | 169 ms | 240 ms (28.9 us/tx) |
| execution (x=) | 106 ms | 183 ms (22.0 us/tx) |
| state root (root_us) | 31 ms | 49 ms (5.9 us/tx) |
| classification (cls_us) | 44 ms | 20 ms (2.4 us/tx) |
| seal (seal_us) | 8 ms | 14 ms (1.7 us/tx) |
| cadence wait (pace_ms) | 225 ms | 85 ms |
| block p50 | 428-444 ms | 339-340 ms (40.8 us/tx) |

- The view is ~340 ms for ~8,300 transfers: the build 240 ms, the cadence
  wait 85 ms, and finalization, consensus and intake the rest.
- A main-thread profile of the same build with the cadence change below
  (`perf record -p` 30 s into the cold phase, cpu-clock at 4 kHz, symbols
  from `tlc build0 syms`; 23,725 tx/s in that run): the thread on CPU 97%
  of the window; node_propose 82% (execution 60, of it the expiring-nonce
  check 11.2 and the TIP-20 transfer 7.2; the state root 14.6; pr_classify
  13.4, of it decoding the single transaction 10.7); finalization 11.6;
  generated code (keccak) 17.4% of all samples. Nothing of the build runs
  off this thread on a lone validator (par blocks/rep/run 0/0/0).
- **The cadence change** (build at once while the pool holds what a build
  fits; docs/PERF.md, not landed): one run, s4, 23,576 tx/s, its blocks
  alternating ~2,500 (built at once) and ~10,000 (after a wait), pace_ms 46.
  One run each is not a claim.
- **Speculative builds on the warm workers** (the forked child a validator
  with a mempool file already uses, enabled for one fed only by its RPC;
  branch wip/build-path-spec): one run, 7,723 tx/s. Every transaction was
  replayed from a worker record (par rep 718,815, run 0) but execution
  took 63 us a transaction against 22 on the thread, so the fitted cap fell
  to ~4,600: the child is forked per block from a 13 GB process and copies
  what it writes. Not landed.

Next (ranked by the profile):

- Execution off the serial thread: 22 us of the 28.9 us build. The warm
  workers as built lose (above); a persistent builder process with its own
  view (the reader epochs of DISK_NODE.md 6.1) instead of a per-block fork.
- Keccak, 17% of the thread: mapping slots (expiring-nonce ring, TIP-20
  balances) and each 0x76 transfer's replay hash, computed in
  classification and again in execution.
- Classification of 0x76 transactions on the recovery workers (rcw_cls
  classifies only other types): 13% of the thread.
- The cadence wait (85 ms of a 340 ms view) and finalization (12%): build
  block N+1 while N finalizes.

### The split mempool with warm entries (2026-11-24)

Same method, bundle cdc646fe (the four commits, before the default
change), session in3: W32 (`TL_RPCW=32`) and S32W (`TL_RPCW=32
TL_SPLITVAL=1`, warm entries on), N=3, alternating order. Load averages at
start: W32 1.90, 13.18, 10.09; S32W 3.96, 5.97, 8.85.

| Arm | Cold tx/s | Warm tx/s | Cold p50 / p99 | Warm p99 | cgroup peak | CPU |
|---|---|---|---|---|---|---|
| **W32** | **1,967 [1,949-2,024]** | **2,331 [2,242-2,436]** | 442 / 1,301 ms | 1,137 ms | 14.2 GB | 161 s |
| S32W | 1,821 [1,700-1,852] | 2,052 [1,923-2,115] | 676 / 1,329 ms | 1,307 ms | 18.5 GB | 242 s |

- S32W - W32, paired: cold -172 / -249 / -146 (mean -189, [-321, -56]),
  warm -191 / -320 / -407 (mean -306 [-577, -35]). The split loses with
  warm entries too, so TL_SPLITVAL stays off over a disk store and 32 front
  workers on the validator thread are the default.
- The entries work: each S32W run took 656k-690k of them and answered
  359k-363k of the validator's misses (none too new for its view). But
  execution per transaction did not move: 220-232 us (S32W) against
  216-222 without entries (in2), 172-176 for W32. So the build did not slow
  down for want of records in the validator's tables.
- Where the split's validator thread goes instead: perf of the main thread
  (`perf record -F 499 -g -t`, 40 s from the cold phase's first block of 100
  transactions or more, bloat1gf, 60 s phases, one run each; load averages
  5.61 and 9.43 at start; symbols from `tlc build0 syms` of the bundle's
  exact source, scripts/prof.sh report). State roots (`eng_compute0`) are
  61.9% of its samples in S32W against 45.8% in W32: the block's root
  (`st_persist_root`) 39.8% against 34.2%, and a second root at
  finalization (`sdk_final` restaging a batch that a block built before its
  parent finalized dropped, DISK_NODE.md §4.1) about 22% against 11.5%.
  Execution (`imp_execute`) is 46.3% against 42.0%, `kv_commit` 19.2%. With
  admission gone the thread builds bigger blocks back to back (1,430-1,480
  transactions against 1,050-1,080), more of them before their parent
  finalized, and roots them twice; that, not the reads, takes what
  admission gave back.
- So on v1 admission off the thread needs one root per block first (v2,
  DISK_NODE.md §4.1). The pieces stay in the tree behind `TL_SPLITVAL=1`:
  the forked reader, the warm entries and their check build.

## Disk2 page decode by words and a verified-page cache (2026-11-24)

store/pages.tl and store/v2.tl at 7b6f8c80 (measured as 7d9b0d34 plus the
two files, before M2's forked merger b1dd9c68 and M3's root-ahead
42fb1cea landed under it). A bloat10gf load profile of main's disk2 (main
72373318, `TL_V2_ROOTW=4`, perf 30 s of the cold phase, symbols from
`tlc build0 syms`) showed the read path is not what limits it: the
validator thread was 85-98% on-CPU through the phases (2-15% off-CPU, the
most in the cold phase's first ~25 s), cold and warm rates were alike
(1,496 / 1,410 tx/s), and what it spent on CPU was mostly roots: v2_root
work 67%, of it M2's delta-layer lookups in root planning 29%. In
store/v2.tl and store/pages.tl it spent 11.2% decoding whole pages
(byte-wise zeroing and copies, five 32-byte copies per entry through
scratch buffers, a second checksum of a page v2_pget had checked) and
3.3% in v2_pget (pread and checksum). The change decodes by words straight
into the records, checks a page's checksum once, and keeps each process's
last 8,192 verified pages, tagged with the page id and the checksum its
parent names (a hit is the check a device read makes; an open empties it).

- dev-georgios, the method above (`CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`,
  bloat10gf, txgen `tip20` at 50,000 tx/s offered, 90 s cold then warm,
  1,000 senders a phase), every run under `flock ~/rsb/heavy.lock`. A is
  main 7d9b0d34's disk2 bundle (4 root workers), B the same with this
  change; both open the M1 bloat10gf v2 datadir (copied per run). Rounds
  rotated: Rust, A, B / A, B, Rust / B, Rust, A. Load averages (1 min) at
  the start: Rust 4.1, 3.1, 2.4; A 12.9, 7.6, 10.9; B 10.0, 6.6, 8.6.

```
export SD=~/rsb/sd TL_FRONT_DISK2=<A or B bundle> TL_DATADIR_V1=1 CPUS=0-7 MEM_CAP=24G COLD=1 SB_CG_ROOT=... UV_OFFLINE=1
flock ~/rsb/heavy.lock env DURATION=90 TPS=50000 READY_TIMEOUT=1800 \
  sh scripts/storage/run.sh bloat10gf load tempolang@disk2      # and reth; 3 rounds rotated
```

| Metric | Rust tempo | disk2 A (main 7d9b0d34) | **disk2 B (+ this change)** |
|---|---|---|---|
| **Load, cold: tx/s** | 33,273 [31,937-33,998] | 1,479 [1,443-1,494] | **1,797 [1,659-1,810]** (+21.5%) |
| **Load, warm: tx/s** | 33,272 [33,019-34,510] | 1,555 [1,528-1,558] | **1,723 [1,702-1,744]** (+10.8%) |
| Cold block p50 | 312 ms | 505 ms | 446 ms |
| Warm block p50 | 316 ms | 494 ms | 477 ms |
| Device read per cold transaction | 768 B | 11.0 KB | 9.0 KB |
| Node CPU, both phases | 1,277 s | 344 s | 338 s |
| Peak RSS under load | 0.35 GB | 17.4 GB | 18.8 GB |

- The ranges do not overlap in either phase. The cold gain is larger
  than the per-block bench suggested (root 3-4% and commit 10-14% faster
  on a hosted Hand): with up to three roots of one state per block, the
  root workers and the parent read the same bucket pages again, and those
  reads now come from the cache instead of pread and a checksum.
- That share of the gain shrinks as M2's one root per block lands; the
  decode by words does not depend on it.
- Peak RSS is A's 17.4 GB (M1 measured 4.48 GB at d4dfb20a: the root
  workers' and delta layers' memory since) plus 1.3 GB for B; the 24G
  cap held, no OOM kill.

## M3 roots: more root workers (2026-11-23)

The disk2 node at `TL_V2_ROOTW=4`, `6` and `8` against Rust tempo on the
REAL_STATE.md method: dev-georgios, bloat10gf, `CPUS=0-7`, `MEM_CAP=24G`,
`COLD=1`, txgen `tip20` at 50,000 tx/s offered, 90 s cold then 90 s
warm, N=3 rounds with the four arms rotated, each run under
`flock ~/rsb/heavy.lock`. Bundle `~/rsb/m3/tl-disk2`
(0.1.0-tempolang+3dda87e6ec40: main 3dda87e6, M2's WAL and delta layers
in, no root-ahead). Load averages (1 min) at the start: Rust 6.36, 7.50,
12.83; R=4 5.81, 2.12, 12.49; R=6 5.49, 12.96, 9.60; R=8 7.22, 7.41, 3.49.

```
~/rsb/m3/loads2.sh   # per run: flock ~/rsb/heavy.lock ~/rsb/m3/load.sh s2-r<n>-<arm> <impl> [TL_V2_ROOTW=n]
```

Medians [min-max] of the three runs:

| Arm | Cold tx/s | Warm tx/s | Cold block p50 / p99 ms | Warm block p50 / p99 ms | Cold / warm read B per tx |
|---|---|---|---|---|---|
| Rust tempo | 34,277 [34,183-35,101] | 33,803 [33,438-33,871] | 310 / 932 | 312 / 881 | 521 / 202 |
| disk2, R=4 | 1,463 [1,434-1,478] | 1,573 [1,385-1,574] | 523 / 3,414 | 506 / 3,535 | 10,766 / 741 |
| disk2, R=6 | 1,675 [1,648-1,822] | 1,777 [1,735-1,831] | 470 / 3,378 | 447 / 3,185 | 8,537 / 1,604 |
| disk2, R=8 | 1,811 [1,782-1,861] | 1,897 [1,870-1,977] | 438 / 3,296 | 474 / 3,334 | 8,157 / 1,639 |

- R=8 beats R=4 in both phases with ranges apart (+24% cold, +21% warm);
  R=6 sits between them and overlaps R=8 cold. `V2R_DEF` goes to 8. Still
  5.3% of Rust's cold rate.
- Block p99 is 3.0-3.6 s in every disk2 arm here, against 1.1-1.5 s at
  59c24b41 ("M3 roots: disk2 load with root workers"). This bundle adds
  M2's WAL, delta layers and in-process merge every 32 blocks
  (c91ed8ac); this section does not attribute the tail.

## M3 roots: root-ahead (2026-11-23)

Root-ahead (DISK_NODE.md 4.3) on the same method and dataset, N=3 rounds
with four arms rotated: Rust tempo; disk2 at R=4 with `TL_V2_AHEAD=0`;
R=4 with root-ahead; R=8 with root-ahead. Bundle `~/rsb/m3/tl-disk2-ah`
(0.1.0-tempolang+42fb1ceaaea4: main 42fb1cea). Load averages (1 min) at
the start: Rust 10.40, 2.27, 7.55; R=4 off 5.76, 4.73, 9.08; R=4 ahead
10.95, 8.13, 15.19; R=8 ahead 3.73, 11.60, 9.48.

```
~/rsb/m3/loads3.sh   # per run: flock ~/rsb/heavy.lock ~/rsb/m3/load.sh s3-r<n>-<arm> <impl> TL_FRONT_DISK2=~/rsb/m3/tl-disk2-ah [TL_V2_ROOTW=n TL_V2_AHEAD=0|1]
```

| Arm | Cold tx/s | Warm tx/s | Cold block p50 / p99 ms | Warm block p50 / p99 ms | Cold / warm read B per tx |
|---|---|---|---|---|---|
| Rust tempo | 34,023 [33,801-34,142] | 33,745 [33,728-33,926] | 310 / 981 | 314 / 887 | 506 / 156 |
| disk2, R=4, ahead off | 1,535 [1,534-1,536] | 1,628 [1,596-1,639] | 444 / 3,493 | 448 / 3,387 | 12,209 / 544 |
| disk2, R=4, root-ahead | 2,158 [2,155-2,230] | 2,199 [2,166-2,239] | 410 / 3,546 | 415 / 3,581 | 7,157 / 2,193 |
| disk2, R=8, root-ahead | 2,303 [2,299-2,329] | 2,325 [2,241-2,377] | 419 / 3,187 | 421 / 3,197 | 7,255 / 529 |

- Root-ahead wins both phases at R=4, with ranges apart: +41% cold and
  +35% warm over the same bundle with it off. With R=8 the disk2 node
  does 2,303 cold and 2,325 warm tx/s, 6.8% and 6.9% of Rust's.
- R=8 beats R=4 with root-ahead too, cold clearly (2,299-2,329 against
  2,155-2,230) and warm by a hair (2,241 against 2,239 at the edges).
- Block p99 stays at 3.1-3.6 s with root-ahead: it shortens the typical
  block (p50 444 to 410-419 ms) but not the tail.

## Disk2 slot misses from the pages alone: +6.8% before M2's layer union, neutral after (2026-11-24, not landed)

A bloat10gf load profile of main a5347af1's disk2 (one run, 2,156 cold /
2,094 warm tx/s, validator thread 90-99% on-CPU) put execution at 16.5%
of the thread, 12.9% under the expiring-nonce precompile: the ring's new
slots and new holders miss the record tables on nearly every transfer,
and v2_slot searched every delta layer before the pages (8.1% of the
thread). Since the tables never free a record, a key they never saw is in
no layer the owner process finalized itself, so the change read such
slots from the pages alone (in the owner process, and only when no layer
was replayed from the WAL at open; a check build compared every such read
with the layered one and caught a skip let past replayed layers).

Same method as above (dev-georgios, `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`,
bloat10gf, 90 s cold then warm, every run under `flock ~/rsb/heavy.lock`,
three rounds rotated: Rust, A, B / A, B, Rust / B, Rust, A):

| Base | Rust cold / warm | A cold / warm | B (+ the change) cold / warm |
|---|---|---|---|
| main 226e03ba (per-layer bisect) | 34,386 [33,856-34,611] / 33,614 [33,011-34,174] | 1,104 [1,087-1,117] / 1,129 [1,019-1,129] | 1,179 [1,155-1,193] / 1,157 [1,155-1,174] |
| main 3c591329 (28a74c6a's layer union) | 32,861 [32,190-35,363] / 33,380 [33,117-35,088] | 1,942 [1,935-1,988] / 1,939 [1,906-1,959] | 1,963 [1,948-2,020] / 1,886 [1,842-2,031] |

- On 226e03ba B won both phases with no overlap (cold +6.8%). Before it
  landed, M2's 28a74c6a replaced the per-layer search with one lookup in
  a union of the live layers, which removes most of what the change
  skipped: on 3c591329 the ranges overlap in both phases (cold +1.1%,
  warm -2.7% at the medians), so it was not landed.
- 226e03ba is also where main's disk2 fell to ~1,100 tx/s (from 2,156 at
  a5347af1; M2's 49105d0e, their own smoke run 1,044); 3c591329 is back
  near 1,940.
- Load averages (1 min) at the start: 226e03ba rounds Rust 6.7, 7.9, 8.8;
  A 5.4, 8.2, 3.4; B 2.8, 10.7, 4.7. 3c591329 rounds Rust 3.5, 6.3, 8.1;
  A 10.2, 8.8, 8.0; B 11.8, 8.9, 12.2.

## M3 roots: the block p99 was the in-process merge (2026-11-24)

The 3.1-3.6 s block p99 in every disk2 arm of "M3 roots: more root workers"
and "M3 roots: root-ahead" was M2's merge on the block path (c91ed8ac).
In the R=8 root-ahead run of round 3 at 42fb1cea, the block interval was
2,332 ms on average at height 4 mod 32 and 238-692 ms at every other
residue. The six slowest blocks, 2.6-3.3 s, were all at 4 mod 32 (one at
3 mod 32). On those blocks root_us (3-25 ms), merge_us and seal_us were
normal: the time went in the finalize that merged 32 layers in-process.
M2's b1dd9c68 forks the merge into a child and adopts its superblock at a
later block; current main carries it.

The same method on main 3c591329 (forked merger, R=8 by default,
root-ahead on by default; also 49105d0e one root per block, 28a74c6a
layer lookups, dcaaef31 a WAL per datadir, 7cfdd032 a 400 ms cadence):
dev-georgios, bloat10gf, `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`, txgen
`tip20` at 50,000 tx/s offered, 90 s cold then 90 s warm, N=3 rounds of
three rotated arms under `flock ~/rsb/heavy.lock`. Bundle
`~/rsb/m3/tl-disk2-main` (0.1.0-tempolang+3c591329ebb3). Load averages
(1 min) at the start: Rust 16.23, 11.10, 4.01; disk2 5.99, 2.73, 9.19;
disk2 with `TL_V2_AHEAD=0` 3.85, 11.50, 6.11.

```
~/rsb/m3/loads4.sh   # per run: flock ~/rsb/heavy.lock ~/rsb/m3/load.sh s4-r<n>-<arm> <impl> TL_FRONT_DISK2=~/rsb/m3/tl-disk2-main [TL_V2_AHEAD=0]
python3 ~/rsb/m3/gaps.py <node log>   # block-interval percentiles and the mean interval by height mod 32
```

Medians [min-max] of the three runs:

| Arm | Cold tx/s | Warm tx/s | Cold block p50 / p99 ms | Warm block p50 / p99 ms | Cold / warm read B per tx |
|---|---|---|---|---|---|
| Rust tempo | 34,567 [33,847-35,080] | 32,889 [31,035-34,876] | 311 / 1,011 | 315 / 962 | 613 / 250 |
| disk2, defaults | 1,938 [1,874-1,981] | 1,991 [1,907-1,997] | 346 / 830 [802-848] | 351 / 878 [839-1,002] | 8,761 / 2,191 |
| disk2, root-ahead off | 1,851 [1,825-1,886] | 1,852 [1,822-1,919] | 336 / 904 [829-916] | 349 / 868 [822-921] | 8,763 / 469 |

- The p99 fell from 3.1-3.6 s to 0.80-1.0 s, at or under Rust's 0.85-1.19 s.
  None of the six disk2 runs has a 32-block pattern: the slowest block
  interval per run is 836-1,164 ms.
- disk2 does 5.6% of Rust's cold rate and 6.1% of its warm. That is below
  the 2,303 of 42fb1cea's R=8 arm, on a bundle that differs in the six
  commits above (v2-core reported a regression from 49105d0e); this
  section does not attribute it.
- These numbers are main 3c591329. It has dbc08aea (root-ahead only
  inside a block) but not M2's later e9c534ab (a root kept between blocks
  only when nothing is kept), 709e99f9 (records a kept finalization made
  committed are unlisted), 37f83d09 or 7eb4673d. M2 reported 4,297 cold
  and 4,336 warm tx/s at its 95422505 against Rust tempo's 34,620 and
  34,091, in one 30 s smoke round, not N=3; that commit is not on main as
  of cf7702ef.
- Root-ahead still leads at main, by 4.7% cold and 7.5% warm on the
  medians, but the ranges overlap in both phases (at 42fb1cea it led by
  41% with ranges apart). It stays on.
- One off-arm run read 74 KB per cold transaction against 8.0-8.8 KB in
  the others; the median above excludes nothing.

## 100 GiB: bloat100gf import and datadir on a box (2026-11-24)

The 100 GiB stage of docs/DISK_NODE.md (§9, step 7): bloat100gf imported by
Rust tempo and the disk2 node on one box, with the method above (`CPUS=0-7`,
`MEM_CAP=24G`, `COLD=1`). The import and the datadir are measured; the load
is not (below).

- Box: boxctl m4-metal-large in FRA2 (bench box 19), AMD EPYC
  9254 (24 cores, 48 CPUs), 377 GiB RAM, Ubuntu 24.04.5, kernel 7.0.0-43;
  the data on an ext4 RAID0 of two Samsung MZQL23T8HCLS (PM9A3, 3.84 TB)
  NVMe disks. One box only, so the arms ran one after the other, not
  interleaved: Rust first, then disk2 twice. Load averages (1 min) at the
  start: Rust 7.36; disk2 4.45 and 0.05.
- Dataset: `SIZE_MIB=102400 BLOAT_BALANCE=16777215 setup.sh bloat100gf`,
  generated on the box in 56 s: a 107.76 GB dump of 1,683,721,596 entries
  (6,401 dump blocks), 1,683,721,732 slots with the genesis.
- Rust tempo: the release `tempo-reth` 1.19.0. disk2: bundle
  0.1.0-tempolang+f37241d5e74f, main 709e99f9 plus the import index fix
  (60975970 on main: the same change).

```
# on the box, as root, from a tempolang checkout (scripts/storage/stage100.sh)
DATA_DEVS="/dev/nvme2n1 /dev/nvme3n1" BIN_FROM=<tempo-reth, tempo-xtask, txgen-tempo, bench> \
  GROUP=s100 sh scripts/storage/stage100.sh all reth tempolang@disk2
# what ran: prep, data, then import+disk for each impl (run.sh bloat100gf "import disk" <impl>)
```

| Metric | Rust tempo | **disk2** (N=2) |
|---|---|---|
| **Import wall time** | **> 3,131 s: stopped unfinished** | **1,235 s [1,233-1,237]** |
| Import entries/s | | 1.36M |
| Import CPU | 6,283 s by the stop | 5,738 s [5,732-5,745] |
| Import peak RSS (process tree) | 20.8 GB | 7.91 GB |
| Device bytes written | 692.5 GB by the stop | 239.2 GB (2.22x the dump; the other run 372.9, see below) |
| **Datadir** | **> 449.0 GB at the stop** | **64.09 GB (38.1 B/slot)** |
| disk2 startup to ready | | 6.14 s, 1.38 GB read |

- **Both targets are met at 100 GiB**: disk2 imports in under 40% of the
  time Rust had spent when it was stopped, and its datadir is under a
  seventh of what Rust had written by then. 38.1 B per slot is the 10 GiB
  figure (39.8): the layout scales.
- **Rust's import did not finish inside the box's 2 h.** It collected the
  dump's 6,401 blocks in 24.7 min, wrote its changesets and hashed storage by 37.6 min, then hashed
  accounts and storage history; history was at 40% at 49.3 min, gaining
  10% every ~6.1 min, and the state root had not started when it was
  stopped (SIGTERM) at 52.2 min to leave the box's last hour to disk2. At
  that pace history alone ends near 86 min (est.), and at 10 GiB the root
  was 122 s of 529. The datadir and write figures are at the stop, so
  they are lower bounds. import.sh recorded `ok=1` for that run because
  the tool exited 0 on SIGTERM; it was not a finished import.
- **The first disk2 import halted at 100 GiB** (exit 107, `V2I_HALT + 12`,
  after 165 s, at main 709e99f9): store/v2_import.tl's page index room,
  V2I_IXCAP, held 33.5M entries and bloat100gf needs ~52.7M (one per 32
  records plus one per owner run). 60975970 raises it to 2^27; the buffer
  is MAP_NORESERVE, so only the written entries take memory.
- **disk2's import ends in one serial process.** For its last minutes one
  process ran at 100% CPU while the eight workers waited, reading ~167
  MB/s, with the cgroup at the 24 GiB cap. A 10 s perf sample of it
  (symbols from a byte-identical build of the tool, sha256 608accf9...):
  pf_r32 25%, ct_keccak_f 17% (scalar keccak), v2_hp 16%, v2i_sep 8%,
  v2i_tries 7%, rlp_copy 7%, v2i_ecmp 5%, v2i_sort 4%: the per-owner trie
  and summary pass. It is the next import cost to take off one core.
- Device writes: the second disk2 run wrote 239.2 GB to md, the first 372.9
  GB. The first ran right after Rust's import was stopped, so it likely
  carries the write-back of Rust's datadir; its process tree wrote 477.6 GB
  either time (the spool, most of it deleted before it reached the disks).
- Startup RSS reads 59.9 GB summed over the node's process tree, which
  counts each shared mapping once per process; the cgroup's peak was 2.97
  GB.
- **The load is not measured.** txgen's setup pipeline (tempo's
  contrib/bench/txgen/helpers.nu: `ulimit -Sn unlimited && ...`) exited 1
  in both phases on the box (`ulimit: open files: cannot modify limit:
  Invalid argument`), with the box's nu 0.117.0 and again with nu
  0.108.0. The node was up and took no transactions. The same pipeline
  runs on dev-georgios; why it differs on the box (it ran as root under
  sudo, hard nofile 524,288) is not established. So no 100 GiB load
  profile exists, and ur_get_batch stays unwired (the condition was read
  waits on the validator thread in such a profile). The profile the script
  took was of the idle node: 93.8% of samples asleep in poll.
- **A disk2 load after a startup fails**: the startup axis runs the node on
  the imported datadir, and a load on a copy of it then exits with
  `disk state ahead of the block store` (sx_validator fail 64), on
  bloat1gf (dev-georgios, at 709e99f9) and on bloat100gf. stage100.sh runs
  import and disk, then the load, then startup.
- The script was smoke-tested end to end on dev-georgios with bloat1gf
  (`DATA_DEVS=none`, 20 s phases, under `flock ~/rsb/heavy.lock`). That
  is a Hand, so its numbers are not results.

Next: the load on a box with txgen's open-files limit fixed. Start Rust's
import at the box's creation, since at ~1.5 h (est.) it leaves little of
the box's 2 h.

## M2: forked merger, one root per block, layer union: disk2 load (2026-11-24)

The disk2 node (`STATE_FILES=disk2`) at each M2 step against Rust tempo,
on the method above: dev-georgios, bloat10gf, `CPUS=0-7`, `MEM_CAP=24G`,
`COLD=1`, txgen `tip20` at 50,000 tx/s offered, 90 s cold then 90 s warm,
N=3 rounds (Rust and disk2 rotated within each plan), each run under
`flock ~/rsb/heavy.lock`. The host was shared: other agents' runs queued
on the same lock, a nanocode-sim workload and a nanofactory node pinned to
CPUs 0-15. Load averages (1 min) at the start of the disk2 runs: b
5.1-9.7, c 3.1-11.7, f 3.4-13.6, h 1.5-11.9, s0 7.3-10.0, s1 3.8-8.4, t
6.4-18.0. Results: `~/rsb/sd/results/m2-<arm>-load-r{1,2,3}.jsonl`.

```
flock ~/rsb/heavy.lock ~/rsb/m2/run.sh load <impl> <arm>-load-r<n> [TL_SPLITVAL=0|1]
# run.sh: DURATION=90 TPS=50000 GROUP=m2-<tag> sh scripts/storage/run.sh bloat10gf load <impl>
```

The arms:

- **b** b1dd9c68: the forked merger, adopted at later blocks; reader epochs.
- **c** 49105d0e: plus one root per block (kept roots). N=2.
- **f** dbc08aea: c plus root-ahead only inside a block.
- **h** 95422505: f plus e9c534ab (a root between blocks kept only when
  nothing is kept) and 709e99f9 (the lists pruned after a kept
  finalization), before main's 3c591329 (eight root workers) and 7cfdd032
  (a 400 ms cadence).
- **s0, s1** 7eb4673d: main with those, 37f83d09 (the layer union rebuilt
  once after pops) and forked readers for disk2; `TL_SPLITVAL=0` and `=1`.
- **t** 8b513026: 7eb4673d plus root-ahead notes only the slots listed
  since its last pass (also 0bb9f5dd, a gen0 change, and a docs commit).
  `TL_SPLITVAL=0`.

Medians [min-max]:

| Arm | Cold tx/s | Warm tx/s | Cold block p50 / p99 ms | Warm block p50 / p99 ms | Cold / warm read B per tx | Peak RSS GiB |
|---|---|---|---|---|---|---|
| Rust tempo (h's rounds) | 33,936 [33,403-34,620] | 33,300 [32,287-34,091] | 311 / 1,053 | 316 / 998 | 542 / 141 | 0.3 |
| b | 2,012 [2,010-2,033] | 1,954 [1,769-1,973] | 430 / 734 | 433 / 709 | 8,136 / 2,809 | 16.2 |
| c (N=2) | 1,130 [1,104-1,155] | 1,141 [1,140-1,142] | 455 / 786 | 451 / 818 | 13,692 / 2,678 | 17.4 |
| f | 1,843 [1,813-1,874] | 1,843 [1,760-1,958] | 399 / 1,108 | 407 / 1,063 | 15,333 / 930 | 17.4 |
| h | 4,253 [3,842-4,297] | 4,293 [4,270-4,336] | 371 / 566 | 368 / 570 | 4,380 / 943 | 17.4 |
| s0 | 4,282 [4,117-4,351] | 4,462 [4,432-4,468] | 298 / 453 | 290 / 454 | 5,212 / 117 | 19.2 |
| s1 | 5,403 [5,389-5,465] | 5,362 [5,088-5,416] | 398 / 554 | 402 / 552 | 2,688 / 2,058 | 20.3 |
| t | 4,739 [4,623-4,774] | 4,757 [4,664-4,923] | 311 / 426 | 316 / 421 | 3,434 / 525 | 19.2 |

Rust in the other plans: b 34,416 / 33,796, c 33,595 / 33,605 (N=2), f
33,658 / 33,755 cold / warm; s and t had no Rust arm. Against the earlier
rows: M3 R=4 1,454 / 1,522, a5347af1 2,156 / 2,094 (v2-core's
v2c-diag-m5a).

- **49105d0e halved disk2** (2,012 to 1,130 cold). perf over 30 s of c's
  cold phase (~/rsb/m2/prof on dev-georgios: c.rep against a5347af1's
  a.rep): once a sealed block's batch was kept the lists started empty, so
  the proposer's rewind after sealing (vt_rewind, ovl_home, sf_unapply)
  listed every record again, and root-ahead planned that home state every
  256 slots: ovl_home 0.03% to 22.3% of samples, pr_seal 0.3% to 23.0%.
  dbc08aea (f) runs root-ahead only inside a block. Uprobe counts over 30 s
  of f then showed half the finalizations falling back from the kept
  layer: 21 of 65 failed the layer check (a root between blocks was kept
  over the kept layers, 49 per 65 blocks; fixed by e9c534ab), and then 25 of
  52 failed the slot check (records the finalized layer made committed
  stayed listed; fixed by 709e99f9). Together h is 2.3x f cold.
- **TL_SPLITVAL=1 wins on disk2**: s1 over s0 is +26% cold and +20% warm,
  ranges apart (5,389-5,465 against 4,117-4,351; 5,088-5,416 against
  4,432-4,468). Admission was 14.5% of the main thread (build-path's
  profile at 709e99f9). Its blocks are larger: p50 398 ms against 298. A
  disk2 bundle's launcher (scripts/harness/tempo) now sets it unless the
  environment does; the binary's default is unchanged.
- **t wins over s0**: +11% cold, +7% warm, ranges apart (4,623-4,774
  against 4,117-4,351; 4,664-4,923 against 4,432-4,468), block p99 426 ms
  against 453. Not landed: main has daee73f5
  the same pass that also notes slots written again since their note, with
  a fix for root-ahead rounds filling the workers' sockets. Neither is
  measured here with TL_SPLITVAL=1.
- disk2 is now at 16% of Rust's cold rate (s1). Cold reads are 2.7-5.2
  KB a transaction against Rust's 0.5 KB, and the RSS is 19-20 GiB against
  0.3.
- Smokes (one 30 s run each, not results): c91ed8ac 435 / 475, b 1,914 /
  2,275, c 1,044 / 1,198, f 1,819 / 1,918, 9ebcf251 2,035 / 1,760, h 4,208
  cold. In h's smoke the node exited on its own 13 s into the warm phase,
  with no message and its status lost; none of the 12 later disk2 load runs
  repeated it.

Next: TL_SPLITVAL=1 with t measured together; shared-memory delta layers
(DISK_NODE.md 9.5) for the deferred sealer; the WAL's fdatasync on the
syncer.

## Disk2 page reads by word loads, mpt.tl ahead of the store: +27% (2026-11-24)

A bloat10gf load profile of main 70ab9389's disk2 validator thread (one
run, 4,396 cold / 4,388 warm tx/s, `TL_PERFMAP=1` for the generated
code) had 21% of the thread in four span accessors: `pf_r32` 9.6% self,
`mpt_sl` 6.5%, `pf_r64` 3.2% and `pf_cmp` 1.9%. They are called from
every hot store path (the kept layers' `sd2k_find`, the delta union,
root-ahead's `v2r_ah_plan`, the index). `pf_r32` assembled 4 bytes and
`pf_r64` called it twice; `mpt_sl` (a bounds check and an add) was never
inlined because store/mpt.tl linked after the state files, and tl0c
inlines a function only into callers after it (533 call sites).

- store/pages.tl: `pf_r64` is one `load64`, `pf_w64` one `store64`,
  `pf_r32` one masked `load64` when 8 bytes from i are inside the span,
  `pf_cmp` skips equal leading words with word loads. Same results and the
  same halts (checked: tl0 check0, 0 violations on pf_test's files).
- src-tl/node/sources.sh: in `STATE_FILES=disk2` builds store/mpt.tl links
  ahead of the state files, so `mpt_sl` and `mpt_slw` inline everywhere in
  the store (0 calls left). Other builds keep their order: the
  `STATE_FILES=full` validator and follower are sha256-identical.

Method as above: dev-georgios, `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`,
bloat10gf, txgen `tip20` at 50,000 tx/s offered, 90 s cold then warm,
every run under `flock ~/rsb/heavy.lock`, three rounds rotated (A, B,
Rust / B, Rust, A / Rust, A, B). A is main 70ab9389
(0.1.0-tempolang+70ab93894727), B the same plus the change.

| Arm | cold tx/s | warm tx/s | cold block p99 |
|---|---|---|---|
| Rust tempo | 34,000 [33,338-34,243] | 33,536 [32,958-33,671] | 994 ms |
| disk2 A (main 70ab9389) | 4,356 [4,336-4,410] | 4,414 [3,872-4,487] | 455 ms |
| **disk2 B (+ word loads, mpt.tl ahead)** | **5,551 [5,403-5,608]** | **5,627 [5,426-5,647]** | 428 ms |

- B +27.4% cold and +27.5% warm at the medians, with no overlap in either
  phase. Rust tempo is still 6.1x faster cold.
- Load averages (1 min) at the start: A 7.64, 12.85, 11.03; B 8.47,
  8.60, 4.08; Rust 3.74, 12.69, 5.70.
- The rest of the thread at 70ab9389: root-ahead (`sd2_ahead`) 24%,
  admission 15% plus 9% secp256k1 recovery, the slot misses' store reads
  8.5%, `sd2_keep` 10%, `state_root` 8.8%, keccak 6.9%.

```
~/rsb/v2core/plan7.sh   # per run: flock ~/rsb/heavy.lock ~/rsb/v2core/run-{A,B}.sh load {reth,tempolang@disk2} p7-r<n>-<arm>
~/rsb/v2core/diag11.sh m0b TL_PERFMAP=1   # the profile: perf -g on 30 s of the cold phase
```

## 100 GiB: the disk2 load on a box, OOM at 24G (2026-11-24)

The load half of "100 GiB: bloat100gf import and datadir on a box" above, on a second box (the first expired),
with disk2 at main a34bb9ce (bundle 0.1.0-tempolang+a34bb9ce4a50-dirty:
the dirty file is scripts/storage/stage100.sh's profile output, which the
ELF does not include; sx_validator_full sha256 dcbf8a7e...).

- Box: boxctl m4-metal-large in FRA2 (bench box 20), the same
  hardware as that section (EPYC 9254, 377 GiB, ext4 RAID0 of two PM9A3 NVMe
  disks, kernel 7.0.0-43). bloat100gf generated in 57 s. `CPUS=0-7`,
  `COLD=1`, txgen `tip20` at 50,000 tx/s offered for 90 s cold then warm,
  1,000 senders a phase. Load averages (1 min) at the start: imports 10.25
  and 0.31, loads 2.14 (24G) and 1.05 (no cap).

```
sh scripts/storage/stage100.sh prep; sh scripts/storage/stage100.sh data
sh scripts/storage/stage100.sh import tempolang@disk2
sh scripts/storage/stage100.sh load tempolang@disk2              # MEM_CAP=24G, the method
MEM_CAP= sh scripts/storage/stage100.sh load tempolang@disk2     # after a fresh import: no cap
```

| Metric | disk2, a34bb9ce |
|---|---|
| Import wall time (N=2) | 1,225 s [1,221-1,229] |
| Datadir | 64.09 GB (38.1 B/slot) |
| **Load at MEM_CAP=24G** | **OOM-killed in the cold phase, at block 29** |
| Load without a cap: cold tx/s | 2,646 (246,764 txs in 258 blocks) |
| Load without a cap: warm tx/s | 2,692 (251,325 txs in 251 blocks) |
| Cold / warm block p50 / p99 | 344 / 1,220 ms; 356 / 1,264 ms |
| Cold / warm device read per tx | 5,206 B / 690 B |
| Load cgroup peak (no cap) | 47.3 GB |

- **At the method's 24 GiB cap the disk2 node does not survive 100 GiB.**
  The kernel's memcg OOM killer took sx_validator_full with 24.6 GB of
  anonymous memory (cgroup anon 25.5 GB at the 25,165,824 kB limit). Without a
  cap the node's cgroup peaked at 47.3 GB. At 10 GiB disk2 runs inside
  24G, so its resident state grows with the dataset. That is what to fix
  before 100 GiB can be measured on the method.
- **No read waits on the validator thread without memory pressure, so
  ur_get_batch stays unwired.** Uncapped, 30 s of the cold phase sampled
  every 10 ms: running 88.3%, sleeping 11.5% (poll, the RPC socket), in D
  0.2%. Its switch-outs: poll 1,691, fsync 784, socket reads 341, and none
  in pread or a page fault. On CPU (cpu-clock, symbols from a
  byte-identical build): kernel 10.9%, vgl_vt_node_propose 12.9%, pf_r32
  10.1% (page decode), rlp_copy 4.0%, mpt_sl 3.7%, the delta-layer union
  v2lu_slo / v2lu_add 5.3%, RPC JSON rj_b / rj_hex / rj_mem 6.5%, kept-record
  lookups sd2k_ptr / sd2k_find 3.6%.
- **At the 24G cap the thread's waits were reclaim, not reads.** In the
  20 s before the kill, 99.6% of its CPU samples were in the kernel (LRU
  lock unlocks 33%, page zeroing 9%, shrink_folio_list and evict_folios),
  and of its 18,037 switch-outs 12,363 were page faults on file-backed
  pages (filemap_fault, mostly in rlp_copy, ct_fp_mul2 and mpt_sl: the
  binary's own text and data evicted and read back), 4,138 were memcg
  charges, and 2 were pread. v2 reads pages with pread, so ur_get_batch
  would not reach these waits.
- An arm at MEM_CAP=64G is not reported: the startup axis ran at the same
  time, on the same port and datadir, and its node took txgen's
  transactions until it was OOM-killed. The uncapped arm ran alone, on a fresh import.
- Rust tempo at 100 GiB stays as in that section: import > 3,131 s, unfinished,
  449 GB written. It cannot be completed on boxctl. keep_alive is at most
  2 h, which Rust's import (~1.5 h, est.) plus its load does not fit. A
  datadir cannot move to a second box either: boxes have no shared storage, and
  the copy streams through the agent host, not 450+ GB. It needs a host
  with ~1.2 TB free (dump 108 GB, datadir > 449 GB, the load's copy as
  much again) for ~2.5 h: dev-georgios has 89 GB free.

## disk2 memory: the record cache bounded, 100 GiB at MEM_CAP=24G (2026-11-24)

What the disk2 node's memory is, per allocation, and the one structure
that grew with the dataset.

- **Accounting.** The node runs under `strace -f -e trace=mmap,munmap,mremap`
  (every allocation the node and its forks make, in order and with its
  size), and scripts/storage/memacct.py reads every node process's smaps
  every 5 s, splitting merged VMAs by allocation through /proc/PID/pagemap.
  Each allocation's memory is its Pss summed over the processes: a page a
  fork shares counts once, a page each process wrote counts in each.
  Allocations are named by their size and order against the source
  (`mpt_block` and `st_fmap` sites). `ACCT=1 sh scripts/storage/stage100.sh
  load tempolang@disk2` does all of it.
- **Found: state.tl's slot hash table, st_stab.** tl-datadir's L line sized
  the record tables from the store (slots = entries x 1.25 + 16.8M), so the
  table is 8 B x pow2(2 x slots): 4 GiB at bloat10gf, 32 GiB at bloat100gf.
  Its huge pages (MADV_HUGEPAGE) and random probes make it all resident
  within a minute of load, and the validator and the TL_SPLITVAL mempool
  process each hold one. That is the 100 GiB OOM above: two 32 GiB tables
  under a 24 GiB cap. The records themselves (st_sslab, 152 B each) grow
  only with what the run touches.
- **Fix: 173c2d18.** For Store Format 3 the L line caps slots at
  `TL_V2_SLOTS` (default 67,108,864): a 1 GiB table per process. It is in
  scripts/harness/tl-datadir, which only disk bundles use; the STATE_FILES=full
  validator and follower are unchanged. Records are still never evicted, so
  the cap is also how many slot records a run may load before the node
  halts (exit 95). At bloat10gf's measured rate (the mempool process held
  4.7M records after 2 x 90 s at 50,000 tx/s offered) that is about 40 min
  of saturated load (est.). The store-sized table allowed about 150 min at
  10 GiB (est.), but OOMs at 100 GiB. Eviction (DISK_NODE.md 3.1) is v2-core's,
  who were told in their thread.

### bloat10gf, before and after (dev-georgios, N=1 each)

The method above (`CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`, txgen `tip20` at
50,000 tx/s for 90 s cold then warm), main e3c2cf4f with and without the
cap, serialized under `flock ~/rsb/heavy.lock`. Load averages (1 min) at
the start: 7.40 and 8.08.

| | before | cap (173c2d18) |
|---|---|---|
| Load cgroup peak | 22.69 GB | 16.26 GB |
| cgroup anon / file / shmem at its peak | 16.8 / 5.5 / 1.67 GB | 10.2 / 5.5 / 1.67 GB |
| Node Pss, summed over its 46 processes | 14.66 GB | 10.69 GB |
| st_stab (validator + mempool process) | 8.99 GB (4.29 + 4.29) | 2.44 GB |
| Cold / warm tx/s | 8,525 / 8,110 | 8,474 / 8,200 |

### bloat100gf at MEM_CAP=24G (a box, N=3)

- Box: boxctl m4-metal-large in FRA2 (bench box 21), AMD EPYC 9254,
  377 GiB, kernel 6.8.0-151; the data on an ext4 RAID0 of two 3.5 TB disks
  behind a PERC H755N controller (the earlier 100 GiB boxes had two PM9A3
  NVMe disks and kernel 7.0). Bundle 0.1.0-tempolang+c172a7b04221: the
  cap on main 6fafb7b4 (173c2d18 is the same change). bloat100gf generated in 112 s,
  imported in 1,124 s (64.09 GB). Then one load with the accounting, and
  three without it, each on a fresh copy of the imported datadir. Load
  averages (1 min) at the start of the three: 0.34, 2.56, 2.91.

```
sh scripts/storage/stage100.sh prep; sh scripts/storage/stage100.sh data
sh scripts/storage/stage100.sh import tempolang@disk2
ACCT=1 sh scripts/storage/stage100.sh load tempolang@disk2           # the accounting run
PROFILE=0 sh scripts/storage/stage100.sh load tempolang@disk2        # x3, the results
```

| Metric | disk2 at 24G, N=3 |
|---|---|
| **Cold tx/s** | **4,596 [4,566-4,644]** |
| **Warm tx/s** | **4,580 [4,517-4,588]** |
| Cold block p50 / p99 | 384 [383-387] / 1,178 [1,170-1,186] ms |
| Warm block p50 / p99 | 391 [390-392] / 1,198 [1,193-1,201] ms |
| Cold / warm device read per tx | 3,478 [3,460-3,531] / 413.6 [407-415] B |
| Load cgroup peak | 16.17 GB [16.05-16.20] |
| OOM kills | 0 |

The accounting run did 4,311 cold and 4,159 warm tx/s (strace on the
node). Its memory at the node's peak (t = 309 s, 47 processes, 8.65 GB Pss;
the cgroup's own peak was 10.0 GB anon, 5.7 GB page cache, 1.45 GB shmem):

| Allocation | Reserved | Pss at 100 GiB | Grows with |
|---|---|---|---|
| st_stab, the record cache's slot table | 1 GiB | 2,078 MB (mempool 1,074, validator 708) | TL_V2_SLOTS |
| v2l_ar, delta layers | 16 GiB | 1,335 MB over 23 processes | workload; v2w_budget 2 GiB |
| a 1 GiB buffer the mempool process allocates (not identified) | 1 GiB | 1,072 MB | |
| v2x_cb, page index chunk images | 4 GiB | 1,016 MB (mempool 504, validator 206, the rest forks) | pages: the only O(state) one, ~0.4 GB a copy |
| split-mempool shared memory | 1 GiB | 882 MB | workload |
| v2_lv, bucket summaries (levels 0..D) | 16 GiB | 737 MB (mempool 360, validator 147) | buckets: ~0.36 GB a copy at D = 5 |
| st_sslab, slot records | 9.5 GiB | 639 MB | records touched |
| rs_mem, the RPC block store | 64 GiB | 588 MB (mempool) | blocks served; RS_CAP 6 GiB |
| v2w_buf, a WAL record | 1 GiB | 476 MB (validator) | the largest record |

- **The 100 GiB load fits the method now**: 16.2 GB peak against the 24 GiB
  cap, and nothing in the table grows with the dataset but the page index
  and the bucket summaries (about 0.4 GB a copy each at 100 GiB).
- **Against the uncapped run above** (2,646 cold and 2,692 warm tx/s on the
  NVMe box, cgroup peak 47.3 GB), disk2 is 1.7x faster. Most of that is the
  cap (no reclaim of a 32 GiB table), but the boxes' disks differ, so this
  section does not split it.
- **No read waits on the validator thread at 24G**, so ur_get_batch stays
  unwired. 30 s of the accounting run's cold phase, sampled every 10 ms:
  running 90.5%, sleeping 9.3%, in D 0.2%. Its switch-outs: fdatasync
  2,064, socket reads 1,246, page faults 193, file reads 43.
- Rust tempo at 100 GiB is unchanged: it cannot finish on a 2 h box (above).
- **Gate note:** GROUP=store failed on main before 177e2f74, at b10059bc
  among others: tests/store/build_store_load.sh's node_store_load build was
  rejected by tl0c (error 30). 177e2f74 fixed it; which commit broke it was
  not established.

## 100 GiB: no host for a Rust tempo baseline (2026-11-24)

Rust tempo's bloat100gf import does not finish inside a boxctl box (it
had run 3,131 s and written 449 GB when stopped, "100 GiB: bloat100gf
import and datadir on a box" above), so the baseline needs a host with
~1.2 TB free (dump 108 GB, datadir > 449 GB, the load's copy as much
again) for ~2.5 h (est.), on the same `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`
method. None was found:

- **boxctl**: keep_alive is at most 2 h (create_box and patch_box both
  refuse more), and the largest plan offered, m4-metal-large (EPYC 9254,
  377 GiB, two 3.5 TB disks), is the one the stage already used. No plan
  lives longer.
- **gak-9**: an Apple M1 Max laptop with 32 GB of memory, running macOS
  (inspect_hand). It is not the x86-64 Linux that tempo-reth 1.19.0 and the
  harness (cgroup v2 MEM_CAP, taskset) need.
- **verda-b300**: Linux, AMD EPYC Turin, 240 cores, 2 TB of memory and
  eight B300 GPUs. It was offline on 2026-11-24, so its free disk could not
  be read (inspect_hand reports no disk), and its last report shows an
  sglang inference server running. A benchmark there would share the host
  with that workload.
- **dev-georgios**: 96 GB free; nothing of other agents was deleted to
  make room.

So Rust tempo has no 100 GiB baseline beyond the unfinished import above.
It needs a Linux host with ~1.2 TB of free NVMe that stays up for 3 h, such as
verda-b300 once it is online with the disk and without its inference load,
or a longer-lived machine from outside boxctl.

## M2 stage 2: shared delta layers, the split mempool reader on them (2026-11-24)

Main 177e2f74 plus "feat(store): v2 delta layers in shared memory; readers
advance their view" (landed as 109811c7; measured as cb9bc83b, bundle `tl-m2g`), against
Rust tempo, by the method of "M2: forked merger, one root per block, layer
union" above: dev-georgios, bloat10gf, `CPUS=0-7`, `MEM_CAP=24G`,
`COLD=1`, 50,000 tx/s offered, 90 s cold then 90 s warm, N=3 rotated, each
run under `flock ~/rsb/heavy.lock`. TL_SPLITVAL is on through the disk2
bundle's launcher: the split mempool process ran over the shared layers
(the smoke's `mpool` line: 601,576 ready transactions put, 0 dropped). Load
averages (1 min) at the start of the disk2 runs: 11.6, 10.9, 6.8. Results:
`~/rsb/sd/results/m2-u-load-r{1,2,3}.jsonl`.

| Arm | Cold tx/s | Warm tx/s | Cold block p50 / p99 ms | Warm block p50 / p99 ms | Cold / warm read B per tx | Peak RSS GiB |
|---|---|---|---|---|---|---|
| Rust tempo | 33,479 [33,456-33,856] | 33,366 [33,079-34,365] | 311 / 1,006 | 318 / 819 | 544 / 238 | 0.3 |
| disk2 (u) | 9,157 [9,082-9,220] | 9,185 [9,118-9,231] | 394 / 587 | 395 / 562 | 1,689 / 118 | 20.3 |

- disk2 is at 27% of Rust's cold rate, from 16% for s1 (7eb4673d with
  TL_SPLITVAL=1: 5,403 / 5,362). The arms differ by more than stage 2: u also
  has main's changes since 7eb4673d, among them daee73f5 (incremental
  root-ahead) and 5888bbcc (a per-account storage index). No arm isolates
  stage 2 on the same base, so its own share is not measured.
- No node exited in the three loads or the smoke (load.sh's node_exit is
  empty, and the exit tracer saw no nonzero status). Peak RSS equals s1's,
  20.3 GiB.
- One 30 s smoke before the rounds: 9,483 cold / 8,231 warm.
## M3 roots: root-ahead's note pass and more workers (2026-11-24)

A profile of the disk2 validator at main be1d68e1 (bloat10gf, perf -g on
the main process, 30 s of the cold phase, 25,653 samples; that run did
4,347 cold and 4,372 warm tx/s, root_us p50 34 ms and p99 45 ms per block)
put `v2_root_pending` at 5.8% of the thread and root-ahead's own work on
the thread at 25.3%. Of that, `sd2_ahead` rescanned every listed slot
every 256 listings (sd2k_skip 8.3%), and `v2r_ah_go` planned the buckets
(15%). daee73f5 notes only the slots written since the last pass. One
profiled run at daee73f5 put `sd2_ahead`'s own share at ~1.8%, while
`v2r_ah_go` stayed at 16.9%. The same commit fixes a deadlock: the
parent sent ahead rounds without reading their answers until the root,
so with frequent passes both socket buffers filled and the parent and
every worker blocked in sendto. At most 4 rounds are now in flight per
worker.

N=3 on the REAL_STATE.md method (dev-georgios, bloat10gf, `CPUS=0-7`,
`MEM_CAP=24G`, `COLD=1`, txgen `tip20` at 50,000 tx/s offered, 90 s
cold then 90 s warm), four arms rotated under `flock ~/rsb/heavy.lock`.
Bundle `~/rsb/m3/tl-disk2-d5` (0.1.0-tempolang+daee73f51df5). Load
averages (1 min) at the start: Rust 6.84, 9.41, 15.46; defaults (R=8,
root-ahead) 8.32, 14.55, 3.06; `TL_V2_AHEAD=0` 10.20, 6.83, 5.11;
`TL_V2_ROOTW=12` 6.92, 7.22, 5.98. root_us is the node log's per-block
root time (`~/rsb/m3/rootus.py`), medians of the three runs' p50 / p99.

```
~/rsb/m3/loads5.sh   # per run: flock ~/rsb/heavy.lock ~/rsb/m3/load.sh s5-r<n>-<arm> <impl> TL_FRONT_DISK2=~/rsb/m3/tl-disk2-d5 [env]
```

| Arm | Cold tx/s | Warm tx/s | Cold / warm block p99 ms | Cold / warm read B per tx | root_us p50 / p99 ms |
|---|---|---|---|---|---|
| Rust tempo | 34,421 [34,254-34,864] | 33,163 [28,668-33,985] | 938 / 835 | 607 / 100 | |
| disk2, defaults | 4,691 [4,661-4,767] | 4,742 [4,466-4,764] | 424 / 427 | 4,415 / 317 | 17.3 / 48.6 |
| disk2, root-ahead off | 4,569 [4,551-4,580] | 4,620 [4,596-4,659] | 428 / 423 | 5,774 / 245 | 55.8 / 173.2 |
| disk2, R=12 | 4,607 [4,518-4,633] | 4,730 [4,710-4,753] | 427 / 423 | 4,242 / 1,099 | 19.0 / 48.3 |

- disk2 does 13.6% of Rust's cold rate and 14.3% of its warm. Block
  p50 is 305-322 ms in every disk2 run: the blocks are paced (the 300 ms
  cadence), not root-bound.
- Root-ahead cuts the root a block waits for to a third (p50 56 to 17 ms,
  p99 173 to 49 ms) and wins cold with ranges apart (+2.7%). Warm is +2.6%
  on the medians, but one default run (4,466) falls below off's range.
- R=12 does not beat R=8 (cold 4,607 against 4,691, ranges overlapping),
  so `V2R_DEF` stays 8.
- Next on the thread is root-ahead's planning (`v2r_ah_go`, ~17% of the
  thread in the daee73f5 profile).

## M3 roots: root-ahead's base kept per epoch (2026-11-24)

The commit after the note pass (store/v2_root.tl, "root-ahead plans a
bucket's base once per epoch") targets root-ahead's planning: in the
daee73f5 profile `v2r_ah_job` was 8.8% of the validator thread, of it
`v2r_overlay` 5.3% and `v2r_refs` 2.7%, redone for a hot bucket every
pass. The first plan of a bucket in an epoch now keeps the layers' leaves
of its range and its page refs, and later plans reuse them. Measured
against main 8ebe8272 without it, on the REAL_STATE.md method:
dev-georgios, bloat10gf, `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`, txgen
`tip20` at 50,000 tx/s offered, 90 s cold then 90 s warm, N=3 rounds of
three rotated arms under `flock ~/rsb/heavy.lock`. Bundles
`~/rsb/m3/tl-disk2-m6` (8ebe8272) and `~/rsb/m3/tl-disk2-base` (8ebe8272
with the change). Load averages (1 min) at the start: Rust 8.44, 9.39,
4.12; base cache 9.43, 9.88, 6.73; main 13.81, 7.10, 5.06.

```
~/rsb/m3/loads6.sh   # per run: flock ~/rsb/heavy.lock ~/rsb/m3/load.sh s6-r<n>-<arm> <impl> [TL_FRONT_DISK2=<bundle>]
```

| Arm | Cold tx/s | Warm tx/s | Cold block p50 / p99 ms | Warm block p50 / p99 ms | Cold / warm read B per tx | root_us p50 / p99 ms |
|---|---|---|---|---|---|---|
| Rust tempo | 33,561 [33,399-34,509] | 33,921 [33,112-34,043] | 306 / 1,136 | 311 / 782 | 535 / 117 | |
| disk2 8ebe8272 | 9,477 [9,427-9,533] | 9,442 [8,702-9,457] | 400 / 540 | 402 / 531 | 1,741 / 336 | 36.0 / 49.5 |
| disk2 8ebe8272 + base cache | 9,331 [9,317-9,499] | 9,390 [9,321-9,445] | 403 / 555 | 402 / 530 | 1,537 / 77 | 36.5 / 49.8 |

- Neutral: the base cache is 1.5% below main cold and 0.6% below warm on
  the medians, with the ranges overlapping in both phases, and the root a
  block waits for is the same (36 ms p50). It stays in, since nothing
  measured favors either.
- disk2 at 8ebe8272 does 28.2% of Rust's cold rate and 27.8% of its warm,
  up from 13.6% at daee73f5 ("M3 roots: root-ahead's note pass and more
  workers"), with the commits between (M2's shared layers among them),
  not this change. Blocks sit at the 400 ms p50 in every disk2 run.
- The per-block root rose from 17 ms (p50 at daee73f5) to 36 ms with
  blocks of about 3,800 transfers against about 1,500 then (est.: tx/s
  times the block interval); the next root cut is per-block work that
  grows with the block, not the planning this change touched.

## Disk2 record cache: a budget, emptied at quiet commits (2026-11-24)

The record cache (state.tl's tables, DISK_NODE.md 3.1) never freed a record,
so a disk2 node grew without bound under load. On bloat10gf the validator
held 2.2M records and the split mempool process 4.7M after 2x90 s (uring
thread). node/state_disk2_ev.tl adds a budget, TL_V2_CACHE_MIB (default
4096). Past it, the node empties the tables at the next commit with nothing
above the store's committed state: no block open, no overlay, no kept
layer, nothing listed, an empty journal. The table pages are dropped with
MADV_DONTNEED. The split mempool process does the same after moving its
view to the node's newest. Without such a commit the slabs fill as before
(exit 95). tests/node/state_disk2/run.sh runs two seeds with a 1 MiB budget
(2-4 evictions each), alike with full mode. A canary that evicts with
overlays live fails there.

Method as above: dev-georgios, `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`,
bloat10gf, txgen `tip20` at 50,000 tx/s offered, 90 s cold then warm,
every run under `flock ~/rsb/heavy.lock`, three rounds rotated (A, B,
Rust / B, Rust, A / Rust, A, B). A is main be40f53f
(0.1.0-tempolang+be40f53f8acd). B is A plus the budget, run at
`TL_V2_CACHE_MIB=256` so that it evicts within a 90 s phase. At the
default 4096 MiB nothing evicts on this load, and B runs A's paths plus one
budget check per commit.

| Arm | cold tx/s | warm tx/s | cgroup peak |
|---|---|---|---|
| Rust tempo | 33,954 [33,090-34,853] | 33,279 [32,448-33,639] | 23.04 GB |
| disk2 A (main be40f53f) | 9,288 [9,255-9,468] | 9,320 [9,303-9,349] | 16.65 GB [16.58-16.65] |
| disk2 B (+ budget, 256 MiB) | 8,944 [8,856-8,978] | 9,266 [9,133-9,305] | 15.71 GB [15.56-15.75] |

- Each B run evicted twice in the validator and twice in the mempool
  process, at 1.8-3.4M slot records, taking 13-46 ms each. (Unlinking each
  record took 41-371 ms for 0.4-1.2M records before the table pages were
  dropped whole.)
- B costs 3.7% cold, with no overlap; the hot set is read again after each
  eviction. Warm is 0.6% lower, with overlapping ranges. The cgroup peak is
  0.94 GB lower, with no overlap. Peak RSS falls from 5.09 to 4.79 GB in the
  validator and from 6.46 to 5.93 GB in the mempool process.
- What stays: st_stab, sized from the store (4 GiB at bloat10gf). It is
  fully resident again within seconds of an eviction (huge pages, random
  probes), so the table cap, not the record count, sets the floor. The
  uring thread's TL_V2_SLOTS cap should be sized from the budget
  (TL_V2_CACHE_MIB * 2^20 / 152 * 4/3 slots).
- Load averages (1 min) at the start: A 9.99, 5.60, 8.31; B 6.47, 3.31,
  5.91; Rust 8.38, 3.89, 8.51.

```
~/rsb/v2core/plan9.sh   # per run: flock ~/rsb/heavy.lock ~/rsb/v2core/rss.sh p9-r<n>-<arm> <bundle> [TL_V2_CACHE_MIB=256]; Rust via run-A.sh

## Disk2 at 177e2f74: the validator thread, and page-cache lookups by reference (2026-11-24, not landed)

A bloat10gf load profile of main 177e2f74's disk2 (one run, 9,285 cold /
9,307 warm tx/s; the bundle's default `TL_SPLITVAL=1` takes admission off
the validator thread, `node_intake` 0.4%), validator thread only:

| Share of the thread | What | Owner |
|---|---|---|
| 26.0% | root-ahead, `sd2_ahead` (`v2r_ah_plan` 15.5%, `v2r_ah_order` 6.3%) | M3 |
| 25.6% | execution, `hd_exec_tx`: the expiring-nonce precompile 14.4%, its slot misses (`hd_sload`) 12.2% | v2-core |
| 12.9% | slot misses' store reads, `v2_slot`: page get 6.0% (`pread` 2.5%, checksum 2.1%, the 4 KiB copy 1.4%), delta union 3.6%, keccak 1.4%, page find 1.1% | v2-core, M2 (union) |
| 11.2% | `pr_seal` | M2 |
| 9.8% | `state_root` (`st_persist_root`) | M3, M2 |
| 10.3% | keccak (generated code, callers not unwound) | spread |

The change: `v2_pref` verifies a page in the page cache and the lookups
(`v2_slot`, `v2_acct_rec`) read it there instead of copying it out
(`v2_pget` is `v2_pref` plus the copy), and `v2_slot` reuses the last
address's hash. Same method as above, A main 177e2f74, B the change, three
rounds rotated (A, B, Rust / B, Rust, A / Rust, A, B):

| Arm | cold tx/s | warm tx/s |
|---|---|---|
| Rust tempo | 32,892 [25,962-34,281] | 33,507 [33,199-34,093] |
| disk2 A (main 177e2f74) | 9,330 [9,317-9,475] | 9,369 [9,297-9,391] |
| disk2 B (+ lookups by reference) | 9,522 [9,339-9,722] | 9,543 [9,397-9,711] |

- B +2.1% cold and +1.9% warm at the medians, but the cold ranges overlap
  and the warm ones nearly touch, so it was not landed (local branch
  `wip/v2core-pref`, 937f928c).
- A 65,536-page cache (256 MiB, from 8,192) on top of B ran one bloat10gf
  load at 4,977 cold / 5,534 warm tx/s: every fork (merge, root workers)
  copies the page tables of what the process maps, and the cache's pages
  are written after each fork. Not pursued.
- Load averages (1 min) at the start: A 5.77, 9.18, 9.78; B 7.93, 7.93,
  4.48; Rust 12.61, 7.23, 5.68.

```
~/rsb/v2core/plan8.sh   # per run: flock ~/rsb/heavy.lock ~/rsb/v2core/run-{A,B}.sh load {reth,tempolang@disk2} p8-r<n>-<arm>
~/rsb/v2core/diag13.sh m2a TL_PERFMAP=1   # the profile
```

## M2 complete: the WAL's fdatasync on a syncer (2026-11-24)

"perf(store): disk2 M2: the WAL's fdatasync on a syncer process" (landed as
9066a0d5) against its parent 3eca9828 and Rust tempo, by the method of "M2
stage 2" above: dev-georgios, bloat10gf, `CPUS=0-7`, `MEM_CAP=24G`,
`COLD=1`, 50,000 tx/s offered, 90 s cold then 90 s warm, N=3 with Rust and
disk2 rotated, each run under `flock ~/rsb/heavy.lock`, TL_SPLITVAL on (the
disk2 launcher's default). Load averages (1 min) at the start of the disk2
runs: x 7.5, 8.9, 10.2; w2 9.3, 10.3, 15.9. Results:
`~/rsb/sd/results/m2-{x,w2}-load-r{1,2,3}.jsonl`.

| Arm | Cold tx/s | Warm tx/s | Cold block p50 / p99 ms | Warm block p50 / p99 ms | Cold / warm read B per tx | Peak RSS GiB |
|---|---|---|---|---|---|---|
| Rust tempo (w2's rounds) | 34,171 [32,609-34,177] | 33,741 [33,615-33,860] | 309 / 968 | 314 / 743 | 514 / 165 | 0.3 |
| disk2, 3eca9828 (x) | 9,162 [8,795-9,200] | 9,198 [8,995-9,249] | 392 / 632 | 394 / 533 | 1,798 / 42 | 20.3 |
| disk2, with the syncer (w2) | 9,251 [9,059-9,305] | 9,272 [9,252-9,512] | 391 / 575 | 392 / 537 | 1,825 / 120 | 20.7 |

- Throughput is within noise: +1.0% cold and +0.8% warm, with the ranges
  overlapping. The WAL's fdatasync was 3.3 ms a block at p50 and 4.9 ms at
  p90 on the main thread (strace over 20 s of a load at stage 2), against a
  ~390 ms block.
- The cold block p99 falls 9%, from 632 to 575 ms, with the ranges apart
  (627-634 against 560-579): the sync's tail (up to 356 ms in that strace)
  no longer lands on a block. The warm p99 does not move.
- Rust in x's rounds: 34,245 / 33,794. disk2 is at 27% of Rust's cold rate.
- No node exited in the six disk2 loads or the two smokes (x 9,079 / 9,252,
  w2 9,325 / 9,455).
- Where the main thread goes at 3eca9828 (perf over 30 s of x's cold
  phase, main thread only, 13,713 samples): node_propose 86% (pr_build 66%,
  of it root-ahead's sd2_ahead and v2r_ah_go 26% and 22%, and v2_slot reads
  13%; pr_seal 12%), node_finalized 11% (the finalization itself 3.7%, the
  merge's adoption 1.0%). Keeping each block's layer (sd2_keep) is 10%,
  most of it v2lu_add merging the layer into the union (7.9%).

## M3 roots: root-ahead planned by bucket groups (2026-11-24)

The commit after the base cache (4eca9e9f, store/v2_root.tl, "root-ahead
plans by bucket groups, no per-pass sort of every note") targets
root-ahead's planning. In the 4a3a503a profile the root itself was 10.2%
of the validator thread, and root-ahead's planning (`v2r_ah_go`) 23.2%:
`v2r_ah_order` (a sort of every note each pass) 5.9% and the plan's scan
4.9%. Each note now joins its owner's bucket group when it is noted, a
changed value marks only its group, and a pass plans the marked groups,
sorting only each group's notes. Measured against main 123e463e without
it, and main with root-ahead off (`TL_V2_AHEAD=0`), on the REAL_STATE.md
method: dev-georgios, bloat10gf, `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`,
txgen `tip20` at 50,000 tx/s offered, 90 s cold then 90 s warm, N=3
rounds of four rotated arms under `flock ~/rsb/heavy.lock`. Bundles
`~/rsb/m3/tl-disk2-m7` (123e463e) and `~/rsb/m3/tl-disk2-grp` (123e463e
with the change, as pushed in 4eca9e9f). Load averages (1 min) at the
start: Rust 6.42, 9.89, 9.62; groups 7.43, 9.25, 10.11; main 12.02, 8.50,
9.58; off 9.21, 9.41, 5.58. root_us is the root a block waits for, from
the node log (`~/rsb/m3/rootus.py`).

```
~/rsb/m3/loads7.sh   # per run: flock ~/rsb/heavy.lock ~/rsb/m3/load.sh s7-r<n>-<arm> <impl> [TL_FRONT_DISK2=<bundle>] [TL_V2_AHEAD=0]
```

| Arm | Cold tx/s | Warm tx/s | Cold block p50 / p99 ms | Warm block p50 / p99 ms | Cold / warm read B per tx | root_us p50 / p99 ms |
|---|---|---|---|---|---|---|
| Rust tempo | 33,845 [33,176-35,147] | 33,389 [30,713-34,133] | 311 / 1,024 | 313 / 944 | 522 / 151 | |
| disk2 123e463e | 9,219 [8,056-9,246] | 8,798 [8,091-9,377] | 391 / 579 | 392 / 546 | 1,854 / 145 | 35.6 / 50.0 |
| disk2 123e463e + groups | 9,683 [9,673-9,855] | 9,629 [9,590-9,630] | 376 / 541 | 384 / 546 | 1,727 / 281 | 36.9 / 53.2 |
| disk2 123e463e, TL_V2_AHEAD=0 | 9,061 [9,061-9,163] | 8,962 [8,838-9,264] | 392 / 560 | 395 / 543 | 1,713 / 243 | 143.9 / 198.3 |

- Groups beat main: +5.0% cold and +9.4% warm on the medians, with the
  ranges apart in both phases (groups' slowest run above main's fastest).
  Main's third run (s7-r3-main, the slowest: 8,056 cold, read 2,721 B per
  tx, cold p99 820 ms) overlapped another load on the box; without it
  the gap is still 4.6% cold (9,246 best main against 9,673 slowest
  groups). Cold blocks go from 391 to 376 ms at p50.
- The root a block waits for is the same (36-37 ms p50), as expected:
  the change moves planning cost off the validator thread between roots,
  not the root.
- Root-ahead still pays at main: off is 1.7% below main cold and 1.9%
  above it warm on the medians, with the ranges overlapping in both
  phases, but its root is 4x longer (144 ms p50 against 36 ms). Off does
  not win either phase with the ranges apart, so the default stays on.
- Against Rust: disk2 with groups does 28.6% of Rust's cold rate and
  28.8% of its warm. Rust's root time is not in its logs on this method,
  so there is no root comparison. Since then, d8630e8c (root workers
  take ahead bases as readers) and ccdfa3db (disk2 M3: root-ahead
  planned by a planner process) landed; their own N=3 runs follow.

## Disk2's validator thread at ~9k tx/s: no read waits (2026-11-24)

Whether the validator thread waits on page reads now that disk2 runs about
9k tx/s on bloat10gf (lead, 2026-11-24 12:15 HST: wire store/uring.tl's
`ur_get_batch` into v2's read path only if pread and page-fault waits pass
~5%).

- Method as above: dev-georgios, bloat10gf, `CPUS=0-7`, `MEM_CAP=24G`,
  `COLD=1`, txgen `tip20` at 50,000 tx/s offered, 90 s cold then warm,
  each run a fresh import under `flock ~/rsb/heavy.lock`. Main 5e5402f3
  (0.1.0-tempolang+5e5402f367f0-dirty; the dirty file is
  scripts/storage/stage100.sh, which the bundle does not include). N=3.
  Load averages (1 min) at the start: 7.87, 14.95, 12.20.
- The profile: from 75 s after the node answers (the cold phase), for
  30 s, the validator thread's state and wait channel every 10 ms, and its
  fault counts and schedstat (run and runqueue time) at both ends. perf was
  off: attaching `perf -g` to the thread roughly halves disk2's rate on
  this load (m3's and intake's perf-profiled runs on main also did ~4.6k).

```
PROFILE_PERF=0 sh scripts/storage/stage100.sh import tempolang@ur   # SD=~/rsb/sd DS=bloat10gf, TL_FRONT_UR=<bundle>
PROFILE_PERF=0 sh scripts/storage/stage100.sh load tempolang@ur     # x3
```

| Run | Cold / warm tx/s | Running | Sleeping | In D | Of D: page reads (folio_wait) / journal (jbd2) | Major faults |
|---|---|---|---|---|---|---|
| q1 | 8,814 / 8,710 | 81.0% | 18.2% | 0.9% | 0.3% / 0.5% | 0 |
| q2 | 8,889 / 9,310 | 82.2% | 17.3% | 0.5% | 0.1% / 0.3% | 0 |
| q3 | 8,895 / 8,662 | 82.2% | 17.1% | 0.7% | 0.4% / 0.3% | 0 |

- **No read waits: `ur_get_batch` stays unwired.** The thread waits on a
  page read 0.1-0.4% of the window and takes no major fault. Its reads
  are page-cache hits through pread, which count as running (the 177e2f74
  profile above puts pread at 2.5% of its CPU). It sleeps 17-18% of the
  window, 14-15% of it in poll (waiting for work). Its runqueue time
  (schedstat) is 1.7-1.9 s of the 30 s, about 6%: CPU contention on the
  shared host, not I/O.
- **The record cache's slot cap is no longer a halt.** Eviction (98f29132,
  v2-core) empties the tables at a quiet commit once they pass
  `TL_V2_CACHE_MIB` (4096) or 3/4 of a table's records. With
  `TL_V2_SLOTS` at 67,108,864, 3/4 is ~50M slot records (7.6 GB at 152 B),
  past the 4 GiB budget, so the byte budget fires first. Sizing the slot
  count from the budget as v2-core proposed (37.7M) gives the same 1 GiB
  table, because the table rounds up to a power of two, so v1_sizes is
  unchanged. The node still halts (exit 95) only if the slabs fill with
  no quiet commit.
- **d8630e8c measured half rate.** Seven loads at main d8630e8c on
  this host (four perf-free) did 3,802-4,450 cold tx/s, with the thread
  50-54% asleep in a socket receive. d8630e8c and ccdfa3db were reverted in
  5e5402f3 (see "Rerun at main d8630e8c" at the top). Those runs are not
  in the table.

## M3 roots: reader-worker bases regressed, reverted (2026-11-24)

d8630e8c (store/v2_root.tl, "root workers take root-ahead bases as readers
of the node's view") moved each ahead bucket's base (the delta layers'
leaves of its range and its pages) from the validator thread to the root
workers, which became readers of the node's view. In the profiled runs it
did what it aimed at on the thread and halved the rate: root-ahead went
from 19.05% of the validator thread (p5 at 99f2a153, `v2r_ah_job` 13.61%:
`v2l_leaves` 6.87%, `v2r_refs` 2.39%, `v2r_ov_merge` 1.69%; notes 3.50%)
to 7.58% (p6 at d8630e8c: notes 4.18%, `v2r_ah_go` 2.43%), while cold
tx/s went from 9,766 (p5) to 4,582 (p6), one run each with perf attached.
The N=3 runs below confirm it. d8630e8c and ccdfa3db (the planner process,
which runs only over d8630e8c's reader workers) were reverted on main in
5e5402f3, whose source is 99f2a153's. Method as in the sections above:
dev-georgios, bloat10gf, `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`, txgen
`tip20` at 50,000 tx/s offered, 90 s cold then 90 s warm, N=3 rounds of
three rotated arms under `flock ~/rsb/heavy.lock`. Bundles
`~/rsb/m3/tl-disk2-p5` (99f2a153, the revert's source) and
`~/rsb/m3/tl-disk2-rdr` (d8630e8c). Load averages (1 min) at the start:
Rust 10.74, 10.00, 13.68; 99f2a153 13.81, 15.08, 16.52; d8630e8c 9.67,
11.90, 11.44.

```
~/rsb/m3/loads8.sh   # per run: flock ~/rsb/heavy.lock ~/rsb/m3/load.sh s8-r<n>-<arm> <impl> [TL_FRONT_DISK2=<bundle>]
```

| Arm | Cold tx/s | Warm tx/s | Cold block p50 / p99 ms | Warm block p50 / p99 ms | Cold / warm read B per tx | root_us p50 / p99 ms | Txs per block p50 | CPU s |
|---|---|---|---|---|---|---|---|---|
| Rust tempo | 31,355 [30,767-33,343] | 31,230 [30,577-33,352] | 311 / 922 | 317 / 821 | 566 / 156 | | | 1,286 |
| disk2 99f2a153 (= 5e5402f3) | 8,783 [8,557-8,876] | 8,601 [8,413-8,861] | 392 / 576 | 391 / 548 | 1,796 / 278 | 38.7 / 53.4 | 3,592 | 674 |
| disk2 d8630e8c | 4,027 [3,998-4,100] | 3,918 [3,853-4,056] | 392 / 1,493 | 401 / 1,484 | 3,736 / 376 | 22.2 / 42.8 | 1,608 | 970 |

- d8630e8c does 45.8% of its parent's cold rate and 45.6% of its warm,
  with the ranges far apart (its fastest run, 4,100, is under half the
  parent's slowest, 8,557). Against Rust: the parent does 28.0% of Rust's
  cold rate and 27.5% of its warm; d8630e8c 12.8% and 12.5%.
- What was measured: the node used 44% more CPU (970 s against 674 s on
  the medians, 8 CPUs for both), blocks carried half the transactions
  (1,608 against 3,592 at p50) at the same 392 ms block p50, cold reads
  doubled (3,736 against 1,796 B per tx), and the block p99 went from
  576 to 1,493 ms (the wait for a block's root work at p99 from 0.44 to
  1.34 s in the node log). The root itself got shorter (22 ms p50, from
  39 ms) because each block is smaller.
- Likely cause, not isolated by a run: with eight root workers on eight
  CPUs, the workers' extra work starves the validator thread. They take
  every hot bucket's base again on each pass, reading its pages and the
  layers' leaves, where the node kept a bucket's base once per epoch
  (78b3b9cf), and they move their views. The thread's own profile share
  fell, but its CPU time did not stay its own.
- Any later version must keep the per-epoch base cache (or take the base
  once per bucket and epoch in the workers), and pass a load run against
  its parent before it lands.

## Disk2: the delta-layer union merged by galloping (2026-11-24, landed as d5a93381)

store/v2_delta.tl's v2lu_add merged every appended layer into the union of
the live layers with a two-way merge, one comparison per union entry. The
change (branch m2-union, a4c1093a; d9703e3a with docs) gallops to each
layer entry and copies the union's runs between them in bulk. On a main
thread profile of 99f2a153 (perf over 30 s of a bloat10gf load, main thread
only, 4,548 samples) the merge was 15.0% of the thread: it is most of
sd2_keep (16.7%) and of pr_seal (18.8%), which reach it through
v2_keep_root -> v2l_append.

Same method as above (dev-georgios, `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`,
N=3 with Rust rotated, `flock ~/rsb/heavy.lock`), y = main 99f2a153, z =
y plus the change:

| Arm | Cold tx/s | Warm tx/s | Cold block p99 ms | Node CPU s (whole tree, both phases) |
|---|---|---|---|---|
| Rust tempo (z's rounds) | 31,490 [30,355-31,781] | 31,790 [31,677-32,051] | 993 | - |
| disk2 y (main) | 8,350 [7,616-9,242] | 8,303 [8,042-9,489] | 629 [541-674] | 676 [663-687] |
| disk2 z (galloping) | 9,305 [9,179-9,326] | 9,184 [9,091-9,255] | 546 [541-552] | 697 [693-714] |

- Not landed: the ranges overlap. y's rounds 2 and 3 (8,350 and 7,616 cold)
  ran slow along with Rust's in the same session (30,757 and 31,711 against
  33,624), with other teams' loads on the host. y's round 1 (9,242 / 9,489)
  and the M2 arms at 9066a0d5 (9,251 / 9,272) match z, so z shows no
  throughput change.
- Neither throughput nor the node's total CPU moves. A shorter main thread
  cannot raise tx/s while intake caps the load near 9.5k tx/s (build-path's
  finding at eb9906b3: selection classifies fresh arrivals, cls_us ~50 ms).
  So the change waits for a main-thread profile of z, to show the merge's
  share fell, or for the intake cap to move.
- Landed as d5a93381 on CPU grounds: a main thread profile of z (same
  method as y's) puts v2lu_add at 3.8% of the thread (from 15.0%), sd2_keep
  at 6.6% (16.7%), pr_seal at 9.1% (18.8%) and v2m_adopt at 0.9% (3.7%), at
  unchanged throughput. The thread's largest parts left are sd2_ahead
  (20.4%, M3), v2_slot (14.7%) and node_finalized (11.7%).

## Selection's classification shipped from the admission process: no gain (2026-11-25)

build-path's sealer branch (bp2-sealer, `TL_V2_SEAL2=1 TL_WBTX=2048`)
reported the pool running dry on disk2 at ~9.5k tx/s, with selection
classifying fresh arrivals on the validator thread (cls_us). Branch
wip/intake-cls (node/pr_cls.tl, checked) has the split mempool process run
the same pr_classify on each new transaction and send the fields as a ready
record (type 4) ahead of it; the builder takes them instead of decoding and
re-encoding. `TL_CLS_SHIP=0` turns it off. A check build (`PR_CLS_CHK=1`:
the builder classifies as well and exits 62 on a difference; bloat10gf, 30 s
cold) compared 144,306 classifications with no difference.

Method: dev-georgios, bloat10gf, `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`,
50,000 tx/s offered, 90 s cold then warm, rotated, every run under
`flock ~/rsb/heavy.lock`; bundle `~/rsb/intake/v/tl-clssc` (bp2-sealer
00a8c80b plus the branch). Two rounds (the third was stopped: both pairs
already lost). Load averages at the start 6.6-17.8.

| Arm | Cold tx/s | Warm tx/s | cls ms per block | spv_pump ms per run |
|---|---|---|---|---|
| Rust tempo | 31,592, 31,213 | 31,372, 31,116 | | |
| sealer, shipping off | 9,423, 9,022 | 8,950, 8,715 | 4.4, 5.2 | 957, 970 |
| sealer, shipping on | 8,994, 8,676 | 8,334, 7,385 | 2.6, 2.7 | 1,828, 1,675 |

- Shipping loses: cold -429 and -346 tx/s, warm -616 and -1,330. Not landed;
  the branch stays.
- Classification was not the cap on this bundle: pr_preclassify already
  classifies most arrivals between blocks (1.25-1.35M of ~1.7M per run), so
  selection spent 4-5 ms per block on it, not ~50. Shipping cut that to
  ~2.6 ms but doubled the ready ring's records, and the validator thread's
  drain of them (spv_pump) went from ~960 to ~1,750 ms per run. The admission
  process was busier too (mp_busy 174.5 s to 186 s per run).
- The arms on main 8a035b20 plus the branch ran at ~3k tx/s (root 298 ms per
  block): that base carries d8630e8c, which halved disk2's load rate and was
  reverted in 5e5402f3 ("disk2 M3 reader-worker bases halved the load rate"),
  so they say nothing about shipping.

## Disk2 owner key filters for the expiring-nonce slot misses: neutral (2026-11-24, not landed)

A bloat10gf profile of main 2442318e's disk2 put 13.5% of the validator
thread in slot misses that go to the store, nearly all from the
expiring-nonce precompile: every transaction looks up a fresh hash under
the nonce owner (`tlg_nonce_get` -> `hd_sload` -> `v2_slot`). The change
(branch `wip/v2core-owner`, e6870375) keeps a Bloom filter per hot owner
(store/v2.tl `v2f_*`, 16 MiB each, four hashes from the hashed slot's
words). It holds every key of that owner in the pages, the delta layers and
the open staging, and every key staged afterwards is added. A miss the
filter rules out is answered absent with no layer lookup, index search or
page read. The nonce owner has more than 4,096 slot pages in the imported
datadir, so the filter is built 16 pages per miss and starts again when
the superblock generation changes. The filters run only in the store's
owner process. A check build (`V2F_CHECK=1`) looks up every "absent"
answer in full and halts if the key is there. It held through a bloat10gf
load with evictions, and the disk2 DST passed with the filter forced on.

One profiled run: 1.5M misses answered absent and `v2_slot` down from
13.8% to 10.8% of the thread. What remains is lookups of ring and seen
slots that the imported datadir does hold, which a filter cannot skip.

Same method as above (dev-georgios, `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`,
bloat10gf, 90 s cold then warm, every run under `flock ~/rsb/heavy.lock`,
three rounds rotated A, B, Rust / B, Rust, A / Rust, A, B). A is main
0d01aa6a, B the same plus the filters:

| Arm | cold tx/s | warm tx/s |
|---|---|---|
| Rust tempo | 31,104 [30,922-31,118] | 31,288 [31,274-31,303] |
| disk2 A (main 0d01aa6a) | 8,785 [8,588-9,071] | 8,686 [8,547-8,844] |
| disk2 B (+ owner key filters) | 8,802 [8,775-8,821] | 8,924 [8,798-8,994] |

- Cold +0.2% and warm +2.7% at the medians, with overlapping ranges in
  both phases, so it was not landed.
- The host was busy with other builders' runs throughout. Load averages
  (1 min) at the start: A 10.04, 11.29, 8.07; B 5.71, 11.25, 4.96; Rust
  9.49, 5.59, 12.23.
- Next: the slot reads that remain are of the ring's next entries, which
  the ring pointer makes predictable (`ring[ptr + k]`, then
  `seen[ring[ptr + k]]`), so they can be read ahead of the transactions
  that need them.

```
~/rsb/v2core/plan10.sh   # per run: flock ~/rsb/heavy.lock ~/rsb/v2core/rss.sh p10-r<n>-<arm> <bundle>; Rust via run-A.sh
```

## Disk2's poll idle and the block cadence: no win at 300 ms (2026-11-25)

The validator thread sleeps ~14% of the cold phase in poll ("validator thread
at ~9k tx/s" above). Its loop polls the network with a 0-20 ms timeout
when nothing is pending (drivers/sx_validator.tl), and the node log's P lines
put blocks ~400 ms apart against a build of 210-365 ms. That pointed at the
cadence wait, vg_pace_wait (VG_BLOCK_MS 400). Tested: the disk2 node at
`TL_BLOCK_MS=300` and at `TL_BLOCK_MS=0` (no pace wait) against main.

Method as above: dev-georgios, bloat10gf, `CPUS=0-7`, `MEM_CAP=24G`,
`COLD=1`, txgen `tip20` at 50,000 tx/s, 90 s cold then warm, every load
under `flock ~/rsb/heavy.lock`, one import, rounds rotated (A, B, C, Rust /
B, C, Rust, A / C, Rust, A, B). Bundle 0.1.0-tempolang+79da456a751b (main
79da456a). Load averages (1 min) at the start: A 16.52, 13.60, 10.46; B
10.04, 11.25, 8.71; Rust 9.49, 18.13, 10.02.

```
~/rsb/ca/plan.sh   # per load: flock ~/rsb/heavy.lock env [TL_BLOCK_MS=300|0] GROUP=ca-<tag> sh scripts/storage/run.sh bloat10gf load tempolang@ca (or reth)
```

| Arm | Cold tx/s | Warm tx/s | Cold block p50 / p99 ms | Warm block p50 / p99 ms | Cold / warm read B per tx |
|---|---|---|---|---|---|
| Rust tempo | 31,105 [30,835-31,802] | 31,684 [30,848-32,466] | 310 / 985 | 315 / 828 | 621 / 138 |
| disk2 A, main (400 ms) | 8,813 [8,590-8,833] | 8,846 [8,633-8,852] | 387 / 596 | 394 / 543 | 1,857 / 64 |
| disk2 B, `TL_BLOCK_MS=300` | 8,940 [8,824-8,940] | 8,776 [8,772-8,824] | 382 / 549 | 385 / 559 | 1,779 / 276 |
| disk2 C, `TL_BLOCK_MS=0` | none: no transaction included | | | | |

- **No win, so nothing landed.** B is +1.4% cold and -0.8% warm at the
  medians, with the ranges overlapping in both phases. Its block p50 stays at
  382-393 ms, like A's 377-390: a 300 ms cadence does not shorten the
  blocks. So the ~400 ms interval, and the thread's poll idle, are not set
  by the pace wait alone. What else holds the next proposal is not
  established (consensus's view change after finalization is the next
  suspect). This section did not confirm, from the node's own lines, that
  `T 300` reached B's node: the shared log directory interleaves other
  threads' loads.
- **C is not a configuration.** With no pace wait at all the node proposed
  13,296 blocks in 393 s, every one empty, and included none of txgen's
  transactions. Its last two rounds were dropped.
- disk2 is at 28% of Rust's cold rate on this host this evening (Rust ran
  ~31k here, against 34k earlier in the day).

## Disk2 build: the selection cap and where execution's time goes (2026-11-25)

One profiled run of disk2's default bundle at main af85b685 (dev-georgios,
bloat10gf, `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`, 50,000 tx/s offered, 90 s
cold; load average 12.4 at the start; 9,084 cold tx/s). perf -g of the
validator's main process for 30 s of the cold phase (75,929 samples),
symbols from `tlc build0 syms` of the bundle's source; `~/rsb/intake/q11.sh`,
`~/rsb/intake/fold.py`, `~/rsb/intake/cat.py`.

- **The time-fitted cap does not overestimate.** Of 237 blocks over 500
  transactions, 222 stopped at the cap, and the build took 329 ms on
  average against VG_BUILD_MS 300 (189 over it, 19 under 270). Blocks came
  every 400 ms (the cadence). The estimate runs slightly under, and
  the thread is full, so a larger cap would push the build further past the
  deadline, not fill blocks.
- **Execution (imp_execute1) is 44.4% of the thread, ~72 us per
  transaction.** Of it:

| Part | Share of execution |
|---|---|
| root-ahead on the node's thread (sd2_ahead, under st_dirty_s) | 31% |
| the block's root (st_persist_root) | 18% |
| store reads (v2_slot through sd2r_slot, 15%; the expiring-nonce ring's tlg_nonce_get, 25% inclusive, mostly reads) | ~25% |
| the transfer itself: handler, fees, TIP-20 precompile, receipts, write batch | ~25% |

- The transfer's own CPU is ~18 us per transaction. Its largest parts are
  fee pre/post (~4%), the transaction's signing hash (1.9%), receipts
  encoding (1.2%), the transactions/receipts trie (1.1%), warm precompiles
  (1.0%) and TIP-403 policy reads (0.9%), each a few ms per block. None of
  them would change a run by more than the host's noise.
- The largest piece on the thread is root-ahead's planning, ~79 ms of a
  329 ms build. build-path's bp2-sealer moves it off the thread
  (`TL_V2_SEAL2=1`: build 342 to 288 ms per block in its runs); with it, the
  next cuts are the block's root and the reads, M3's and v2-core's.

## M3 roots: root workers against the validator's CPUs (2026-11-24)

d8630e8c halved disk2's rate ("M3 roots: reader-worker bases regressed,
reverted"), and the first guess was CPU starvation: eight root workers on
the validator's eight CPUs. This run tests that on its own: d8630e8c at 4
and 6 root workers (`TL_V2_ROOTW`), against its parent 99f2a153 at 8 (the
default) and 4. Method as in the sections above: dev-georgios,
bloat10gf, `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`, txgen `tip20` at 50,000
tx/s offered, 90 s cold then 90 s warm, N=3 rounds of four rotated arms
under `flock ~/rsb/heavy.lock` (interleaved with other threads' runs).
Bundles `~/rsb/m3/tl-disk2-p5` (99f2a153) and `~/rsb/m3/tl-disk2-rdr`
(d8630e8c). Load averages (1 min) at the start: main8 6.50, 8.71, 9.97;
main4 10.01, 10.02, 11.10; rdr4 9.88, 13.60, 13.08; rdr6 8.25, 10.46, 7.26.

```
~/rsb/m3/loads10.sh   # per run: flock ~/rsb/heavy.lock ~/rsb/m3/load.sh s10-r<n>-<arm> tempolang@disk2 TL_FRONT_DISK2=<bundle> [TL_V2_ROOTW=4|6]
```

| Arm | Cold tx/s | Warm tx/s | Cold block p50 / p99 ms | Warm block p50 / p99 ms | Cold / warm read B per tx | root_us p50 / p99 ms | Txs per block p50 | CPU s |
|---|---|---|---|---|---|---|---|---|
| 99f2a153, 8 workers | 8,848 [8,495-9,239] | 8,767 [8,301-8,904] | 389 / 584 | 390 / 549 | 1,925 / 154 | 38.9 / 54.2 | 3,770 | 680 |
| 99f2a153, 4 workers | 7,704 [7,605-8,078] | 7,752 [7,542-7,856] | 392 / 584 | 392 / 512 | 1,970 / 90 | 35.1 / 47.2 | 3,201 | 604 |
| d8630e8c, 4 workers | 3,918 [3,887-3,969] | 3,899 [3,830-3,945] | 398 / 1,328 | 400 / 1,341 | 4,014 / 795 | 25.9 / 37.4 | 1,930 | 606 |
| d8630e8c, 6 workers | 4,158 [4,130-4,235] | 4,139 [4,102-4,216] | 402 / 1,385 | 399 / 1,396 | 3,774 / 286 | 22.4 / 39.6 | 2,011 | 824 |

- Starvation is not the cause. d8630e8c at 4 workers used the same CPU as
  its parent at 4 (606 s against 604 s) and did half its rate (3,918
  against 7,704 cold); at 6 workers it is no better (4,158). Its blocks
  still carry half the transactions, its block p99 stays near 1.3 s and
  its cold reads near 4 KB per transaction, at any worker count.
- What d8630e8c still changes at any count: its workers hold reader
  slots, and an idle worker moves its view only at an ahead round, so its
  pins can hold old views and pages the node would otherwise free; the
  extra reads per transaction fit that, but no run here isolated it.
- 99f2a153 is faster at 8 workers than at 4: 14.8% cold and 13.1% warm,
  ranges apart. The default stays 8.

## M3 roots: bucket bases kept across layers, shared with the workers (2026-11-24)

The retry after the revert (branch `wip/m3-base-epochs`, 753edbae, on top
of bddfdbd4) keeps a bucket's base across finalized blocks: a layer
appended no longer drops the kept bases, which are extended at their next
plan with the new layers' leaves, and the kept layer leaves sit in shared
memory so an ahead job names its slice and the worker merges it. In its
profile (p8-kb, one run with perf, 8,593 cold tx/s) root-ahead is still
18.46% of the validator thread (p5 at 99f2a153: 19.05%; p6 at d8630e8c:
7.58%), `v2r_ah_go` 13.87% and `v2r_ah_job` 12.95% (p5: 13.61%). Fresh base
reads halved (`v2l_leaves` 6.87% to 3.21%, `v2r_refs` 2.39% to 1.12%,
`v2r_ov_merge` gone), but extending a kept base each block costs 5.82%
(`v2r_ll_ext`, which copies the kept leaves and merges the new layer's
over them). N=3 against main bddfdbd4 and Rust, method as above; bundles
`~/rsb/m3/tl-disk2-bdd` (bddfdbd4) and `~/rsb/m3/tl-disk2-kb` (753edbae).
Load averages (1 min) at the start: Rust 11.90, 4.54, 10.28; bddfdbd4
10.81, 10.91, 17.02; kb8 19.56, 10.33, 11.21; kb6 11.40, 4.35, 17.99; kb4
4.00, 4.23, 7.49.

```
~/rsb/m3/loads11.sh   # per run: flock ~/rsb/heavy.lock ~/rsb/m3/load.sh s11-r<n>-<arm> <impl> [TL_FRONT_DISK2=<bundle>] [TL_V2_ROOTW=6|4]
```

| Arm | Cold tx/s | Warm tx/s | Cold block p50 / p99 ms | Warm block p50 / p99 ms | Cold / warm read B per tx | root_us p50 / p99 ms | Txs per block p50 | CPU s |
|---|---|---|---|---|---|---|---|---|
| Rust tempo | 30,984 [30,821-31,491] | 31,309 [28,958-31,377] | 310 / 1,036 | 315 / 847 | 580 / 95 | | | 1,297 |
| disk2 bddfdbd4 | 8,808 [7,996-8,972] | 8,804 [7,886-8,854] | 390 / 606 | 392 / 563 | 1,915 / 183 | 39.2 / 55.2 | 3,698 | 687 |
| 753edbae, 8 workers | 8,575 [8,569-8,587] | 8,548 [8,515-8,622] | 388 / 564 | 390 / 540 | 1,865 / 150 | 38.0 / 53.6 | 3,705 | 691 |
| 753edbae, 6 workers | 8,547 [8,529-9,125] | 8,548 [8,366-8,555] | 386 / 579 | 387 / 559 | 1,792 / 241 | 37.4 / 56.4 | 3,679 | 685 |
| 753edbae, 4 workers | 7,329 [7,317-7,474] | 7,305 [7,295-7,362] | 387 / 584 | 388 / 587 | 2,254 / 185 | 34.3 / 47.8 | 3,100 | 605 |

- Not landed: no arm beats bddfdbd4 with the ranges apart. At 8 workers
  the retry is 2.6% below it cold and 2.9% warm on the medians, ranges
  overlapping (bddfdbd4's third run, at a 17.02 load average and 3,065
  read B per tx, is its slowest); at 4 workers it is 16.8% below. Its
  root is the same (38 ms p50) but its root maximum rose (115-135 ms
  against 57-71 ms).
- disk2 at bddfdbd4 does 28.4% of Rust's cold rate and 28.1% of its warm.
- What it shows: after the revert, root-ahead's cost on the validator
  thread is its planning (`v2r_ah_go`, 13.9%), not the bases; keeping
  bases moves the cost into extending them. The branch stays as it is.

## M3 roots: account buckets built in the storage round (2026-11-25)

Branch `wip/m3-acct-overlap` (73107adb, on main 7512d8a7) builds every
account trie bucket that no account with staged slots is in during the
storage round, since those leaves are final once the staged accounts are
prepared. Only the buckets of the slot owners (txgen's tokens and the
ring) wait for a second, short round after the storage roots. It also
adds `TL_V2_RSTAT=1`, a line on stderr every 64 roots with each root
phase's mean per root. Method as in the sections above: dev-georgios,
bloat10gf, `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`, txgen `tip20` at 50,000
tx/s offered, 90 s cold then 90 s warm, N=3 rounds of three rotated arms
under `flock ~/rsb/heavy.lock`. Bundles `~/rsb/m3/tl-disk2-b75` (7512d8a7)
and `~/rsb/m3/tl-disk2-ao` (73107adb, run with `TL_V2_RSTAT=1`). The box was
busy throughout: load averages (1 min) at the start were Rust 11.33,
20.36, 20.45; 7512d8a7 19.23, 19.50, 14.20; 73107adb 20.57, 12.55, 6.86.
The Rust arm alone ranged 17,549 to 26,965 cold.

```
~/rsb/m3/loads12.sh   # per run: flock ~/rsb/heavy.lock ~/rsb/m3/load.sh s12-r<n>-<arm> <impl> [TL_FRONT_DISK2=<bundle>] [TL_V2_RSTAT=1]
```

| Arm | Cold tx/s | Warm tx/s | Cold block p50 / p99 ms | Warm block p50 / p99 ms | Cold / warm read B per tx | root_us p50 / p99 ms | Txs per block p50 | CPU s |
|---|---|---|---|---|---|---|---|---|
| Rust tempo | 20,877 [17,549-26,965] | 26,935 [25,517-30,510] | 314 / 1,125 | 314 / 991 | 5,764 / 3,019 | | | 1,149 |
| disk2 7512d8a7 | 7,622 [7,093-7,951] | 6,437 [4,956-6,786] | 391 / 583 | 390 / 750 | 3,279 / 1,972 | 37.4 / 58.6 | 2,996 | 638 |
| disk2 73107adb | 8,382 [7,380-9,230] | 7,691 [6,465-8,012] | 388 / 571 | 396 / 634 | 2,402 / 2,228 | 38.3 / 59.2 | 3,422 | 669 |

- Not landed: the medians favor 73107adb (+10.0% cold, +19.5% warm), but
  the ranges overlap in both phases on a loaded box (its slowest cold
  run, 7,380, is under main's fastest, 7,951), and the phase split below
  shows it cannot be the cause.
- Where a block's root goes in the node (73107adb, the 22 full 64-root
  windows of the three runs, medians [min-max] per root): v2_root_pending
  before the roots (the staged sort and the staged accounts' prep) 6.6
  ms [2.9-7.1]; planning the storage jobs (and the early account
  buckets) 6.4 ms [3.3-7.0]; the first round 1.7 ms [1.2-2.8], short
  because root-ahead built most buckets; applying the storage results,
  fixing the levels above them and the storage roots 9.9 ms [5.7-10.9];
  the account trie afterwards 0.04 ms; all of v2r_roots 18.2 ms
  [11.1-20.1]. With v2_root_pending at about 25 ms, the rest of the
  node's 38 ms root_us is its receipts root and staging the block's
  records (`sd2_stage`).
- So the account trie's tail is not where the root goes: what follows the
  storage round costs 0.04 ms with the overlap, and the account round it
  replaced is at most the first round's 1.7 ms. The next root cuts are
  the storage apply and fixes (9.9 ms, serial on the validator thread),
  the staged sort and prep (6.6 ms) and planning (6.4 ms).

## Disk2's ~385 ms between proposals: build plus finalization, no wait (2026-11-25)

What sets the gap between a lone disk2 validator's proposals on bloat10gf.
`TL_TRACE=1` makes the node print a microsecond line per stage of each
view: b (node_propose called), p (proposal sent), n and k (our notarize and
finalize votes), f (finalization seen) and c (committed). A diagnostic bundle
also printed every poll of the validator loop that may sleep, with its
timeout (o / i: drivers/sx_validator.tl's np_poll; not landed). Each run
wrote its node's stdout to its own file, headed by the settings it saw.

- dev-georgios, the method above, main a5aec7fa (t1, t2) and a5aec7fa plus
  the poll lines (t3), one load each under `flock ~/rsb/heavy.lock`. Load
  averages (1 min) at the start: 17.15, 11.75, 15.39. Their rates (8,585 /
  7,459, 6,642 / 6,940 and 6,845 / 5,589 tx/s, cold / warm) are low for this
  host: with tracing on and the host loaded, they are not throughput results.
- Per loaded view (more than 2,500 transactions in it and the next), in ms,
  median [p10-p90], t1 (353 views) and t3 (215):

| Stretch | t1 | t3 |
|---|---|---|
| build: b(v+1) to p(v+1) | 322 [268-369] | 331 [288-382] |
| p(v) to our notarize n(v) | 7.4 [6.7-8.7] | 7.6 [6.9-9.3] |
| p(v) to f(v-1) | 9.0 [8.1-13.3] | 9.1 [8.5-13.1] |
| f(v-1) to c(v-1): the commit | 18.9 [15.3-27.1] | 18.9 [15.7-27.5] |
| c(v-1) to b(v+1) | 16.0 [3.0-21.8] | 16.1 [6.1-19.7] |
| gap: p(v) to b(v+1) | 43.5 [30.8-72.5] | 44.1 [36.9-80.2] |
| polls that may sleep, b(v+1) to p(v+1) | | 0 |

- **No wait sits between two loaded proposals.** The node calls
  node_propose once per loaded view and builds at once. The loop does not
  poll between the commit and the next build. The ~44 ms gap is work on the
  validator thread: the finalize vote and certificate for the view before
  (9 ms), its commit (19 ms), and 16 ms after the commit before consensus
  calls node_propose (the rest of node_finalized after its c line, then
  sx_step). Removing it means moving the finalization of v-1 off the
  thread while v+1 builds (DISK_NODE.md 6, M2 and v2-core's finalize path),
  not a timer change.
- **The "14% in poll" above was the profile window, not the load.** In t3
  the thread slept 14.0% of the stretch from the first to the last loaded
  view, and 92% of that sleep was in views with few or no transactions:
  between the cold and warm phases, node_propose returns early on the
  cadence (vg_pace_wait) and the loop polls 20 ms between tries. The
  section above sampled 30 s from 75 s after the node answered, which runs
  past the 90 s cold phase into that drain. Within loaded views the thread
  does not poll.
- `TL_BLOCK_MS=300` reached t2's node (its header and 332 P lines with
  pace_ms). Loaded views built 296 ms against t1's 321, and the gap stayed
  44 ms (t2's gap median 43.9 [37.6-88.0]). This is why the 300 ms cadence
  above did not move the rate.

## M3 roots: staged sort by radix (2026-11-25)

The node's root phase split ("M3 roots: account buckets built in the
storage round") put 6.6 ms a root in v2_root_pending before the roots: the
staged sort and the staged accounts' prep. Branch `wip/m3-rsort` (3ca82ee7)
replaces v2_sort_staged's merge sort with a stable LSD radix sort on a
64-bit key prefix (slots: the owner's first 4 bytes, then the slot's;
accounts: the first 8 bytes), skipping a pass whose digits are all equal,
then puts each run of equal prefixes in full order (insertion with
v2_cmp_id). The order is the merge sort's, which stays for counts under 64.
Method as in the sections above: dev-georgios, bloat10gf, `CPUS=0-7`,
`MEM_CAP=24G`, `COLD=1`, txgen `tip20` at 50,000 tx/s offered, 90 s cold
then 90 s warm, N=3 rounds of three rotated arms under
`flock ~/rsb/heavy.lock`, each run started only once the 1-minute load
average was under 12 (`~/rsb/m3/loadq.sh`: it waited 60 s once and 90 s
once). Load averages (1 min) at the start: Rust 6.86, 11.77, 9.39; main
6260dc88 11.17, 7.71, 8.09; radix 6.56, 7.06, 8.92. Bundles
`~/rsb/m3/tl-disk2-626` and `~/rsb/m3/tl-disk2-rs`.

```
~/rsb/m3/loads13.sh   # per run: flock ~/rsb/heavy.lock ~/rsb/m3/loadq.sh s13-r<n>-<arm> <impl> [TL_FRONT_DISK2=<bundle>]
```

| Arm | Cold tx/s | Warm tx/s | Cold block p50 / p99 ms | Warm block p50 / p99 ms | Cold / warm read B per tx | root_us p50 / p99 ms | Txs per block p50 | CPU s |
|---|---|---|---|---|---|---|---|---|
| Rust tempo | 25,375 [23,289-29,441] | 29,083 [14,102-30,130] | 316 / 1,133 | 316 / 782 | 3,574 / 1,066 | | | 1,185 |
| disk2 6260dc88 | 8,877 [8,332-9,081] | 8,795 [8,195-9,211] | 385 / 574 | 396 / 532 | 2,789 / 165 | 39.3 / 55.6 | 3,743 | 694 |
| disk2 radix sort | 9,038 [8,507-9,752] | 9,086 [9,063-9,132] | 380 / 602 | 391 / 537 | 2,708 / 109 | 35.1 / 51.8 | 3,871 | 692 |

- The root a block waits for is 4.2 ms shorter at p50 (10.7%), with the
  ranges apart (the radix sort's slowest, 35.7 ms, under main's fastest,
  39.3 ms), and 3.8 ms at p99. Throughput is 1.8% higher cold and 3.3%
  warm on the medians, ranges overlapping. Landed in 5fcbcccf
  ("perf(store): disk2 M3: the staged sort by radix").
- disk2 does 35.6% of Rust's cold rate and 31.2% of its warm on the
  medians. Rust's own runs swung 23.3k-29.4k cold and 14.1k-30.1k warm.
- The one-process root bench (`~/rsb/m3/rb4.log`, 12 blocks of 7,400 slots
  and 3,700 accounts, R=8) showed no difference (b3: 21.9 and 23.7 ms a
  block with ahead plans; main b1: 24.1 and 21.7). Its datadir holds 19
  accounts with storage, so its staged accounts barely sort; the node's
  blocks stage about 3,800 accounts.
- Next: the root's copies and reused buckets (wip/m3-plan, s14), and
  planning (6.4 ms).

## M3 roots: the root's copies and reused buckets (2026-11-25)

Two cuts on the validator thread's root, stacked on main 6260dc88 (branch
`wip/m3-plan`, eaa3ed53, which does not hold the radix sort): the apply and
fixes copy a branch's hash reference and a bucket's summary by words and
once (`wip/m3-fixcopy`, d32bfb1b), and a bucket root-ahead already built
gets a short job record and is applied straight from the ahead result,
without zeroing a 128-byte job and copying a 320-byte result (about 7,400 a
block). Method as "M3 roots: staged sort by radix": N=3 rounds of three
rotated arms, each run started below a 1-minute load of 12 (it waited 30
s once). Load averages (1 min) at the start: Rust 11.86, 6.08, 7.64; main
6260dc88 10.75, 10.04, 11.57; the cuts 11.53, 10.72, 10.73. Bundles
`~/rsb/m3/tl-disk2-626` and `~/rsb/m3/tl-disk2-pl2`.

```
~/rsb/m3/loads14.sh   # per run: flock ~/rsb/heavy.lock ~/rsb/m3/loadq.sh s14-r<n>-<arm> <impl> [TL_FRONT_DISK2=<bundle>]
```

| Arm | Cold tx/s | Warm tx/s | Cold block p50 / p99 ms | Warm block p50 / p99 ms | Cold / warm read B per tx | root_us p50 / p99 ms | Txs per block p50 | CPU s |
|---|---|---|---|---|---|---|---|---|
| Rust tempo | 28,949 [28,850-29,549] | 29,769 [28,783-30,384] | 318 / 1,094 | 320 / 792 | 2,114 / 2,276 | | | 1,289 |
| disk2 6260dc88 | 8,883 [8,503-9,045] | 8,858 [8,558-8,876] | 387 / 557 | 388 / 552 | 1,883 / 323 | 39.8 / 55.8 | 3,782 | 689 |
| disk2 6260dc88 + copies, reuse | 8,945 [7,075-8,996] | 8,613 [8,103-8,776] | 389 / 550 | 396 / 542 | 2,306 / 1,289 | 39.6 / 56.7 | 3,649 | 685 |

- Not landed: the root is the same (39.6 against 39.8 ms p50, ranges
  overlapping: 39.2-39.7 against 39.6-40.0) and warm throughput is 2.8%
  lower on the medians. The one-process root bench agrees: with ahead
  plans 23.6 and 22.6 ms a block (copies), 23.1 and 21.0 (both cuts),
  against 24.1 and 21.7 at main (`~/rsb/m3/rb4.log` b1, b4, b5).
- So word copies and the skipped job zeroing are not what the root's
  apply (9.9 ms) and planning (6.4 ms) cost; the time is in walking the
  levels and the hash messages (v2r_fix1, v2_sref) and in the staged
  leaves per bucket, which these cuts left as they were.
- disk2 at 6260dc88 does 30.7% of Rust's cold rate and 29.8% of its warm
  here; with the radix sort (5fcbcccf, "M3 roots: staged sort by radix")
  main's root is 35.1 ms.

## Disk2 on a bench box against dev-georgios: single-thread speed (2026-11-25)

Why disk2 loses more than Rust on bench boxes (bench thread: ~5.4k cold on
an m4-metal-large against ~8.8k on dev-georgios, while Rust drops 34k to
24k). The same commit, method and stage tracing on both hosts.

- Hosts: dev-georgios (AMD EPYC 4585PX, Zen 5, ext4 on md RAID1) and a
  boxctl m4-metal-large (bench box 22, FRA2: AMD EPYC 9254, Zen 4,
  one NUMA node, schedutil, boost on, kernel 6.8.0-151, ext4 on an md RAID0
  of two disks behind a PERC H755N). Both: main 7a7a2a09
  (0.1.0-tempolang+7a7a2a098c04), bloat10gf freshly imported under its own
  label, `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`, two loads each with
  `TL_TRACE=1` and the /proc thread sampler (`stage100.sh PROFILE_PERF=0`,
  30 s from 30 s after the node answers). The CPU clocks of CPUs 0-7 were read
  every second. dev-georgios under `flock ~/rsb/heavy.lock`, load averages
  (1 min) 9.72 and 13.65; the box 3.12 and 3.45.
- Calibration: one validator compile (`build-validator.sh seed/tlc`, single
  threaded) pinned to CPU 2, three times.

| | dev-georgios | m4-metal-large | box / host |
|---|---|---|---|
| Calibration (one core) | 210.9 s [210.4-211.7] | 252.8 s [252.7-252.8] | 1.20x slower |
| CPUs 0-7 under load (median) | 4,768-4,830 MHz | 4,050 MHz | 0.84x |
| Cold / warm tx/s | 7,870 / 8,713; 8,765 / 8,766 | 6,120 / 6,211; 6,158 / 6,242 | 0.70x cold (best runs) |
| Transactions per loaded block | 3,342; 3,443 | 2,633; 2,669 | 0.78x |
| Build b to p (median) | 326; 321 ms | 337; 337 ms | 1.04x |
| execution x / root_us / seal_us | 257 / 40 / 28; 249 / 40 / 27 ms | 270 / 43 / 30; 271 / 43 / 30 ms | |
| Build time per transaction | 97; 93 us | 128; 126 us | 1.34x |
| Gap p to b (finalization) | 47; 45 ms | 42; 43 ms | |
| Validator thread running / asleep / in D | 93.4 / 5.0 / 1.6%; 92.8 / 5.9 / 1.3% | 93.5 / 6.4 / 0.1%; 92.7 / 7.1 / 0.2% | |

- **What scales is the serial validator thread's single-core speed.** The
  build runs to its deadline on both hosts (~325-337 ms against
  VG_BUILD_MS 300 plus the seal), so a block holds as many transactions as
  the thread executes in that time. On the box each transaction costs 1.34x
  the time. The single-thread calibration is 1.20x slower and its cores run
  at 0.84x the clock, and the rest is likely memory latency (not measured).
  The thread is running 93% of the time on both and almost never waits on
  the disk (D 0.1-1.6%), so it is not I/O, the filesystem (ext4 on both
  here) or the import (fresh on both).
- **Rust loses less because it is parallel**: its node used ~3x disk2's
  CPU on the earlier boxes, spread over many threads. A slower core hurts
  disk2's one critical thread directly. That is DISK_NODE.md 6.3's
  continuous and parallel build (M6), not a host setting to fix.
- **Bench-box numbers are the comparable ones.** Box against box, disk2 is
  ~0.70x of its dev-georgios rate and Rust ~0.71-0.75x of its own (24k
  against 31-34k), so the ratio between them holds within a few percent.
  disk2 on this box (6,158 cold at 7a7a2a09) is above the bench thread's
  5,401 at 5f46c19d.
## A root right after kept-layer pops read a stale union (2026-11-25, fixed in 372bd4e5)

From 37f83d09 (Nov 24) until 372bd4e5, a pop of kept layers left the
delta-layer union stale until its next use through `v2lu_afind` or
`v2lu_slo`. `v2l_leaves`' account branch read the union directly, so a
root computed right after pops (node/state_disk2.tl `sd2_kdrop`, then a
root from staging) saw the popped layers' accounts and came out wrong.
tests/store/v2_dst.sh swept seeds 1-4 only; mode U fails at seed 6
(FAIL 69, 72) on every commit from 37f83d09 to 15740b8e, found while
testing the sealer's deferred keep.

No landed bench number ran through it. Pops happen only when a
finalization cannot use the bottom kept layer (sd2_kdrop) or on an
overlay switch to another fork. A lone validator on txgen's load makes
neither: a 90 s cold+warm run of the disk2 bundle (dev-georgios,
bloat10gf, wip/disk2-par 0d139e84 with its pop counters printed, session
p-g0) finalized 639 blocks, every one from its kept layer, with 0 pops.
The networked (4-validator) runs can fork, so a block finalized after an
overlay switch could have been rooted wrong. Such a root makes the
proposer's block fail its peers' verification, not slow it down.

v2_dst.sh now also runs a rotating block of seeds past 1..SEEDS for every
commit, taken from HEAD's hash and repeatable with `TL_V2DST_BASE=n`:
8 more for the kept-root modes (U, V, u) and 2 more for the WAL modes
(D, C, X), at buckets 2 and 0. That's 60 runs, about a minute on the
hosted Hand. The seed-6 U run stays as a fixed regression.

## Disk2 staging with the records' hashed keys: root time -27% (2026-11-25)

M3 measured `sd2_stage` (node/state_disk2.tl) at 12-16 ms of each ~38 ms
root. Part of that was hashing work the records had already done:
`v2_put_account`, `v2_del_account` and `v2_put_slot` hashed each address
and slot again, though state.tl's records hold both hashes (`ST_A_HKEY`,
`ST_S_HSLOT`). store/v2.tl now has hashed-key forms (`v2_sa_get_h`,
`v2_put_account_h`, `v2_del_account_h`, `v2_put_slot_hh`). The old calls
keep their signatures and hash, then call the new forms. `sd2_stage` passes
the records' hashes. The staged batch is the same byte for byte:
tests/node/state_disk2/run.sh and tests/store/v2_dst.sh pass.

Same method as above (dev-georgios, `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`,
bloat10gf, 90 s cold then warm, every run under `flock ~/rsb/heavy.lock`,
three rounds rotated A, B, Rust / B, Rust, A / Rust, A, B). A is main
42838b51, B the same plus the change. Root time is the node's
`root_us` over built blocks (its P lines) in each run's log:

| Arm | cold tx/s | warm tx/s | root_us mean per run |
|---|---|---|---|
| Rust tempo | 29,413 [29,127-29,527] | 30,053 [29,686-30,306] | |
| disk2 A (main 42838b51) | 9,277 [9,130-9,321] | 9,152 [8,836-9,162] | 10,550 / 8,158 / 7,481 |
| disk2 B (+ hashed keys) | 9,321 [9,272-9,817] | 9,240 [9,171-9,439] | 7,206 / 5,793 / 5,950 |

- Root time: every B run is below every A run. The medians are 5,950 against
  8,158 us (-27%), with no overlap. The median root (about 340 us) does not
  change: the gain is in the blocks that stage many records.
- Throughput +0.5% cold and +1.0% warm at the medians, with overlapping
  ranges: no loss.
- Load averages (1 min) at the start: A 13.32, 10.79, 14.61; B 11.31,
  15.61, 9.95; Rust 12.21, 6.00, 12.40.

```
~/rsb/v2core/plan11.sh    # per run: flock ~/rsb/heavy.lock ~/rsb/v2core/rss.sh p11-r<n>-<arm> <bundle>; Rust via run-A.sh
~/rsb/v2core/rootus.py    # root_us and seal_us per run from the node logs' P lines
```

## Disk2 expiring-nonce ring read ahead: slower (2026-11-25, not landed)

The expiring-nonce precompile causes three store misses per transaction on
disk2: `ring[ptr]` and `seen[ring[ptr]]` (both stored), and `seen[new
hash]` (absent). The owner key filters (see above, neutral alone) answer
the absent one. Branch `wip/v2core-nonce` adds reader processes, each with
a reader slot, forked once at open. They read the ring window
`ring[ptr .. ptr + 32768)` and the seen slots it names into shared tables
ahead of the node. A check build compared every value read ahead with the
store's and held under load with evictions.

- One reader lagged: about 5.3 s per 32k-entry window, against the 3.6 s
  the node takes to use one up at ~9k tx/s. Four readers still took ~4.2 s
  (each reloads the index on every merge adoption). The read-ahead served
  0.7-1.2M of about 3.5M stored-key misses.
- The readers compete with the node for its 8 CPUs (`CPUS=0-7`): smoke
  runs fell to 7,232-8,631 cold, against main's ~9,300.
- Two readers on M2's index-only reload (09ebed8a) ran 1,975 cold, and
  neither the filters' nor the reader's counters printed: that build is
  broken and was not pursued.
- A child forked per window (an earlier version) cost the node more in
  page-table copies and copy-on-write faults (kernel 12.6% of its thread,
  from ~7%) than it saved.

## Build bench: disk2's builder without txgen, RPC or intake (2026-11-25)

`scripts/storage/buildbench.sh` measures the disk2 builder's own cost per
block and per transaction: no txgen running beside the node, no RPC, no front
workers or admission.

- **What it runs.** A lone validator on a copy of an imported datadir, as
  load.sh starts it (regenesis to the one-validator devnet, bench-e2e.nu's
  argv) but without `--http`/`--ws`, so tempo's front gives the node a
  mempool file (the node input's `M <file>`). Once the node finalizes
  block 2, WARM + COUNT signed TIP-20 transfers (default 40,000 + 80,000; the
  mempool holds 131,072) go into that file at once. The node builds until
  five blocks in a row are empty.
- **The transfers.** txgen's tip20 preset (tempo's contrib/bench/txgen:
  random senders and recipients among 1,000 of txgen's mnemonic accounts,
  which generate-state-bloat funds, 4 tokens, pathUSD fees), from
  `txgen-tempo generate` with a fixed seed. The default `NONCE=protocol`
  (sequential nonces) is a fixed set, signed once per dataset (~1.5 s for
  120k) and reused by every round. `NONCE=expiring` matches the load's
  TIP-1106 transfers, but txgen caps their validity at 30 s, so they are
  signed each round and most expire before a disk2 node builds them
  (one round: 15,254 of 80,000 included). Use it only for short checks.
- **What it reports.** From the node's own P lines (node/val_glue.tl
  node_propose), for the blocks after the first WARM transfers (the warm-up:
  records loaded, and the builder's selection cap, propose.tl pr_selcap,
  which restarts low on an idle node and grows about 140 transactions a
  full block) with at least MIN_TXS (1,000) transactions: median
  transactions a block, build b, selection s and execution x ms, merge, root
  and seal ms, execution and build us per transaction, and the selection
  cap. As `axis build` JSON lines and a RESULT line.
- **What it excludes.** Intake and admission (the RPC front workers, the
  split mempool's checks), txgen's CPU on the host, the gap between blocks
  (finalization: "Disk2's ~385 ms between proposals" above), and the load's
  expiring-nonce precompile with protocol nonces.

```
export SD=~/rsb/sd TL_FRONT_BB=<disk2 bundle> CPUS=0-7 MEM_CAP=24G COLD=1 SB_CG_ROOT=... \
  TXGEN_TEMPO_BIN=<txgen>/release/txgen-tempo TXGEN_CPUS=8-15
sh scripts/storage/run.sh bloat10gf "import disk" tempolang@bb     # once
flock ~/rsb/heavy.lock sh scripts/storage/buildbench.sh tempolang@bb bloat10gf   # one round; ROUNDS=n
```

dev-georgios, bloat10gf, main be0a47b6 (0.1.0-tempolang+be0a47b6479d-dirty:
the dirty file is this script, outside the bundle), `CPUS=0-7`,
`MEM_CAP=24G`, `COLD=1`, three rounds, each under `flock
~/rsb/heavy.lock` (load averages 4.38, 3.80, 6.18), 12 measured blocks a
round:

| Per measured block, median of 3 rounds | NONCE=protocol |
|---|---|
| Transactions | 6,406 [6,177-6,447] (selection cap 6,447) |
| Build b | 270 ms [268-276] |
| Selection s | 10 ms [10-10] |
| Execution x | 243 ms [239-249] |
| Merge | 3.2 ms [3.1-3.4] |
| Root | 105 ms [105-106] |
| Seal | 6.9 ms [6.7-7.0] |
| **Execution per transaction** | **38.7 us [36.9-39.4]** |
| **Build per transaction** | **42.8 us [41.2-43.6]** |

- **Against the load.** Under txgen's load disk2 executes ~77 us per
  transaction (x ~250-270 ms over ~3,300 transfers, this thread's traces)
  and M2 reports ~61 us sequential. The bench's 38.7 us is the same builder
  without the expiring-nonce precompile and its ring slots (14.4% of the
  thread and 12.2% of slot misses in the 177e2f74 profile above), and with
  twice the transfers a block (6,400 against 3,300: the load's blocks are
  short because the RPC feeds at 50,000 tx/s offered and the validator also
  takes intake). Root is 105 ms a block, ~16 us a transaction, against ~40
  ms over ~3,300 (~12 us) under load: root-ahead covers less of a block
  that arrives all at once.
- **Use it for A/B of the build path.** Its rounds agree within 3-7% (one
  round ~65 s on dev-georgios, import excluded). Compare arms with the same
  NONCE and dataset. It is not a throughput claim.
- The first version fed a separate warm-up set and measured blocks while the
  selection cap was still ramping (blocks of ~1,300-1,500 transfers, ~210
  us each), and with protocol nonces its two sets collided at nonce 0.
  Both are fixed above.


### Correction: the bench built in a speculative child (2026-11-25)

The numbers above are not the build path a load takes. With the whole pool
present at once, the validator built nearly every measured block in its
forked speculative child (the P lines' `pre=1`, propose.tl pr_fork), whose
copy-on-write faults make it ~3x slower per transaction. txgen's loads never
take that path: every loaded block in six bloat10gf loads at main had
`pre=0`. buildbench.sh now runs with `TL_SPEC=0` (the node input's "P 0":
no speculative builds) unless TL_SPEC is set.

Same method, main a8d34062 (0.1.0-tempolang+a8d34062a643-dirty: the dirty
file is the script), six rounds under `flock ~/rsb/heavy.lock` (load
averages 13.88 and 9.75 at the start of the two sets of three), 5-6
measured blocks a round:

| Per measured block, median of 6 rounds | TL_SPEC=0 (as loads build) | the child (above) |
|---|---|---|
| Transactions | 14,114 [13,130-14,711] | 6,406 |
| Build b | 202 ms [194-217] | 270 ms |
| Selection s | 7.3 ms [6.5-8.0] | 10 ms |
| Execution x | 157 ms [150-169] | 243 ms |
| Merge | 2.8 ms [2.6-3.1] | 3.2 ms |
| Root | 20.8 ms [19.3-21.2] | 105 ms |
| Seal | 21.7 ms [20.4-23.0] | 6.9 ms |
| **Execution per transaction** | **11.4 us [11.1-11.6]** | 38.7 us |
| **Build per transaction** | **14.7 us [14.3-14.9]** | 42.8 us |

- The measured blocks are still growing (the selection cap ramps to ~14,700
  and the build ends at 194-217 ms, before the 300 ms deadline): they are
  the size the pool allows, not the deadline's.
- Against the load's ~77 us per transaction (x over ~3,300 transfers a block),
  the bench's 11.4 us leaves out the expiring-nonce precompile and its ring
  slots, intake on the validator thread (the RPC and the split mempool's
  admission), and txgen's CPU on the host. That gap, not the builder's
  execution, is now the larger part of a loaded block.
- Receipts (a diagnostic bundle with per-block timers, not landed): the
  receipt encode, bloom and trie writes take ~0.85 us a transaction and the
  receipts trie root ~0.6 us, about 10% of the build at these sizes.
## Disk2 build: where the receipts go (2026-11-25, nothing landed)

The receipts root was named as a cut (~5-6 ms a block on the build path).
Measured with the build bench and a diagnostic bundle that times each
receipt's bloom, encode and trie write (node/import.tl imp_receipt_enc)
and the build's receipts trie root (trie_root, store/mpt.tl mpt_root), per
block. That bundle (branch diag-rr, not pushed) is not landed.

dev-georgios, bloat10gf, scripts/storage/buildbench.sh (`TL_SPEC=0`), main
a8d34062 plus the timers, two rounds under `flock ~/rsb/heavy.lock` (load
average 16.55). The timers' clock reads add ~2-3 us a transaction (the
rounds' execution 13.1-14.1 us/tx against 11.4 without them), so the split
is a guide, not a cost. In a full block of 13,889 transfers:

| Per transaction, with the timers | us |
|---|---|
| Logs bloom (receipt bloom zeroed, its items' bits, ORed into the block's) | 0.60 |
| Receipt RLP encode (list reserved and moved, 256-byte bloom copied) | 0.49 |
| trie_put (key and value copied into mpt_data) | 0.27 |
| Receipts trie root at the build's end (sort, leaves, keccak256_many, branches) | 0.81 |
| Execution, for scale | 15.3 |

- **Receipts are ~2 us of a ~15-17 us build transaction (about 12%), in
  four pieces of similar size, none dominant.** The bloom keccaks are already
  memoized (import.tl imp_bloom_add's imp_bm) and the trie already hashes
  leaves in batches (mpt.tl mpt_leaves, keccak256_many). The remaining
  candidates (no reserve-and-move in the receipt's list header, encoding
  straight into mpt_data, an ordered-index root without the sort) each
  save a fraction of a microsecond: under 2% of the build (est.), below
  what scripts/bench-box/ab.sh resolves for the in-memory node. import.tl
  is in the full builds, whose hand_written_lines is at its scorecard cap,
  so a change there must also be line-neutral.
- **Not landed.** The larger gap is elsewhere: the bench's builder executes
  at 11.4 us a transaction where a loaded block costs ~77 (the expiring-nonce
  precompile, intake on the validator thread, txgen on the host; "Build
  bench" above).

## Disk2 datadir reads from a read-only mapping: neutral (2026-11-25, not landed)

A bloat10gf profile of main a6197a6a's disk2 (9,180 cold) put `v2_slot` at
15.5% of the validator thread. Its page get was 7.1%: `pread` 2.9%, the
checksum of a page read from the device 2.2%, and the 4 KiB copy out of
the page cache 1.9%. The change (branch `wip/v2core-mmap`, fee5f00b) maps
the datadir file shared and read-only at open (store/v2_file.tl
`v2d_map`, 4 TiB of NORESERVE address space). A read below the size this
process last saw becomes a copy from the mapping; any other read still
uses `pread`. The state_disk2 DST, v2_dst and v2_kill pass with it. One
smoke run gave 10,416 cold.

Same method as above (dev-georgios, `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`,
bloat10gf, 90 s cold then warm, every run under `flock ~/rsb/heavy.lock`,
three rounds rotated A, B, Rust / B, Rust, A / Rust, A, B). A is main
97ccae6a, B the same plus the mapping:

| Arm | cold tx/s | warm tx/s |
|---|---|---|
| Rust tempo | 30,577 [29,768-30,666] | 29,334 [28,720-30,733] |
| disk2 A (main 97ccae6a) | 9,597 [9,475-9,647] | 9,545 [9,526-9,574] |
| disk2 B (+ mapped reads) | 9,655 [9,637-9,705] | 9,555 [9,471-9,858] |

- Cold +0.6% and warm +0.1% at the medians, with overlapping ranges in
  both phases (A's best cold run, 9,647, is above B's worst, 9,637), so it
  was not landed. The smoke's 10,416 was one run.
- `pread` of a page that is already in the kernel's page cache costs
  about what the copy from a mapping does. The checksum and the copy into
  the caller's buffer remain.
- Load averages (1 min) at the start: A 11.99, 8.28, 17.91; B 6.66, 15.06,
  7.10; Rust 11.07, 7.49, 11.44.

## Build bench to load: where disk2's ~65 us per transaction goes (2026-11-25)

The build bench executed protocol-nonce transfers at ~12 us a transaction
where a loaded block costs ~77. Measured in four steps, each adding one
thing the load has, N=3 each, to split the gap and name its owners.

The bench now feeds in chunks (`CHUNK`, 20,000), each written once the
node has included all but `BACKLOG` (40,000) of what was fed, so
`NONCE=expiring` signs each chunk (its own seed) just before it is fed and
none expire: 76,500-79,800 of 80,000 included, where the one-shot feed
included 15,254. `FEED=rpc` keeps the node's `--http` and sends the chunks
through txgen's `bench send` (TPS 50,000, 500 in flight, as load.sh), so
the front's RPC intake and admission run while the builder builds. Each
round also reports, over the whole feed, the bytes the node's cgroup read
from disk and its CPU per included transaction.

dev-georgios, bloat10gf, a disk2 bundle of main 19c45c37 plus 93acc779's
`sf_store_block` fix (disk2 did not build at 19c45c37), `CPUS=0-7`,
`MEM_CAP=24G`, `COLD=1`, `TL_SPEC=0`, everything under
`flock ~/rsb/heavy.lock`; A, B and C rotated three times, then D three
times. D is `scripts/storage/load.sh` (90 s cold, then warm, 50,000 tx/s
offered), its P lines summed the same way (blocks of at least 1,000
transactions after the first five).

| Step | exec us/tx (3 rounds) | median | added | txs/block | build us/tx | root ms | seal ms | disk read B/tx | node CPU us/tx |
|---|---|---|---|---|---|---|---|---|---|
| A bench, protocol nonces | 12.0, 15.0, 12.8 | 12.8 | | 12,638 | 17.3 | 21.1 | 20.8 | 428-439 | 50-63 |
| B bench, expiring nonces | 67.5, 71.1, 67.0 | 67.5 | +54.7 | 3,796 | 84.1 | 31.6 | 27.8 | 18,500-18,673 | 304-333 |
| C B + RPC intake | 70.1, 70.0, 72.0 | 70.1 | +2.6 | 3,009 | 89.7 | 26.3 | 21.7 | 17,640-18,152 | 369-409 |
| D load.sh | 80.4, 77.6, 77.0 | 77.6 | +7.5 | 3,498 | 96.5 | 32.4 | 30.4 | cold 2,160-2,324, warm 81-926 | 436-478 |

- **The expiring nonces are 55 of the 65 us.** With them the cap, fitted to
  the measured cost, fills 3,800-transaction blocks instead of 12,600, as
  under load. D ran 8,465-8,756 cold tx/s and 6,963-8,465 warm.
- **RPC intake adds ~3 us of execution a transaction** and ~60 us of the
  node's CPU (the front's RPC and admission), and lowers the median block
  (3,009 against 3,796, the cap still ~3,700).
- **The load adds ~7.5 us more** (D against C). Not profiled: the load runs
  ~1.5M transfers over 3 minutes, with txgen signing on CPUs 8-15 and
  bench send polling receipts. It is not execution ("The last ~7.5 us
  between C and D" below).
- **Disk reads are not the cost.** B reads ~2.2 GB in a 20 s round, about
  what the load reads in its whole cold phase, so its bytes per transaction
  are a cold-start figure. The load's warm phase reads 81-926 bytes a
  transaction and still executes at ~77 us: the slot lookups cost CPU
  (index search, page decode), not device time.

Where the main thread's time goes, A against B: perf -g at 499 Hz on CPUs
0-7 for 5.3 s (A) and 9.3 s (B) of one round each, from the third full
block, the validator's main thread only, symbols from `tlc build0 syms`
of the bundle's source (byte-identical ELF). Per included transaction:

| Main thread, us per transaction | A | B | B - A | Owner |
|---|---|---|---|---|
| Total | 26.3 | 107.7 | +81.4 | |
| Execution (imp_execute1) | 13.6 | 68.1 | +54.5 | |
| of it: the nonce precompile (tlg_nonce check_and_mark), its ring and seen slot reads (hd_sload, v2_slot) | 0 | 20.7 | +20.7 | v2-core |
| of it: the write batch's root-ahead (tp_bat_flush, st_dirty_s, sd2_ahead) | 1.5 | 18.5 | +17.0 | M3 (build-path's sealer moves it off the thread) |
| of it: the block's root (st_persist_root) | 1.5 | 10.1 | +8.6 | M3 |
| of it: the rest of the transfer (handler, TIP-20, receipts) | ~10.6 | ~18.8 | +8.2 | |
| Selection (pr_select, pr_classify), with seen slot reads (v2_slot 7.3) | 3.2 | 16.5 | +13.3 | v2-core, intake |
| Seal (pr_seal) | 2.0 | 7.7 | +5.7 | build-path |
| Finalization (vt_node_finalized) | 2.5 | 6.5 | +4.0 | M2 |
| Other (consensus, pacing) | 5.1 | 8.9 | +3.8 | |

- Store slot reads for the ring and seen slots are ~28 us of the 81
  (execution and selection), root work on the thread another ~26, the
  seal and finalization ~10. The reads' leaves are the index search and
  page decode (sd2k_find, v2lu_slo, v2x_find, pf_cmp, pf_r64, pf_csum).
  The owner key filters and the ring read-ahead above went after these
  reads and did not win; the root-ahead share matches "Disk2 build: the
  selection cap and where execution's time goes".

```
~/rsb/dec/series.sh       # A/B/C x3 (run.sh TAG [NONCE=expiring] [FEED=rpc]), then load.sh x3
~/rsb/dec/prof.sh pA 4; ~/rsb/dec/prof.sh pB 8 NONCE=expiring
python3 -I ~/rsb/dec/phase.py sx.syms prof-pB/perf.data <main pid> <txs in window> 0
```

### The last ~7.5 us between C and D: not execution (2026-11-25)

One more profiled round of C and one load.sh run (D, perf for 10 s from
20 s after the first full block of each phase), same bundle, method and
symbols as above, the main thread only:

| Main thread, us per transaction | C | D cold | D warm |
|---|---|---|---|
| Total | 110.3 | 111.7 | 120.4 |
| Execution (imp_execute1) | 71.6 | 68.5 | 69.2 |
| Finalization (vt_fin_ovl) | 6.0 | 8.1 | 13.3 |
| of it: the store's finalization (ovl_commit > st_back) | 3.5 | 5.1 | 6.3 |
| of it: eth_getProof's history ring filed (sfh_file, page population) | 0.1 | 0.2 | 4.4 |
| Preclassification between blocks (pr_preclassify) | 3.1 | 6.3 | 6.7 |
| Seal (pr_seal) | 9.0 | 11.4 | 11.0 |
| Kernel | 11.6 | 7.5 | 16.6 |

- **The load adds no execution CPU.** The step's +7.5 us came from
  medians over both of D's phases. Split by phase (blocks of at least 1,000
  transactions after the first five), D's cold phases ran 74.4, 76.8 and
  76.8 us/tx (71.0 in the profiled run), and its warm phases 105.9, 78.7
  and 77.7 (73.6). C's rounds ran 70.1, 71.4 and 75.5. D1's warm phase
  (2,584-transaction blocks, 6,963 tx/s against 8,434-8,465 in D2 and D3)
  pulled the combined median up. Without it, C against D is ~3-5 us of
  wall time, within the rounds' spread. That is time off the CPU, not
  execution work. Other processes (chrome, kubectl, s1-agent) took 15-20%
  of CPUs 0-7's samples in every run.
- **What does grow is outside execution, on the same thread:**
  finalization, as M2's store finalization grows with the run (3.5 to
  6.3 us); the warm phase's first touches of eth_getProof's 1 GiB history
  ring (node/state_full.tl `sfh_file`, st_ahead's MADV_POPULATE_WRITE: a
  one-time fill of ~0.4 s, not a steady cost); and preclassification of
  more arrivals between blocks (intake). These are M2's and intake's.
- Commands: `~/rsb/dec/prof.sh pC 8 NONCE=expiring FEED=rpc`,
  `~/rsb/dec/profD.sh pD 10`, `~/rsb/dec/seg.sh <log>` (per phase), and
  `phase2.py`, `diff2.py`, `callers.py`, `callees.py` in ~/rsb/dec.

## Disk2 page cache for the store's owner: slower (2026-11-25, not landed)

A stats build of main (one cold load on bloat10gf) counted 4.99M verified
page reads against 536k page-cache hits over ~3.3M transactions: about 1.5
device reads a transaction, each a pread and a checksum (2.9% and 2.2% of
the validator thread). The change (branch `wip/v2core-pcstat`, c1af6bd3 on
main 47f8bd3b) gives the store's owner process a 512 MiB page cache (131,072
pages) in a shared anonymous mapping, so a fork copies no page tables for
it; forks keep the small per-process cache, and no two processes touch the
big one. Its smoke raised the hit rate to 65% (2.0M reads, 3.77M hits) at
9,812 cold tx/s against the stats build's 9,396.

Same method as above (dev-georgios, `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`,
bloat10gf, 90 s cold then warm, every run under `flock ~/rsb/heavy.lock`,
three rounds rotated A, B, Rust / B, Rust, A / Rust, A, B). A is main
47f8bd3b, B the same plus the cache:

| Arm | cold tx/s | warm tx/s |
|---|---|---|
| Rust tempo | 29,559 [28,387-31,073] | 30,860 [28,510-31,481] |
| disk2 A (main 47f8bd3b) | 9,700 [7,852-9,742] | 9,316 [8,291-9,586] |
| disk2 B (+ 512 MiB owner page cache) | 8,799 [8,082-9,842] | 7,890 [7,751-8,567] |

- Cold -9% and warm -15% at the medians, ranges overlapping, so it was not
  landed. The host was shared with other builders' runs throughout.
- Fewer device reads did not buy throughput, as "Build bench to load"
  found: the store reads cost CPU (index search, page decode) more than
  device time.

```
~/rsb/v2core/plan13.sh   # per run: flock ~/rsb/heavy.lock ~/rsb/v2core/rss.sh p13-r<n>-<arm> <bundle>; Rust via run-A.sh
```

### Holding the whole nonce owner resident: not viable (2026-11-25)

A first try at the expiring-nonce reads (branch `wip/v2core-hot`, 89c7beb1)
loaded every slot of the Nonce precompile into a hash table at its first
miss. On bloat10gf the owner holds more than 4,194,305 slots (its 2D nonces
as well as the 3,000,000-entry ring and its seen set): the load stopped at
its 4M-slot cap after 2,255 ms, so it never answered a read. Holding the
owner whole would need over 1 GiB and a multi-second load; the ring and the
seen set alone are the bounded part (branch `wip/v2core-nring`).

## Disk2 resident expiring-nonce ring and seen set: bench mode B (2026-11-26, branch not landed)

v2-core's `wip/v2core-nring` (40217551, on main ba7401db,
node/state_disk2_hot.tl) holds the expiring-nonce precompile's ring and
seen set resident: read from the owner's pages when the store opens, and
answers record-table misses on ring[ptr] and seen[ring[ptr]] from them.
Measured with the build bench's mode B (`NONCE=expiring`, file feed),
the step that isolates the expiring nonces ("Build bench to load" above).

dev-georgios, bloat10gf, disk2 bundles of ba7401db and 40217551 (validators
built with `STATE_FILES=disk2`), `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`,
`TL_SPEC=0`, under `flock ~/rsb/heavy.lock`, rotated B N N B B N, then one
profiled round each. The host was much busier than for "Build bench to
load": load averages 25-29 at every start (another user's `res` jobs on
CPUs 16-31), so main's B ran ~124 us/tx here against 67.5 there. Compare
the arms with each other, not with the earlier table.

| Arm | exec us/tx (3 rounds) | median | txs/block | build us/tx | disk read B/tx | node CPU us/tx |
|---|---|---|---|---|---|---|
| main ba7401db | 124.3, 124.1, 134.9 | 124.3 | 2,113 | 161.1 | 17,921-18,110 | 581-616 |
| + resident ring/seen (40217551) | 109.3, 109.2, 109.5 | 109.3 | 2,344 | 143.8 | 451-458 | 533 |

- **Execution -12% (-15 us/tx), build -11%, blocks +11%.** No overlap: the
  branch's three rounds are 109.2-109.5, main's 124.1-134.9.
- **The reads are gone from disk:** 18 KB to ~450 B read per transaction.
- **The store opens 11 s slower:** `node: state file ... ok` 1.5 s on main,
  12.5-13.5 s with the branch (`state_disk2: nonce ring 3000000 seen 3000000
  ms 10,944-11,892`: the two passes over the owner's pages). Every start
  and restart pays it.

Main thread profile (perf -g at 499 Hz on CPUs 0-7, ~8 s of one round each,
from the third full block, symbols from `tlc build0 syms` of each bundle's
source), per included transaction:

| Main thread, us per transaction | main | branch | change |
|---|---|---|---|
| Total | 168.6 | 136.0 | -32.6 |
| Execution (imp_execute1) | 109.4 | 75.8 | -33.6 |
| the nonce precompile (tlg_nonce check_and_mark) | 32.3 | 10.5 | -21.8 |
| store slot reads (v2_slot), all phases | 32.2 | 7.8 | -24.4 |
| the write batch's root-ahead (tp_bat_flush) | 30.9 | 28.1 | -2.8 |
| the block's root (st_persist_root) | 19.6 | 16.9 | -2.7 |
| Selection (pr_select) | 18.9 | 16.7 | -2.2 |
| Classification (pr_classify), more arrivals per block | 4.9 | 10.5 | +5.5 |

- What is left of the nonce precompile (10.5) is mostly the new hash's
  seen slot, which the branch still sends to the store (absent; ~7.8 us of
  v2_slot remain) and the resident table's own lookups (sd2h_hint 2.4,
  v2q_get 0.6). Root-ahead on the thread (~28 us) is now the largest piece
  of execution, then the block's root (~17): M3's.
- Not run: load.sh per arm (the host was too busy for the load's numbers
  to mean much; v2-core's own plan14 load rounds cover it).

```
~/rsb/nr/series.sh   # bundles ~/rsb/nr/{base,nring}.bundle, run.sh nb{B,N}<i> NONCE=expiring TL_FRONT_DEC=<bundle>, prof npB/npN
python3 -I ~/rsb/dec/phase.py ~/rsb/nr/<arm>.syms ~/rsb/dec/prof-np<B|N>/perf.data <pid> <txs> 0
```

## disk2 sealer: root-ahead off the thread, parked (2026-11-25)

M2 and M3 tried moving root-ahead (store/v2_root.tl 4.3) off the validator
thread into a sealer process (node/sealer2.tl, `TL_V2_SEAL2=1`). The
sealer is a reader of the node's view, forked at open and again after each
adoption. The node posts each listed slot (trie keys from its records,
value) to a shared ring (v2r_rg_post, about 0.3 µs a post), the sealer
notes and plans on its own root workers while the block executes
(v2r_sl_drain), and on a root request it roots the restaged batch with
those plans and exports it for the node to import. Parked: in every
configuration the node waits longer for the sealer's root than for its
own.

- What it bought: execution excluding the root fell from 61 to 33 µs per
  transaction with root-ahead off the thread, and to 22 µs with 2 TL_PAR
  workers (`wip/disk2-par`). Plans landed (97-99% of buckets reused, the
  misses mostly "no plan"), the rings dropped nothing, and the guard
  (v2r_sl_attach) saw no errors.
- What it cost: the P-line root (what the node waits for) went from 32 ms
  on main to 99 ms through the sealer.

90 s warm smokes on bloat10gf (dev-georgios, `CPUS=0-7`, `MEM_CAP=24G`,
`SEALW=6`, `TL_WBTX=2048`), one run each, main in the same session, by
plan batch (v2r_sl_batch: plan once n notes wait):

| Arm | Cold tx/s | Warm tx/s | Warm p99 ms | P-line root ms | Node CPU s |
|---|---|---|---|---|---|
| main | 9,166 | 9,632 | 533 | 32 | 691 |
| sealer, batch 0 | 8,498 | 8,769 | 786 | 99 | 901 |
| sealer, batch 4096 | 8,351 | 8,438 | 767 | 112 | 833 |
| sealer, batch 16384 | 7,251 | 7,425 | 784 | 161 | 741 |

Per sealer root (averages per sealer life, ms; v2r_sl_last and v2r_stat):

| Batch | v2_root_pending | wait + plan | storage round | apply + fix | account trie | ahead wait | planning between roots | ahead jobs per root |
|---|---|---|---|---|---|---|---|---|
| 0 | 30-73 | 16-50 | 3-6 | 8-12 | 0.04 | 12-41 | 40-132 | 7.8k-18.5k |
| 4096 | 52-86 | 30-50 | 13-24 | 7-10 | | 24-38 | 22-64 | 7.5k-13.7k |
| 16384 | 78-143 | 21-49 | 48-88 | 7-11 | | 11-23 | 5-18 | 1.9k-4.8k |

- Batching cut planning and CPU, but moved the work into the root's own
  round: the same buckets get built either ahead (and the root waits for
  the queued rounds) or at the root.
- Earlier smokes: pinning the sealer and its workers to CPUs 3-7 or 4-7
  lost (8,892 and 8,026 cold), since the node needs those CPUs more than
  the merger and syncer cost. Forking the sealer lazily put a planless
  root at every adoption (the p99 blocks every 32-33 blocks): fixed by
  forking right after the adopting finalization (wip/seal-ahead 7d54487d).
- The floor: the node waits for the sealer's root plus its advance and
  restage (8-10 ms) plus its own import (about 9 ms, 1.7 MB a block). To
  beat main's 32 ms the sealer's root would need about 12-15 ms, under
  the prep and apply a root costs even with every bucket planned (6.6 and
  9.9 ms on main: "M3 roots: account buckets built in the storage round").
- The last bounded try, a root that cancels queued ahead rounds instead of
  waiting for them (wip/m3-sl-tune d5da5857: unstarted jobs marked bad,
  built by the root's round; exact roots in tests/store/v2_root.sh, and a
  variant that skips without marking fails every file run), was not
  measured before the park.
- What it would take: the root off the critical path (the node does not
  wait for N's root while N+1 executes), a different pipeline from this
  one.

Branches: `wip/seal-ahead` (4b65cbb9: the sealer, its hooks and M2's
counters), `wip/m3-sl-tune` (M3's ring, guard, timers, batching and the
cancel on top of it), `wip/disk2-par` (parallel execution).

## Disk2 resident expiring-nonce ring and seen set: landed (2026-11-26)

The expiring-nonce precompile's ring (3,000,000 hashes from T11) and its
seen set are held resident in disk2 (node/state_disk2_hot.tl, store/v2.tl
`v2q_*`). Every expiring-nonce transaction read ring[ptr] and
seen[ring[ptr]] from the store, one index search and page decode each
("Build bench to load" above). Holding the whole Nonce owner was not viable
(over 4.19M slots with its 2D nonces). So the ring is held by index, and
the seen set as a hashed-slot table holding exactly the hashes in the ring
(seen[h] is nonzero only while h is in the ring). A record-table miss on
the owner is answered from these: a seen slot the table names, ring[i] at
the predicted or recorded pointer, and seen[ring[i]] as zero when the table
lacks it. Anything else goes to the store.

- **Open:** a niced builder process is forked at open over a reader slot
  (node/state_disk2_rd.tl). It reads both in two passes over the owner's
  pages into a shared mapping, in about 6 s on bloat10gf, while the node
  answers from the store. The open itself (`node: state file ... ok`) took
  1,015 and 972 ms in the check runs. Loading at open instead took
  12.5-13.5 s against main's 1.5 s (126ee119's section above), which
  blocked landing.
- **Writes:** writes still go through the record tables. At an eviction
  (a quiet commit), the ring slots written since the pointer at open or at
  the last sync are applied first, with the seen slots of the hashes they
  held and hold: about 1.6 s per ~900k ring slots. An eviction before the
  builder is done waits for it. If the owner's records show the ring came
  round, the node reads both again itself.
- **Memory:** ~410 MB (ring 96 MB, seen table 192 MB, seen values 96 MB,
  free list 24 MB).
- **Checked:** a check build (`SD2H_CHECK=1`) compares every answer with
  the store and halts on a difference. It held in bench mode B, in bench B
  with `TL_V2_CACHE_MIB=16` (an eviction and a 120k-slot sync), and in
  bloat10gf loads with `TL_V2_CACHE_MIB=256` (4 and 5 evictions, syncs of
  ~900k ring slots). The disk2 DST passes; the full-state validator is
  unchanged.

Main thread in bench mode B (perf -g at 499 Hz, ~8 s from the third full
block, the validator's main thread), per included transaction, main
aa9ca793 against the branch at its first version:

| Main thread, us per transaction | main | resident | change |
|---|---|---|---|
| Total | 99.6 | 75.1 | -24.5 |
| Execution (imp_execute1) | 63.1 | 43.4 | -19.7 |
| the nonce precompile (tlg_nonce check_and_mark) | 19.2 | 7.1 | -12.1 |
| store slot reads in execution (v2_slot) | 11.8 | 0 | -11.8 |
| store slot reads in selection (the new hash's seen slot) | 6.2 | 4.5 | -1.7 |

What is left: root-ahead on the thread (~16 us/tx), the block's root
(~7.4), and selection's read of the new hash's seen slot (~4.5, always
absent). uring is taking that last read on top (`wip/nring-seen`).

Load, same method as above (dev-georgios, `CPUS=0-7`, `MEM_CAP=24G`, `COLD=1`,
bloat10gf, 90 s cold then warm, every run under `flock ~/rsb/heavy.lock`,
three rounds rotated A, B, Rust / B, Rust, A / Rust, A, B). A is main
ba7401db, B the landed change (042d3272: the builder forked at open):

| Arm | cold tx/s | warm tx/s |
|---|---|---|
| disk2 A (main ba7401db) | 9,106 [8,821-9,337] | 9,226 [9,121-9,404] |
| disk2 B (resident ring and seen set) | 11,025 [9,992-11,282] | 10,733 [9,597-11,080] |

- **Cold +21%, warm +16% at the medians, ranges apart in both phases.**
  These are dev-georgios figures, not a bench box.
- The Rust rounds of this plan produced no rate: the shared host's disk
  was at 98-100%. An earlier plan the same evening (plan14, B loading at
  open, 40217551) had Rust at 29,009, 27,674 and 16,243 cold under heavy
  contention; there B's medians were +16% cold and +17% warm, with the
  cold ranges overlapping.

```
~/rsb/v2core/plan16.sh   # per run: flock ~/rsb/heavy.lock ~/rsb/v2core/rss.sh p16-r<n>-<arm> <bundle>; Rust via run-A.sh
~/rsb/v2core/bb.sh <tag> <bundle> NONCE=expiring [TL_V2_CACHE_MIB=16]   # build bench mode B; check bundle with SD2H_CHECK=1
```

## Disk2 answers a new hash's seen slot from the resident set: landed (2026-11-26)

Selection's read of seen[new replay hash] (always absent) is answered by
node/state_disk2_hot.tl from the resident seen set instead of the store
(sd2h_isseen: the slot is seen[h] for the key the handler last hashed when
keccak256(h . 1) equals it; the set names every nonzero seen slot). Branch
wip/nring-seen 7f27b900 rebased onto 29247689 and landed by W4.

m4-metal-large bench box 23 (EPYC 9254; this box ran at
2.5 GHz, ~1.7x slower per core than the M0 box, so absolute rates sit below
the bench thread's), bloat10gf, CPUS=0-7, MEM_CAP=24G, COLD=1, txgen tip20
50k offered, 90 s cold then warm, N=3 rounds rotated (scripts/storage/run.sh
ROUNDS=3 load tempolang@main tempolang@seen), main 5320cb65 vs + this change:

| Arm | cold tx/s (runs) | warm tx/s (runs) |
|---|---|---|
| main 5320cb65 | 4,927 (4,869 / 5,044 / 4,868) | 4,799 (4,765 / 4,810 / 4,823) |
| + seen from the resident set | 5,244 (5,237 / 5,288 / 5,207) | 5,151 (5,153 / 5,155 / 5,145) |

+6.4% cold, +7.3% warm, no overlap between the arms' ranges.


## txgen offered rate: several pipelines per phase (2026-11-26)

scripts/storage/load.sh takes TXGEN_PIPES=N (default 1: unchanged): N txgen
pipelines (generate | bench send) per phase side by side, pipeline i with
TPS/N, generate's seed + i, its own LOAD_ACCOUNTS senders (slot k*N+i of the
dump's 10,000) and the i-th contiguous share of TXGEN_CPUS. Each timed send
holds its stream until every pipeline's generate has fetched its nonces.
TXGEN_SEND_ARGS adds bench send arguments ("--max-pending 0" turns off its
inclusion tracking, which otherwise keeps the offered rate near what the
node includes). Each phase also emits load_<phase> sent, send_failed and
offered_tps (calls the RPC answered over DURATION) from the pipelines' logs.
txgen (ca437320, upstream 853e77ff) has no JSON-RPC batching: one call per POST.

Ceiling against a sink that answers at once (sink.c, 16 threads on CPUs
0-7,24-31), m4-metal-large bench box 24 (EPYC 9254 at
4.15 GHz), tip20 preset, --max-pending 0, 30 s, 3 rounds:

| TXGEN_CPUS (physical cores) | pipes | offered tx/s (3 rounds) |
|---|---|---|
| 8-15 (8) | 2 / 3 / 4 | 90,759-90,814 / 87,495-88,151 / 90,547-91,619 |
| 8-15,32-39 (8 + SMT) | 4 / 6 | 119,233-119,464 / 114,692-115,101 |
| 8-19 (12) | 3 | 126,745-128,206 |
| 8-21 (14) | 4 | 153,512-154,840 |
| 8-23 (16) | 4 / 5 | 169,154-169,715 / 169,627-171,508 |

About 81-85 us of txgen CPU per offered tx, so 150k takes 14 physical cores
(TXGEN_CPUS=8-21 or wider); 8-15 caps at ~90k whatever the pipe count.

Against the nodes (bloat10gf, CPUS=0-7, MEM_CAP=24G, COLD=1, TXGEN_CPUS=8-23,
TXGEN_PIPES=4, TPS=150000, --max-pending 0, 60 s cold, N=1): the node's RPC
sets the offered rate, not txgen. Rust tempo 1.19.0 answered 30,445 calls/s
(682,783 of 1,826,719 refused "txpool is full") and included 17,744 tx/s;
tempolang main f6c49987 answered 8,161 calls/s and included 6,757 tx/s, and
one pipeline's bench send failed at start (its eth_blockNumber timed out:
the mempool process serves other methods only after the front workers'
calls, so they starve under a sendRaw flood).


## The RPC hold and the pool cap under load (2026-11-27)

Under txgen's load the node sat where txgen's offered rate tracks inclusion
(W3, "Pipelined disk3 under load"). The RPC holds eth_send requests while the
pool's pending subpool holds TL_RPC_HOLD entries (node/val_rpc.tl
vr_hold_tick, binary default 32,768), and the pool takes at most
TL_POOL_PENDING (50,000). Both count entries the validator has already
selected into blocks not yet finalized (rpool_on_block removes them only at
a committed block), which at ~20k tx/s is most of the pool. So the hold
stopped arrivals 28% of the time while the builder waited for them, and the
front workers re-parsed held requests every 2 ms.
scripts/harness/tempo now defaults TL_RPC_HOLD=110000 and
TL_POOL_PENDING=120000 for v2 bundles (disk2, disk3; the binaries'
defaults, and so the tests, are unchanged).

Bench box m4-metal-large bench box 25 (EPYC 9254, 4.15 GHz),
main e2562fa6 disk3 bundle, bloat10gf, CPUS=0-7, MEM_CAP=24G, COLD=1,
TXGEN_CPUS=8-23, TXGEN_PIPES=4, --max-pending 0, 150k offered, 60 s cold.
One run each first:

| Config | cold tx/s | offered | holds (n / ms) |
|---|---|---|---|
| defaults (hold 32,768, pool 50k) | 22,301 | 23,634 | 17 / 9,699 |
| TL_RPC_HOLD=0 | 26,286 | 30,882 | 0 |
| TL_RPC_HOLD=0, pool 120k | 27,127 | 30,120 | 0 |
| hold 110,000, pool 120k | 27,266 | 29,797 | 0 |

Then N=3 rotated, hold 110,000 / pool 120k vs defaults: 27,125 / 26,536 /
26,841 vs 22,441 / 22,168 / 22,080 cold tx/s (26,834 vs 22,230, +20.7%, no
overlap). The structural fix (a hold that counts only entries no block
holds yet) comes next; these defaults leave the hold as a memory backstop.
