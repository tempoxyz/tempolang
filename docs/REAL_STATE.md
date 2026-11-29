# Real-state benchmark

(Nov 28 2026: datadir v1 (Store Format 2: store/kv.tl, trie_db.tl, eng.tl, eng_layers.tl, filedisk.tl, warm.tl), the STATE_FILES=disk node over it (node/state_disk.tl, node/store_load.tl) and their drivers and tests were deleted; datadir v2 (STATE_FILES=disk2) and disk3 replaced them. What this document says about them is history.)

tempolang against Rust tempo (reth v1.19.0, `Tempo Version: 1.19.0`) on bloated
state: the same dump imported by both, then node startup and sustained txgen
load on one lone validator each.

## xe over disk3 with xe's own intake (TL_XE_SRC=1) against disk3's default, and the RPC fix it needed (2026-11-29)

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

## xe over disk3, rerun with the on-demand ring fill: TL_XE=3 holds, m4-metal-large at aa63aee5 (2026-11-29)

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

## xe leader (L): the ring slots' record handles, the hashes' prefetch, admitted records skip the walk (2026-11-29)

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

## xe leader: the block store's writes on a forked writer (TL_BS_W=1) (2026-11-29)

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

m4-metal-large (EPYC 9254), performance governor, 4.06 GHz all-core on CPUS=0-7 before and after, scripts/engine/xe_box.sh (load.sh txgen tip20 at 150k offered, bloat1gf, TXGEN_PIPES=4, --max-pending 0, COLD=1, 60 s cold phase, TL_RPC_HOLD=110000 TL_POOL_PENDING=120000 TL_PAR=0 TL_WARM_BUILD=0), MEM_CAP=32G (diagnostic: the scoreboard's 24G waits on intake without the mirrored mempool process), STATE_FILES=xe bundle at main c1eaf09, r3 off, arms interleaved, N=3. Landed tx/s is load.sh's tps.

| arm | tps (rounds 1-3) | block p50 / p99 ms | kernel txs / passed |
|---|---|---|---|
| TL_XE=1 (X-M1 gather -> kernel -> write-back inside imp_execute) | 40,213 / 39,870 / 39,930 | 314-316 / 428-429 | 2.49-2.51M / 2.4-2.5k (self-transfers) |
| **TL_XE=3** (hot segment first on the kernel over persistent arenas) | **43,753 / 44,671 / 44,104** | 293-295 / 428-429 | (per-block XP counters; not summed in this run) |

With r3 roots (TL_FULL_R3=1, W=2; a second bench box, bundle FULL_R3=1 at 354a3559, N=2; landed counted from the node's P lines because load.sh's RPC summary times out at this rate, and the P-line count reads ~4.5% above load.sh where both exist): TL_XE=3 ~55.7k / ~56.1k, TL_XE=1 ~53.1k / ~52.3k; x3_hot 3,135,139 of 3,138,290 transactions (99.9%), x3_fill 20,000, leader exec window 7.5 us/tx including the root wait. Same box at 4be7d33b: full node + r3 40,499 / 40,700 / 40,128 (load.sh); TL_XE=1 without r3 40,004 / 39,711 / 39,891 (load.sh).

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
holds what kv holds for its key; the trie-node puts and de
[stdout cut after its first 131072 bytes: the command printed 296981 bytes in all, stdout and stderr together, and /tmp/nanocode/local/tasks/brc3wvmt8.output holds them]
