# kv2: the 2-read / 2-write steady-state model, measured at 100 GiB (2026-12-01)

Status: v1, 2026-12-01. Measured, no engine change. Question: does xe over disk3 sustain 100,000 tx/s when every
transaction reads and writes exactly two keyed state slots, and where does it break for a hot set, a Zipf law and
uniform keys over 100 GiB? The earlier answer was arithmetic (record table + WAL + r3 about 0.5-1 core; the merger 0 to
~10 cores depending on distinct pages; r3's memory unbounded). This note replaces it with box numbers.

**Answer: at 100 GiB and MEM_CAP=24G no distribution gets near 100k, and the first wall is r3, not the store.**
With r3 at its default budget (TL_D3_R3_MIB 1,536 per worker) xe over disk3 includes 5.6-5.9k tx/s on the hot set,
3.1-3.2k on Zipf and 1.7-1.9k on uniform keys, flat from 50k to 150k offered: the leader waits on r3's root
165-415 us per transaction, and r3 restarts every ~15-20 blocks (4-5 s stalls). Lifting r3's budget (a diagnostic at
96G) moves the hot set to 57.7k (65k over the second half, full blocks), but Zipf (9.4k) and uniform (4.2k) stay
root-bound: r3 reads cold trie paths at ~80-175 us per transaction and grows to 37-39 GB. Hard memory reaches 24.2 GB on the hot set and 52-54 GB on the others, so even the hot set's fix does not fit today's 24G cap without eviction.

## The workload (scripts/storage/load.sh WORKLOAD=kv)

A pathUSD transfer that pays its fee in pathUSD: the sender's one balance slot (read, fee and amount debited,
written) and the recipient's (read, credited, written) are its only keyed slots. Everything else it touches is the
same few slots for every transaction (the fee manager's balance, the token's policy, the expiring-nonce ring).
xe takes it on its hot shape (every busy XP line has x3_hot = n). KV_DIST picks both keys:

| KV_DIST | senders (per txgen pipeline, 4 pipelines) | recipients |
|---|---|---|
| hot | uniform over 1,250 (5,000 in all) | uniform over 65,536 holders (KV_HOT) |
| zipf | Zipf(0.99) over 524,288 (rank 1 per pipeline) | Zipf(0.99) over the 1.68B-slot dump's ~419M unsignable holders |
| uniform | uniform over 524,288 (2.1M in all) | uniform over the same ~419M holders |

- Dataset bloat100gfz: SIZE_MIB=102400, SIGNABLE=4194304 (4M signable senders), BLOAT_BALANCE=1099511627775
  (2^40 - 1, so a Zipf-hot sender never runs out of fee token; at bloat10gf's 16,777,215 the rank-1 sender failed
  with insufficient funds within a second). 1,683,721,732 slots, 107.8 GB dump, generated in 72 s; disk3's datadir v2
  import 14 min, 63 GB.
- txgen at ca43732 with scripts/storage/txgen-kv.patch: the fast-signers patch (one parent key, signers derived in
  parallel, no per-sender nonce reads for expiring-nonce workloads, so cold senders stay cold) plus select: { zipf: s }
  for account and address pools (rejection-inversion, O(1) a draw over any pool size; unit tests check the law at
  n = 1,000 and the edges at n = 419M).
- Senders are limited to the signable range, so the uniform sender set is 2.1M keys, not 419M. Every slot's page is
  a keccak of the address, so distinct pages per merge window are the same as for 419M; the read-miss rate is a
  little lower.

## Method

