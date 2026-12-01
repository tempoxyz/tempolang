# What a cold read and a cold write cost the node, and what gas should charge for them

Question (the gas cost model): disk3's merge cost scales with the distinct pages a merge window touches, so uniformly
random writes are the worst case. What does each kind of state access cost the node, cold or warm, and what should gas
charge so that a block at the gas limit fits its slot under all-cold traffic? And what would a deterministic in-consensus
hot set (keys touched in the last N blocks, fixed size) need from validators to price warm accesses lower?
Nothing here changes consensus.

## Method

scripts/engine/gascost/run.sh on a bench box: m4-metal-large FRA, EPYC 9254, governor performance, clock gate
4,060 MHz on cores 0-7 (xe_box.sh's gate), main a5853e7 plus the harness (the bundle's node code is a5853e7's),
disk3 bundle, stage100 import, xe_box.sh d3run: CPUS=0-7 MEM_CAP=24G COLD=1, one 120 s phase on a page cache dropped
first, one txgen pipe on 8-15,32-39, LOAD_ACCOUNTS=2000, TL_D3X_LOG=1 (the stager's merge lines).
scripts/engine/gascost/samp.py samples the device, the node cgroup and every node process each second;
scripts/engine/gascost/sum.py takes the busy blocks (100+ transactions) from the node log as the window. Four arms,
rotated each round, N=3:

| Arm | Load | What each transaction adds over the arm above |
|---|---|---|
| H | WORKLOAD=hot (the tip20 shape: 2,000 senders paying each other) at 5,000 offered | nothing cold: every key resident |
| C0 | WORKLOAD=cold LOAD_AMOUNT=0 at 5,000 | two cold reads: the recipient's balance (stored back unchanged) and its receive policy (absent) |
| C1 | WORKLOAD=cold at 5,000 | the recipient's balance written: one cold write |
| S1 | C1 at 50,000 offered | the node's ceiling under all-cold traffic |

Every transaction in all four arms also does the warm work of a transfer: the sender's balance and nonce, the fee,
and the expiring-nonce ring and seen set (a random new seen key written every transaction).
LOAD_AMOUNT is the new knob in scripts/storage/load.sh (default 1, unchanged): with 0 the recipient's balance is read
and stored back unchanged, which disk3 treats as no write.

Gas comes from the chain each run produced (load_sum.py's gas over its transactions). The chain parameters come from
tempo v1.19.0: block gas limit 500M (general lane 30M, so payments 470M), target block time 550 ms, so the
limit is 909 Mgas/s. SLOAD costs 2,100 cold and 100 warm. A nonzero-to-nonzero SSTORE costs 2,900, plus 2,100 when
the slot is cold. Warmth resets every transaction: there is no cross-block warm set, so every transfer's recipient
balance is priced cold whether or not the node holds it.

## 10 GiB (bloat10gf), medians of N=3 with [min-max]

| | H (warm) | C0 (+2 cold reads) | C1 (+1 cold write) | S1 (all-cold, ceiling) |
|---|---|---|---|---|
| included tx/s | 4,816 [4,812-4,819] | 4,988 [4,985-4,997] | 5,001 [4,997-5,002] | **5,937 [5,729-9,392]** |
| gas per transaction | 52,313 | 47,407 | 52,319 | 52,315 |
| node CPU, us/tx (cgroup) | 168 [168-169] | 175 [173-187] | **345 [335-350]** | 290 [286-293] |
| merge children CPU, us/tx | 24 | 24 | 54 [48-60] | 37 |
| serial thread: block build (P x), us/tx | 17.4 [10.9-18.1] | **66.6** [66.6-74.2] | 101.3 [100.7-145.2] | 148.2 [94.9-153.6] |
| serial thread: wait for r3's root, us/tx | 6.2 | 1.6 | **39.5** [39.4-77.9] | 85.7 |
| device read, B/tx (reads/tx) | 69 (0.01) | 3,780 (0.70) | 6,313 (0.93) | 7,210 (0.91) |
| device write, B/tx | 8,223 | 7,839 | **15,848** | 11,972 |
| merge bytes written, B/tx | 6,449 | 6,319 | **14,964** | 11,232 |
| merge, ms per 32-block merge | 2,138 | 1,346 | 2,739 | 4,690 |
| r3 resident growth, B/tx | 19 | 18 | **9,238** [8,372-9,656] | 8,971 |
| r3 restarts in the window | 0 | 0 | 1 | 1 [1-3] |
| anon peak, MB | 5,276 | 5,137 | 10,311 | 10,930 |
| block p50 / p99, ms | 392 / 432 | 322 / 403 | 306 / 432 | 374 / 537 |

No OOM and no node exit in any run. The page cache holds much of the 10 GiB store (the cgroup's file pages reach 13-17
GB), so a cold key costs 0.35 device reads here. Every cold key costs a device read once the store outgrows the cache
(75 and 100 GiB, below).

### Per operation (differences between the arms)

| Operation | Node CPU | Serial thread | Device | Memory | Gas now |
|---|---|---|---|---|---|
| warm read or write (H) | the baseline: 168 us per transfer in all | 17 + 6 us per transfer | 8.2 KB written per transfer, 6.4 KB of it the merge's | ~0 | 100 read; 2,900 write |
| **cold read**, per key (C0 - H, two keys) | +3.6 us | **+24.6 us** (exec waits on the read) | +1.9 KB read, 0.35 reads | 0 | 2,100 |
| **cold write**, over its read (C1 - C0) | **+170 us** (r3's workers ~+72, merge children +30, the rest in the stager's apply children) | **+72.7 us** (+34.7 build, +38.0 waiting for r3's root) | **+8.6 KB rewritten by the merge** (2.1 pages), +8.0 KB written, +2.5 KB read | **+9.2 KB resident in r3** until a restart drops it | 2,900 + the read's 2,100 |

- The cold write costs 7x the cold read's serial time and 47x its CPU. Gas charges them about the same.
- What dominates the write is r3, not the merge. r3 keeps every newly written key's trie path resident (+9.2 KB per random
  key) and roots every block from it. At 5,000 cold writes a second, r3's 4 x 1,536 MiB restart budget
  (TL_D3_R3_MIB) fills in about 2.5 minutes. Each restart stalls roots for 4-20 s (docs/REAL_STATE.md, "Cold-heavy load at
  32bd412c"). The eviction lane (docs/engine/r3_bound.md) is what bounds it.
- The merge rewrites ~2.1 pages per random write, because pages it rewrites never coincide at 10 GiB within a 32-block window.
  The hot load's 6.4 KB a transaction is the expiring-nonce seen set: one random new key a transaction, written by the protocol
  and covered by the fixed 13,000-gas expiring-nonce charge.

### Throughput at the block gas limit under all-cold traffic (10 GiB)

A block at the limit holds 500M / 52,315 = **9,557 all-cold transfers**. The node includes **5,937 a second** (median;
the best run 9,392). That is 311 Mgas/s against the limit's 909: one full block takes **1.61 s** against its 550 ms slot,
**2.9x over** (est. from the median). The ceiling is serial: build plus root is 234 us per transaction at S1.

## Verified rerun: all-cold at 10 GiB, main 3ac2cf5, every chain replayed by Rust 1.19.0 (2026-12-01)

The S1 arm (all-cold at 50,000 offered) again, N=3, on a fresh m4-metal-large (gate 4,057-4,061 MHz) with the bundle of
main 3ac2cf5 and VERIFY=1: xe_box.sh verify has Rust 1.19.0 (697ea978) import every block of each run's chain, one
block per pipeline run, each state root checked. Memory is scored by the rule: invalid only on an OOM kill, or on
anon + shmem at 90% or more of MEM_CAP (24 GiB); a cgroup that reaches memory.max on page cache alone is valid.

| run | included tx/s | Rust replay | OOM / oom events | peak anon + shmem | memory.max events (page cache) | block p50 / p99, ms |
|---|---|---|---|---|---|---|
| r1 | 9,322 | all_ok, 403 of 403 blocks | 0 / 0 | 16.8 GB (65% of the cap) | 3,162 | 367 / 520 |
| r2 | 9,375 | all_ok, 405 of 405 | 0 / 0 | 16.6 GB (64%) | 3,016 | 367 / 518 |
| r3 | 9,370 | all_ok, 400 of 400 | 0 / 0 | 16.8 GB (65%) | 3,054 | 366 / 4,232 |

- **All-cold ceiling at 3ac2cf5: 9,370 tx/s [9,322-9,375]**, all three valid. That is 490 Mgas/s, 54% of the 909 Mgas/s
  limit, so a full all-cold block takes **1.02 s against its 550 ms slot (1.86x)**. It replaces the 5,937 [5,729-9,392] at
  a5853e7 above: main's store work since then moved the ceiling (two of the three a5853e7 runs were near 5.8k, one at 9.4k).
- Serial thread at S1: build 95.6 us/tx, root wait 48.1 (a5853e7: 148.2 and 85.7); node CPU 282 us/tx; 0.88 device reads
  and 11.4 KB written by the merge a transaction; r3 restarts 3 a run.
- 75 and 100 GiB are not rerun with a replay: Rust's import of the dump alone takes ~86 min at 75 GiB (the 75 GiB section
  of docs/REAL_STATE.md) and more at 100, which with the loads exceeds a bench box's 2 h life.

## 75 GiB (bloat75gf), medians of N=3 with [min-max]

The same box type and gate (4,059-4,061 MHz), the same node code, and the same arms. H, C0 and C1 were offered 1,500 tx/s,
because all-cold traffic caps near 3k here. The store (45 GB imported) outgrows the page cache: every cold key costs
about half a device read, and a cold write's merge reads the pages it rewrites from the device.

| | H (warm) | C0 (+2 cold reads) | C1 (+1 cold write) | S1 (all-cold, ceiling) |
|---|---|---|---|---|
| included tx/s | 1,446 [1,444-1,449] | 1,497 [1,495-1,498] | 1,499 [1,499-1,499] | **3,214 [3,156-3,218]** |
| gas per transaction | 52,305 | 47,398 | 52,308 | 52,301 |
| node CPU, us/tx (cgroup) | 389 [384-393] | 388 [384-397] | **932 [925-933]** | 753 [746-757] |
| merge children CPU, us/tx | 53 | 44 | 92 | 72 |
| serial thread: block build (P x), us/tx | 19.4 | **92.5** | 244.1 | 300.8 |
| serial thread: wait for r3's root, us/tx | 7.5 | 3.1 | **158.2** | 220.6 |
| device read, B/tx (reads/tx) | 909 (0.10) | 5,114 (1.04) | **32,609 (3.50)** | 33,117 (3.38) |
| device write, B/tx | 16,777 | 13,444 | **26,592** | 20,784 |
| merge bytes written, B/tx | 14,598 | 11,713 | **40,386** | 33,496 |
| r3 resident growth, B/tx | 26 | 22 | **21,901** [21,777-21,955] | 4,330 (restarts drop it) |
| r3 restarts in the window | 0 | 0 | 3 | 9 [8-9] |
| anon peak, MB | 6,781 | 6,161 | 11,696 | 10,664 |
| block p50 / p99, ms | 418 / 456 | 376 / 412 | 328 / 464 | 338 / **5,402** |

At the lower offered rate, each merge's fixed writes (index chunks, top-table pages, the seen set) are spread over fewer
transactions. So per-transaction CPU and merge bytes are compared within a dataset, not across datasets.

### Per operation at 75 GiB

| Operation | Node CPU | Serial thread | Device | Memory |
|---|---|---|---|---|
| cold read, per key | ~0 | **+36.5 us** | +2.1 KB read, 0.47 reads | 0 |
| cold write, over its read | **+545 us** (merge children +48) | **+306.7 us** (+151.6 build, +155.1 waiting for r3's root) | **+28.7 KB rewritten by the merge** (7 pages), +27.5 KB read (2.5 reads), +13.1 KB written | **+21.9 KB resident in r3** |

From 10 to 75 GiB the cold read costs 1.5x more serial time, and the cold write 4.2x more. The write's root wait grows
from 38 to 155 us because r3 reads each new key's sibling pages from the device to root it. Its resident growth grows from
9.2 to 21.9 KB a key, so r3 restarts three times in two minutes at only 1,500 writes a second.

### Throughput at the gas limit, 75 GiB

All-cold, the node includes **3,214 tx/s** (168 Mgas/s, 18% of the 909 Mgas/s limit). A full block of 9,557 all-cold
transfers takes **2.97 s against its 550 ms slot, 5.4x over** (est. from the median), and r3's restarts put block p99 at
5.4 s. Earlier commits on the same load ran at 1,841-2,454 tx/s (docs/REAL_STATE.md).

## 100 GiB (bloat100gf), medians of N=3 with [min-max]

The same box type and gate (4,059-4,061 MHz), the same node code and arms, offered 1,500 tx/s (60 GB imported).

| | H (warm) | C0 (+2 cold reads) | C1 (+1 cold write) | S1 (all-cold, ceiling) |
|---|---|---|---|---|
| included tx/s | 1,445 [1,442-1,447] | 1,494 [1,494-1,495] | 1,496 [1,489-1,498] | **2,568 [2,554-2,579]** |
| gas per transaction | 52,302 | 47,391 | 52,296 | 52,311 |
| node CPU, us/tx (cgroup) | 402 [395-409] | 393 [392-409] | **1,090 [1,084-1,120]** | 987 [979-989] |
| merge children CPU, us/tx | 54 | 44 | 102 | 86 |
| serial thread: block build (P x), us/tx | 20.3 | **94.9** | 308.5 | 362.2 |
| serial thread: wait for r3's root, us/tx | 8.1 | 3.5 | **222.6** | 278.1 |
| device read, B/tx (reads/tx) | 1,326 (0.12) | 5,127 (1.05) | **46,861 (4.16)** | 46,636 (4.13) |
| device write, B/tx | 16,767 | 13,500 | **27,316** | 23,173 |
| merge bytes written, B/tx | 14,673 | 11,767 | **63,129** | 45,399 |
| r3 restarts in the window | 0 | 0 | 5 | 10 |
| anon peak, MB | 7,428 | 6,592 | 11,849 | 10,964 |
| block p50 / p99, ms | 421 / 456 | 374 / 419 | 321 / **2,821** | 314 / **5,029** |

r3 restarts about every 24 s under C1, so its growth per write can't be read from the memory lines between restarts
(sum.py's r3_grow_b_tx reads 3.4 KB there and 12.6 KB at S1). It is at least the rate that fills 4 x 1,536 MiB in 24 s at
1,500 writes a second, ~18 KB a write (est.), in line with 75 GiB's 21.9 KB.

### Per operation at 100 GiB

| Operation | Node CPU | Serial thread | Device | Memory |
|---|---|---|---|---|
| cold read, per key | ~0 | **+37.3 us** | +1.9 KB read, 0.46 reads | 0 |
| cold write, over its read | **+697 us** (merge children +58) | **+432.6 us** (+213.5 build, +219.1 waiting for r3's root) | **+51.4 KB rewritten by the merge** (12.5 pages), +41.7 KB read (3.1 reads), +13.8 KB written | ~18 KB or more in r3 (est.) |

From 75 to 100 GiB the cold read barely moves (36.5 to 37.3 us: it is one device read either way). The cold write grows
1.4x (307 to 433 us), and the merge rewrites 12.5 pages a write against 7.

### Throughput at the gas limit, 100 GiB

All-cold, the node includes **2,568 tx/s** (134 Mgas/s, 15% of the 909 Mgas/s limit). A full block of 9,557 all-cold
transfers takes **3.72 s against its 550 ms slot, 6.8x over** (est. from the median), with block p99 at 5.0 s.

| Dataset | All-cold ceiling, tx/s | Share of the gas limit | One full all-cold block | Cold read, serial | Cold write, serial |
|---|---|---|---|---|---|
| 10 GiB (3ac2cf5, replayed) | 9,370 [9,322-9,375] | 54% | 1.02 s (1.86x the slot) | 24.6 us (a5853e7) | 72.7 us (a5853e7) |
| 75 GiB | 3,214 [3,156-3,218] | 18% | 2.97 s (5.4x) | 36.5 us | 306.7 us |
| 100 GiB | 2,568 [2,554-2,579] | 15% | 3.72 s (6.8x) | 37.3 us | 432.6 us |

## Proposed per-operation costs

Rule: a block at the gas limit made of all-cold transfers must fit its 550 ms slot at the node's measured all-cold
ceiling (S1). With headroom h, an all-cold transfer must cost at least h x 909 Mgas/s / S1. The current 52.3k is
already paid. The rest is split between the transfer's two cold reads and its one cold write, in proportion to their
measured serial cost (the per-operation tables above). Serial time is the measured cap at every load here.
The per-operation differences alone, measured at a matched low rate, under-price the ceiling: at S1, r3's restarts and
the merges' contention raise the serial cost per transfer from 402 to 521 us at 75 GiB.

| Operation | Gas now | 10 GiB, h=1 | 10 GiB, h=2 | 75 GiB, h=1 | 75 GiB, h=2 | 100 GiB, h=1 | 100 GiB, h=2 |
|---|---|---|---|---|---|---|---|
| all-cold transfer (2 cold reads + 1 cold write) | 52,315 | 97,000 | 194,000 | 283,000 | 566,000 | 354,000 | 708,000 |
| warm read (in the hot set, or earlier in the transaction) | 100 | 100 | 100 | 100 | 100 | 100 | 100 |
| warm write | 2,900 | 2,900 | 2,900 | 2,900 | 2,900 | 2,900 | 2,900 |
| **cold read** (a present or an absent key) | 2,100 | 11,000 | 31,000 | 24,000 | 52,000 | 24,000 | 50,000 |
| **cold write**, over its cold read | 2,900 + 2,100 | 32,000 | 90,000 | 191,000 | 420,000 | **262,000** | 564,000 |
| new slot (0 to nonzero) | 250,000 (TIP-1000) | unchanged | unchanged | unchanged | at least the cold write | at least the cold write | at least the cold write |

The 10 GiB columns use the replayed ceiling at 3ac2cf5 (9,370 tx/s), split between reads and the write by a5853e7's per-operation serial costs; 75 and 100 GiB use a5853e7's ceilings, not yet replayed.

- **Price to the largest state validators must carry.** At 100 GiB with h=1, a cold read is priced 11x today's
  (24k against 2.1k) and a cold write 52x (262k against 5k). An all-cold transfer would then cost 6.8x a transfer today.
  The cold read's price is flat from 75 GiB up, because it is one device read. The cold write's price keeps growing with the state.
- **Most of the write's price is r3, not the merge.** At 75 GiB the cold write's serial cost is half root wait (155 of
  307 us), and its 21.9 KB of resident r3 growth forces a restart every ~40 s. r3 eviction of persisted subtries, and a
  root that doesn't read siblings from the device, cut the largest term. The merge's 7 pages a write
  (batched merge reads, partial adoption) is the next. Re-measure with this harness after each lands, before any repricing.
- **Warm stays at today's prices.** The H arm's per-transaction cost is the same at 10 and 75 GiB apart from the merge's
  fixed share, so only state outside the hot set needs a surcharge.

## The in-consensus hot set

- **Rule**: a key (account or slot) is hot for block B when some transaction of blocks B-N..B-1 read or wrote it, and it
  is among the C most recently touched keys (ties broken by the last transaction index, then the key's hash). Membership is
  read from the parent's set only, so a block's execution order doesn't change its prices. Inside a transaction, EIP-2929's
  warmth stays as it is.
- **N**: at least two merge windows (TL_D3_MERGE_K = 32 blocks), so N = 64. A hot write then lands on a page the merge
  window already dirtied, and on a trie path r3 already holds: the H arm measures ~0 extra merge bytes and 19 B of r3 per transaction.
- **C and validator memory**: each hot key needs its record resident (160 B for a slot, 224 B for an account, plus ~11 B of
  index) and its trie path in r3. Measured, a random key's path costs 9.2 KB at 10 GiB and 21.9 KB at 75 GiB. A worst-case
  hot set of random keys therefore costs ~9.4 KB a key at 10 GiB and ~22 KB at 75 GiB: C = 2^18 is ~2.5 GB and ~5.8 GB (est.),
  and C = 2^20 would not fit a 24 GiB validator at 75 GiB.
  **Proposal: C = 2^17 (131,072) keys at N = 64**, ~2.9 GB worst case at 75 GiB. With today's tip20 traffic (~10k
  distinct keys outside the seen set) the set never fills.
- **Exclusions**: the expiring-nonce seen set (one random new key per transaction) is never hot and stays under its fixed
  13,000 charge. Its storage moves out of the merge path in its own lane.

## Two boxes for a Rust replay at 75 GiB and up

A bench box lives 2 h (box-server's cap for create and patch). At 75 GiB, Rust 1.19.0's import of the dump alone
(scripts/verify/rust_replay.sh base: init, then init-from-binary-dump) took 80.5 min and wrote a 317 GB datadir,
so the loads and the replay can't share a box, and the import must stay off the box that measures. Use two
m4-metal-large boxes created together, both attached with attach_box:

- **R (replay)**, as soon as it is up:

      sudo -E env BIN_FROM=<bins> TL_FRONT_DISK3=<bundle> DS=bloat75gf SIZE_MIB=76800 sh scripts/storage/stage100.sh prep
      sudo -E env DS=bloat75gf SIZE_MIB=76800 sh scripts/storage/stage100.sh data
      sudo -E env DS=bloat75gf RETH=/data/storage/bin/tempo-reth bash scripts/verify/rust_replay.sh base

- **T (measure)**, nothing else on it: `run.sh setup`, then `run.sh arms 3 S1` with VERIFY=0. Each load keeps its chain
  in $SD/results/TAG.store. The heights it finalized are the node log's last "final ok/pending/fail N".
- Move each TAG.store and $SD/$DS/node-devnet/genesis.json from T to R with copy_files (~100 MB a chain at 75 GiB),
  then delete T. On R, once the base exists, run the three replays in parallel. `cp -a` of the base reflinks on R's XFS,
  so each copy is instant:

      sudo -E env DS=bloat75gf RETH=/data/storage/bin/tempo-reth RR_BLOCKS=<finalized> \
        bash scripts/verify/rust_replay.sh run <TAG.store> <genesis.json> /data/storage/rr-<TAG>

- **Not yet enough at 75 GiB.** The base leaves reth's pipeline at checkpoint 0, so each replay's block 1 runs
  MerkleExecute and IndexStorageHistory over the whole state: reth's ETA was 26 min for MerkleExecute alone. With
  the import's 80.5 min, R ran out of time (docs/REAL_STATE.md, "disk3 all-cold at 75 GiB"). This waits on
  rust_replay.sh's base advancing the pipeline past block 0. 100 GiB's import is longer still, so it can't fit either
  until then.

## Reproduce

```
sudo -E env DS=bloat10gf SIZE_MIB=10240 bash scripts/engine/gascost/run.sh setup
sudo -E env DS=bloat10gf bash scripts/engine/gascost/run.sh arms 3 H C0 C1 S1
# 75 GiB: DS=bloat75gf SIZE_MIB=76800 for setup, MTPS=1500 for arms; 100 GiB: DS=bloat100gf SIZE_MIB=102400, MTPS=1500
sudo python3 -I scripts/engine/gascost/sum.py /data/storage gc-bloat10gf-{H,C0,C1,S1}-r{1,2,3}
```

Not yet: a Rust 1.19.0 replay of these chains. xe_box.sh verify's first block was still indexing the 10 GiB genesis
after 3 minutes and was stopped to keep the box's time for the arms. The runs measure cost and change no node code.