One m4-metal-large (FRA, EPYC 9254, server sv_M3BeabmLK5Lnb), performance governor, loopback NOTRACK, clock gate
4,060 MHz before every run (valid in all). tempolang main a5853e7e5 (scripts changed only: this note's load.sh and
patch). Bundle: STATE_FILES=xe XE_COLD=disk3 (xe over disk3, defaults, xe's intake on). scripts/engine/xe_box.sh
d3run, CPUS=0-7, MEM_CAP=24G, COLD=1, TXGEN_PIPES=4, TXGEN_CPUS=8-23,32-47, --max-pending 0, cold phase 45 s,
VERIFY=0. Per run, beside it: scripts/engine/loadprof/psamp.py (serial thread and per-process CPU) and the node
cgroup's memory.stat every 2 s; scripts/engine/kv_sum.py reads both with the node log.

- **Default arm (xd)**: the nine cells, N=1, in one round; the three offers agree to within 6% in every
  distribution, so the cell's rate does not depend on the offer.
- **Diagnostic arm (xdU)**: TL_D3_R3_MIB=16384 and MEM_CAP=96G (not a scoreboard configuration: the cap is 4x),
  150k offered, N=3 interleaved with the distributions rotating.
- **Not verified.** Rust tempo's replay needs its own import of the dataset first (over an hour at 100 GiB), which
  the box's lifetime did not allow beside the matrix; every row is UNVERIFIED. The workload is a protocol-valid
  pathUSD transfer that xe already runs on bloat1gf, and the rates here are far below what xe proved at 1 GiB.

## Results

Included tx/s is load.sh's (the phase from its first transfer); "2nd half" is the second half of the busy blocks by
the P lines' wall clock, which leaves out the warm-up. Node CPU is load_cold.cpu_us_tx (budget.py's figure). L is
xe's leader per included transaction from the XP lines (sel + exe + seal + fin), of which "root wait" is the part
of exe spent waiting on r3 (x3_root_us); "L less wait" is against the 10 us serial budget.

| arm | dist | offered | included tx/s | 2nd half | node CPU us/tx | L us/tx (root wait / less wait) | device read B/tx | merge CPU us/tx, B/tx | block p50 / p99 ms |
|---|---|---|---|---|---|---|---|---|---|
| xd | hot | 50k | **5,884** | 5,320 | 532.7 | 174.8 (164.8 / 10.0) | 12,136 | 52.0, 19,223 | 262 / 5,312 |
| xd | hot | 100k | **5,724** | 4,986 | 536.5 | 177.3 (167.4 / 9.9) | 12,368 | 52.5, 17,949 | 263 / 5,494 |
| xd | hot | 150k | **5,599** | 4,757 | 541.5 | 181.0 (170.6 / 10.5) | 12,650 | 53.4, 19,597 | 257 / 5,337 |
| xd | zipf | 50k | **3,156** | 3,137 | 922.8 | 272.3 (251.3 / 21.0) | 58,284 | 80.6, 30,960 | 98 / 4,202 |
| xd | zipf | 100k | **3,066** | 2,910 | 928.8 | 273.4 (247.6 / 25.8) | 61,270 | 83.6, 32,750 | 77 / 4,222 |
| xd | zipf | 150k | **3,235** | 3,273 | 915.1 | 265.1 (246.5 / 18.6) | 58,452 | 86.0, 32,570 | 69 / 4,233 |
| xd | uniform | 50k | **1,746** | 1,684 | 1,644.5 | 431.2 (400.2 / 31.0) | 137,650 | 117.7, 46,427 | 69 / 4,075 |
| xd | uniform | 100k | **1,814** | 1,766 | 1,627.3 | 421.8 (388.5 / 33.3) | 134,043 | 115.9, 44,703 | 69 / 3,997 |
| xd | uniform | 150k | **1,869** | 1,630 | 1,599.7 | 449.4 (416.6 / 32.8) | 130,821 | 121.4, 46,507 | 63 / 3,805 |
| xdU | hot | 150k | **57,733** [57,733, 57,623, 57,995] | 65,404 | 80.6 | 14.6 (4.5 / 10.0) | 1,412 | 8.3, 1,355 | 324 / 1,828 |
| xdU | zipf | 150k | **9,447** [9,447, 9,403, 9,504] | 11,731 | 357.2 | 99.2 (81.5 / 17.7) | 45,802 | 46.1, 11,088 | 341 / 685 |
| xdU | uniform | 150k | **4,234** [4,256, 4,234, 4,125] | 5,205 | 785.5 | 204.1 (174.6 / 29.4) | 106,380 | 90.9, 22,568 | 229 / 504 |

## Where the 100k target breaks

- **hot (70k keys)**: at the default budget r3's resident tries for 70k random keys' paths outgrow 1,536 MiB per
  worker, so r3 restarts every 15-20 blocks (each a 4-5 s root while it merges in line and rewarms) and between
  restarts roots ~220 ms a block of ~3k transactions. 5.6-5.9k. With the budget lifted r3 settles at 9.1 GB (2.3 GB a
  worker), roots fall to 13-40 ms a block, blocks fill to the gas limit (31,890 transfers) and the leader runs at
  10.0-10.2 us/tx less its root wait: **at the serial budget**. The hot set breaks at the leader and the block's gas
  limit, near 100k (est.: 31,890 a block at the 324 ms p50 interval is 98k), once r3 keeps its working set.
- **Zipf(0.99) over 419M**: the tail makes most keys cold. r3 grows without bound (37.0 GB in 45 s at the lifted
  budget) and its root costs ~80 us per transaction reading trie paths (45.8 KB device read a transaction); 9.4k.
  At the default budget it restarts instead: 3.1-3.2k.
- **uniform**: every key cold: ~175 us of root a transaction, 107 KB read a transaction, r3 39.4 GB; 4.2k lifted,
  1.7-1.9k at the default.
- The store itself is not the wall in any cell: the leader's own work less the root wait is 10 (hot), 17.7 (Zipf)
  and 27.7 (uniform) us/tx, and the merger's CPU is 8.3, 46 and 91 us/tx at the rates reached (merge bytes 1.35,
  11.1 and 22.6 KB a transaction).

## Against the arithmetic

- Record table + WAL + r3 "~0.5-1 core" at 100k: measured, r3 alone is the cap. Its cost per transaction is the
  trie path of each cold key (tens of us of root wait per key at 100 GiB), so at 100k uniform it would need ~17 s of
  root per second of blocks: off by more than an order of magnitude, and serial on the leader's root wait.
- Merger "0 to ~10 cores": measured 8.3 us/tx (hot) to 91 us/tx (uniform) of merge CPU, i.e. 0.8 cores and 9.1 cores
  at 100k (est., linear): the estimate's range holds, uniform at its top.
- r3 memory "unbounded": confirmed. 9.1 GB for 70k hot keys, 37-39 GB in 45 s for Zipf and uniform; at 24G the
  restarts replace growth with stalls. Eviction of persisted subtries (r3_bound.md, off by default) is the lever.

## Memory by component (peaks)

| arm, dist (150k) | r3 MiB (largest worker) | record table MiB | cgroup anon / shmem / file GB | hard GB |
|---|---|---|---|---|
| xd hot | 3,483 (879) | 187 | 10.84 / 5.51 / 13.22 | 16.35 |
| xd zipf | 5,540 (1,391) | 255 | 11.7 / 5.53 / 15.11 | 17.03 |
| xd uniform | 4,807 (1,214) | 327 | 11.57 / 5.52 / 15.42 | 16.82 |
| xdU hot | 9,090 (2,293) | 1,235 | 16.22 / 7.88 / 23.97 | 24.22 |
| xdU zipf | 36,978 (9,259) | 417 | 45.06 / 6.55 / 33.91 | 51.77 |
| xdU uniform | 39,357 (9,853) | 407 | 47.25 / 6.1 / 34.73 | 53.53 |

- r3: the memory line's r3 MiB (r3's workers' trie nodes in use); table: the record table's entries (its budget
  4 GiB at 24G, 8 GiB at 96G); hard: anon + shmem + kernel - reclaimable slab of the node cgroup; file: the page cache
  it was charged. Delta layers and versions have no counter of their own: they sit in shmem (the stager's ring and
  pages, 5.5-7.9 GB) and anon.

## The model at 100k tx/s: modelled, not measured

Every number in this section is an estimate. Each cell takes a per-transaction or per-key figure measured above and multiplies it by 100,000 tx/s and 2 keys per
transaction. The hot set comes from the diagnostic arm (r3's budget raised), because that is the only arm where r3 holds
its working set. Zipf and uniform come from the same arm. Every cell is *(est.)*. The node gets 8 cores (CPUS=0-7),
the leader 10 us/tx (one core at 100k), and MEM_CAP 24 GiB (25.77 GB).

| Component at 100k | hot (70k keys) | Zipf(0.99) | uniform | measured from |
|---|---|---|---|---|
| Leader (L), on CPU, less its root wait | 10.0 us/tx: **1.0 core, at the serial budget** | 17.7: 1.77 cores of serial work, **over the budget** | 29.4: 2.94, **over** | XP lines, xdU |
| L's wait on r3's root | 4.5 us/tx: fits inside the 10 us interval | 81.5: **8 s of root a second** | 175: **17.5 s a second** | x3_root_us, xdU |
| Merger | 8.3 us/tx: 0.83 core | 46: 4.6 cores | 91: 9.1 cores | stx mergecpu, xdU |
| Rest of the node (front workers, admission, r3 workers, stager, feeders) | 61.7 us/tx: 6.2 cores | ~293: 29 cores | ~665: 66 cores | load.sh's node cgroup CPU less the rows above, xdU |
| **Node** | **80.6 us/tx: 8.1 cores** (the 8-core budget is 80) | **357: 36 cores** | **785: 79 cores** | load_cold.cpu_us_tx, xdU |
| Device reads | 1.4 KB/tx: 0.14 GB/s, ~34k reads/s | 46 KB/tx: 4.6 GB/s, **~1.1M 4 KiB reads/s** (one PM9A3's ceiling) | 106 KB/tx: 10.6 GB/s, **~2.6M/s** (over the box's two disks, ~2.2M (est.)) | io.stat; REAL_STATE.md "NVMe 4 KiB random reads" |
| Merge writes | 1.35 KB/tx: 0.14 GB/s | 11.1 KB/tx: 1.1 GB/s | 22.6 KB/tx: 2.3 GB/s | stx mergemb |
| r3's tries | **9.1 GB, flat** (the key set is fixed) | ~44 KB a new key (37 GB over ~0.85M keys in 45 s): **~8 GB/s of growth** with no eviction | ~100 KB a new key (39 GB over ~0.38M): **~20 GB/s** | memory line, xdU |
| Stager ring and pages (shmem) | 7.9 GB | 6.5 GB | 6.1 GB | cgroup memory.stat |
| Page cache it keeps | 24 GB at the 96G cap; at 24G only what is left after the rest | | | cgroup memory.stat |
| **Hard memory** (anon + shmem + kernel) | **24.2 GB: 94% of the 24G cap** before any page cache | grows with r3 | grows with r3 | cgroup memory.stat |

What the model says:

- **hot**: 100k fits on CPU only just (8.1 of 8 cores, the leader at 10.0 of 10 us), and does not fit in memory.
  r3's 9.1 GB plus the stager's 7.9 GB leaves the 24G cap with ~1.5 GB of page cache. The hot set needs r3 to hold
  its working set in less memory (eviction of persisted subtries, docs/engine/r3_bound.md) and 10-20% less CPU
  outside the leader.
- **Zipf and uniform**: no single component is enough. The leader's own work is over the serial budget (17.7 and
  29.4 us/tx), r3's root would need 8-17 times the wall time it has, the merger needs 4.6 to 9 cores alone, and the
  device reads reach one disk's 4 KiB ceiling (Zipf) or exceed two (uniform). Any cold-key load at 100k needs reads
  that are not on the leader's path, r3 work that is not serial with the block, and fewer device reads per key
  (today 5.6 and 13 4 KiB reads per cold key).
- The arithmetic this note started from got the merger right (0 to ~10 cores) and r3 wrong: it is the largest cost
  and the only serial one.
- These cells extrapolate rows at 4-58k up to 100k linearly. Per-transaction costs that fall with batch size
  (recovery, merges per window) would come in lower, and the hot set's page cache would have to shrink.

## Reproduce

    # box: stage100.sh prep, then the dataset and disk3's import
    SD=/data/storage DS=bloat100gfz SIZE_MIB=102400 BLOAT_BALANCE=1099511627775 SIGNABLE=4194304 \
      TXGEN_PATCH=scripts/storage/txgen-kv.patch sudo -E sh scripts/storage/stage100.sh prep data
    GROUP=imp-d3 AXES=import sudo -E sh scripts/storage/stage100.sh import tempolang@disk3
    STATE_FILES=xe XE_COLD=disk3 sh scripts/harness/pack.sh $SD/bundle/tl-xed3
    # one cell (psamp.py beside it for the per-process figures)
    VERIFY=0 sudo -E bash scripts/engine/xe_box.sh d3run kv-xd-zipf-150k-r1 $SD/bundle/tl-xed3 DS=bloat100gfz \
      TPS=150000 WORKLOAD=kv KV_DIST=zipf TXGEN_PIPES=4 TXGEN_CPUS=8-23,32-47 DURATION=45 [MEM_CAP=96G TL_D3_R3_MIB=16384]
    python3 scripts/engine/kv_sum.py $SD kv-xd-zipf-150k-r1 $SD/bundle/tl-xed3.syms

## Gaps

- No Rust replay (above); no disk3-only arm (the box's slot went to the r3 assignment work); 45 s phases, so the hot
  diagnostic's 57.7k still includes a ~20 s warm-up (65k over the second half, rising).
- psamp's per-process CPU misses short-lived forks (r3's workers after a restart, the merger): its window total is
  below load.sh's cgroup figure, so per-process rows are lower bounds and the node total is load.sh's.
