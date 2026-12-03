# Disk budget: what 100k tx/s may ask of the NVMe, and what it costs in CPU

The published disk3 runs barely touch the device: 19 B to 3.8 KB read per
transaction, about 1% of the array, because DRAM and the page cache absorb
the reads. This page measures the bench box's NVMe ceilings, turns them into a
per-transaction budget at 100k tx/s, says what the CPU per IO must fall to
for the device (not the 8 node cores) to be the limit, and records the first
runs of the load mode built to reach the device (load.sh WORKLOAD=disk).

## 1. Device ceilings (fio, N=3 interleaved rounds, median [min-max])

Two m4-metal-large boxes, each with two 3.84 TB data NVMe as md RAID0 (512 KiB
chunk, ext4 noatime, lazy init off), governor performance, kernel
7.0.0-44-generic, AMD EPYC 9254, fio 3.36, test file 64 GiB, page cache
dropped before each round, 10 s + 2 s ramp per job. "CPU" is (usr+sys) x jobs
/ IOPS. Boxes of this plan ship with different drives: check the model.

- **Box F**: FRA, server sv_BDXM5E7vm0rpk, 2 x Micron 7450 MTFDKCB3T8TFR,
  `scripts/engine/fio_suite.sh /data OUT budget` (every job below) and
  `raw_suite.sh` (the CPU decomposition).
- **Box A**: AMS, server sv_g3PYaRLX3Nyoz, 2 x Micron 7500 PRO
  MTFDKCC3T8TGP, the six ceiling jobs only (the box the 100 GiB loads ran on).

Clocks: all-core average read from /proc/cpuinfo at the end of each suite,
3,160 MHz (F) and 3,024 MHz (A); not a load gate.

| Ceiling | Box F (7450) | Box A (7500 PRO) | Jobs x QD |
|---|---|---|---|
| 4 KiB random read, O_DIRECT io_uring | **2,057,441** [2,053,605-2,058,002] IOPS | **2,266,529** [2,261,340-2,268,202] | 16 x 128 (CPUs 0-15) |
| same, the node's 8 cores | 1,386,892 [1,327,210-1,439,020] | | 8 x 128 |
| same, one core | 188,480 [145,617-190,299] (5.30 us CPU/IO) | 190,002 (5.26) | 1 x 64 |
| 4 KiB random write, O_DIRECT | 1,240,378 [1,228,693-1,284,914] (FOB) | 1,297,793 [1,253,534-1,304,737] (FOB) | 8 x 32 |
| 1 MiB sequential write | **10.0 GB/s** [9.99-10.15] | **10.9 GB/s** [10.8-10.9] | 4 x 32 |
| 50/50 4 KiB random read/write | 798,551 r + 799,381 w | 958,144 r + 957,708 w | 16 x 128 |
| 70/30 4 KiB random read/write | 1,201,417 r + 515,029 w | | 16 x 128 |
| 16 KiB random read | (not rerun; 7.9 GB/s on the PM9A3 box, microbench.md) | | |

QD1 latency is 64.8 us p50 on both (one read at a time from the execution
thread caps it at ~15k reads/s). One core saturates at QD32: past it latency
grows linearly and IOPS do not.

**Random writes are fresh-out-of-box numbers**: both arrays were new (their
NAND not preconditioned), and a 10 s job does not reach steady state, which
for random writes is lower (not measured here: preconditioning 7 TB twice
does not fit a box's 2 h next to the loads). The budget below therefore puts the
store's writes on sequential bandwidth (what the merge writes) and treats
4 KiB random writes as unbudgeted.

### CPU per 4 KiB read, by path (box F, 1 job, QD64 unless noted)

| Path | CPU us/IO | IOPS one core |
|---|---|---|
| buffered `pread` that misses the page cache (psync, the store's read today) | **7.21** [7.17-7.24] (A: 7.18) | 13,929 (QD1) |
| buffered io_uring that misses (io-wq) | 6.91 | 144,644 (QD32) |
| libaio O_DIRECT | 6.16 | 162,251 (QD32) |
| O_DIRECT `pread` (psync) | 5.63 | 14,154 (QD1) |
| O_DIRECT io_uring, ext4 file on md | **5.30** [5.25-6.86] | 188,480 |
| + registered file and buffers | 4.83 | 207,039 |
| md RAID0 block device, no fs | 4.77 | 209,714 |
| one raw NVMe | 4.06 | 246,281 |
| one raw NVMe + registered file and buffers | **3.63** | 275,580 |
| NVMe passthrough (io_uring_cmd) | did not run on this box (raw_suite's ng jobs wrote no result); 2.93 on the PM9A3 box (microbench.md) | |
| page-cache hit, `pread` | 0.98 (microbench.md, PM9A3 box) | 1.02M |

At 16 jobs the same O_DIRECT file read costs 6.5-6.7 us (the device queue
backs up), at 8 jobs 5.8. The 5.0 us of microbench.md was a PM9A3 box on an
older kernel; on this kernel the same path is 5.3.

## 2. The budget at 100k tx/s

Eight node cores give 80 core-us per transaction; the device, per
transaction at 100k tx/s (box F; box A is ~10% more):

| Resource | Device ceiling | Per tx at 100k tx/s |
|---|---|---|
| 4 KiB random reads | 2.06M/s | **20.6 reads** (84 KB) |
| sequential write | 10.0 GB/s | **100 KB** |
| 4 KiB random reads with writes alongside (50/50) | 0.80M + 0.80M/s | 8.0 reads + 8.0 writes |

A mix uses the device's time as reads/20.6 + write bytes/100 KB, but less
than additively: the saturated mixed rows sum to 0.72 (50/50) and 0.79
(70/30), so a mix saturates near **0.75** of that sum. load.sh reports the sum
as `dev_util_pct` (100 = each side at its own ceiling; read ~75 as saturated
for a mix).

### What the transfer needs if nothing is cached

The 2-reads-2-writes transfer (sender's and recipient's balances; the
recipient uniform over 100 GiB of holders, the sender over millions), every
key a first touch:

| Component | Reads/tx | Write B/tx | Basis |
|---|---|---|---|
| sender balance, recipient balance | 2 | | one 4 KiB page each (v2: index bisect in RAM, then one page, DISK_NODE.md) |
| sender account, payer's pathUSD balance (3 in 4) | 1.75 | | coldload.md's key list |
| recipient receive policy (absent key) | 0-1 | | 1 unless the in-RAM index proves it absent |
| expiring-nonce ring and seen set | 0 | | resident (state_disk3_hot.tl) |
| merge rewriting the updated records (~3.75 updates/tx, est.) | | 11,000 | 4096 P(1-e^(-D/P))/D B/update at 100 GiB (P = 15.65M pages): 3.0 KB at D = 10M updates per merge (store_structures.md) |
| WAL | | 150 | ~40 B/update |
| blocks, receipts, transactions | | ~500 (est.) | |
| **total** | **~4.75** | **~11.7 KB** | |

That is 23% of the read ceiling plus 12% of write bandwidth: **~35% of the
device's sum at 100k tx/s**; with a mix saturating near 0.75 of the sum,
this workload saturates the device near **~210k tx/s** if nothing else
limits it. The device has room; the CPU does
not:

### What the CPU per IO must fall to

| | Reads/s | CPU at today's 7.2 us (buffered miss) | at 5.3 us (O_DIRECT io_uring) | at 3.6 us (raw + fixed) |
|---|---|---|---|---|
| this workload at 100k tx/s (4.75 reads/tx) | 475k | **3.4 cores** | 2.5 | 1.7 |
| the device saturated (2.06M) | 2.06M | 14.8 | 10.9 | 7.4 |

- For the device to be the limit at all, the node's 8 cores must issue 2.06M
  reads/s with time left for execution: **at most ~1 us per IO** if IO gets two
  cores, ~0.5 us with one. No kernel path measured here gets below 3.6 us; the
  remaining steps are polled completion queues (IOPOLL, needs nvme
  poll_queues at boot: 0 on these boxes) with SQPOLL, or a userspace driver.
- For this workload at 100k tx/s, IO must fit in ~1 core (12% of the CPU
  budget): **<= 2.1 us per read** at 4.75 reads/tx, or fewer reads per tx at
  today's cost. Bigger pages that pack hot records help only per IO: 16 KiB
  reads cost about the same CPU as 4 KiB.
- **O_DIRECT with our own cache, not buffered pread.** A buffered miss is
  7.2 us against 5.3 (O_DIRECT io_uring) or 4.8 (registered buffers) for the
  same device read, and the page cache double-caches what the record table
  holds while counting against MEM_CAP; a hit in our own table costs ~0.1 us
  against 0.98 us for a cached pread. The one thing buffered reads give,
  readahead for scans, the merge does not need (it streams with O_DIRECT
  already, DISK_NODE.md).

## 3. The load that reaches the device (load.sh WORKLOAD=disk)

`WORKLOAD=disk` is WORKLOAD=cold's uniform recipients plus senders spread
over every signable holder (LOAD_ACCOUNTS = SIGNABLE / (2 x TXGEN_PIPES)),
and LOAD_DROP=1: every second, POSIX_FADV_DONTNEED over every file of the
node's datadir copy (scripts/storage/diskio.py), so the page cache cannot
hold the store. Dirty and mapped pages stay (the kernel's rule), and the
record table is anonymous memory, untouched: what it holds is the node's
own cache, which is the point.

Dataset bloat100gfs: `SIZE_MIB=102400 BLOAT_BALANCE=16777215
SIGNABLE=4000000` (1,683,721,732 slots, 107.8 GB dump, generated in 63 s),
txgen with scripts/storage/txgen-fast-signers.patch. Working set: recipients
uniform over 4 x (HOLDERS - SIGNABLE) ~ 1.68B balance slots (~270 GB of 160 B
entries), senders 2M a phase (4 pipelines x 500k) with ~2.75 keys each (~5.5M
keys, ~1 GB): together far past the record table (TL_V3_RT_MIB: 4,096 MiB
under MEM_CAP=24G, 8,192 uncapped). Senders alone fit in the table; making
them outgrow it needs ~30M signable senders, which txgen's signer derivation
(~37 s per million) makes a slow phase start.

Every phase now reports (any WORKLOAD) the data device's IOPS, MB/s, ops and
bytes per transaction and, against DISK_CEIL (the box's fio ceilings), the
percentage used of each and dev_util_pct; node_* for the node cgroup's own
IO; and each process's read and write MB/s (/proc/PID/io) in
`<log>.d/disk-<phase>.procs`. `xe_box.sh show` prints them as
`disk_cold=util%:..,r_iops:..,w_iops:..,r_mbs:..,w_mbs:..,r_b_tx:..,w_b_tx:..,node_util%:..,top_proc_bw%:..`.

### Measurement rule: when the memory cap invalidates a row

MEM_CAP (memory.max of the node's cgroup, 24 GiB by default, no swap) is
there to make the state bigger than RAM. Page cache filling memory.max, with
the kernel reclaiming it (memory.events' max count rising), is the condition
being measured, not a fault: a row whose cgroup met memory.max through file
cache alone is valid. A row is INVALID(mem) only when:

- the node cgroup's memory.events counted an oom or an oom_kill (load's
  oom=1 is the same oom_kill), or
- the peak of anon+shmem (memory.stat, sampled every second through the
  run by scripts/storage/lib.sh) reached 90% of memory.max or more.

Every row records, beside memory.max and memory.peak: the peak of
anon+shmem and of file cache, memory.events' high, max, oom and oom_kill
counts, and memory.stat's workingset_refault_file and pgmajfault over the
run, so cache thrash shows in the row. `xe_box.sh show` prints them as
`anon_shmem_peak_gib=.. anon_shmem_pct=.. file_peak_gib=..
mem_events_high/max/oom/oom_kill=../../../.. refault_file=.. pgmajfault=..`
and the reason with the verdict, such as `INVALID(mem:oom_kill=1)` or
`INVALID(mem:anon+shmem=92.0%)`. `xe_box.sh rescore TAG...` recomputes saved
rows under this rule (from TAG.load.*.out and the samples in TAG.memstat);
a row from before the sampler, with no anon+shmem peak, says
`rescore: no samples, rerun` unless an oom already decides it. LOAD_DROP
and FADV_DONTNEED do not enter this rule; dropping the page cache before the
cold phase (COLD=1) still applies.

**Dec 2 ruling (23:48 PST): one rule for xe_box.sh and
scripts/engine/mio_sum.py.** A/B rows follow the rule above: INVALID(mem) on
an oom or oom_kill, or when anon+shmem reaches 90% of memory.max; UNSCORED
when no anon+shmem peak was sampled; otherwise valid, and labelled
`cap-bound` when the run reached memory.max (memory.events max > 0). Both
arms of an A/B run under the same cap. A cap or dataset change is a separate
decision, made with a before/after on the same commit.

## 4. First runs: disk3 at 100 GiB under WORKLOAD=disk (box A)

disk3 at main ea6864b (bundle 0.1.0-tempolang+8dcb69c40195: ea6864b plus
these harness scripts), box A, gate 4,053-4,060 MHz on CPUS 0-7, MEM_CAP=24G,
COLD=1, txgen 4 pipelines on CPUs 8-23,32-47, 50,000 tx/s offered, one 60 s
cold phase, arms interleaved A1 B1 A2 B2 A3 B3 (A1 rerun last after a harness
fault), N=3, medians. Import: 814 s, datadir 64.1 GB. **tx/s are
UNVERIFIED** (VERIFY=0: Rust's import of 100 GiB does not fit a 2 h box next
to these runs); the device and CPU columns are what this page is about.

| Arm | tx/s | dev reads/tx | read B/tx | writes/tx | write B/tx | read IOPS | read MB/s | write MB/s | dev_util | node CPU us/tx |
|---|---|---|---|---|---|---|---|---|---|---|
| A: WORKLOAD=disk, LOAD_DROP=1 | 898 [895-898] | **23.6** | **309,861** | 1.9 | 34,239 | 21,169 | 278 | 30.8 | **3.28%** | 2,094 |
| B: WORKLOAD=disk, LOAD_DROP=0 | 1,258 [1,257-1,271] | 13.5 | 137,349 | 4.9 | 41,465 | 17,146 | 174 | 52.4 | 2.35% | 2,103 |
| C: WORKLOAD=cold (20k senders), N=1 | 1,584 | 6.0 | 69,598 | 4.0 | 35,521 | 9,558 | 110 | 56.3 | 1.70% | 1,731 |

The busiest second reached 65-112k IOPS (5% of the read ceiling). The
fadvise pass over the datadir took 36 ms a second.

**The device is still 97% idle, and the node is 26x over its CPU budget.**
At 898 tx/s the node spends 2,094 us of CPU per transaction against the 80
us that 100k tx/s on 8 cores allows. The serial thread's wall time per
transaction is mostly the wait for r3's root (P lines, blocks of >= 100
transactions): root_us 927-957 us/tx in A, 581-593 in B, 464 in C; the
selection's merge 71 us/tx in A, 8.5 in B. So the next limit at 100 GiB with
cold senders is r3's root on cold keys, not the store's reads.

**Per transaction the store asks 5x the reads and 16x the read bytes the
budget allows.** Against section 2's ~4.75 reads/tx of 4 KiB, A reads 23.6
IOs of 13.1 KB on average (B 10.2 KB, C 11.5 KB): more reads per key than
one page, and each read 3x a page. md127's read_ahead_kb is 2,048 on these
boxes; whether readahead on the buffered preads or multi-page reads in v2
make the size is the next thing to measure (an A/B with read_ahead_kb 0 or
POSIX_FADV_RANDOM on the store file). At A's per-transaction demand the
device itself would cap the node at **~27k tx/s** (dev_util 3.28% at 898
tx/s), B's at ~53k, C's at ~93k: the store's IO shape, not the device, sets
those caps.

| Per tx at 100k tx/s | Budget (section 2) | Today (A) | Over by |
|---|---|---|---|
| device reads | <= 4.75 (natural), <= 20.6 (device saturated) | 23.6 | 5.0x / 1.15x |
| device read bytes | <= 19.5 KB (4.75 x 4 KiB) | 310 KB | 16x |
| device write bytes | <= 11.7 KB | 34.2 KB | 2.9x |
| node CPU (8 cores) | 80 us, of which IO <= ~10 us | 2,094 us | 26x |
| CPU per device read | <= 2.1 us (IO in 1 core), <= 1 us (device-bound) | 7.2 us (buffered pread miss, fio) | 3.4x / 7x |

Where the device's reads come from (<log>.d/disk-cold.procs: each process's
/proc/PID/io read_bytes over the measured window, grouped by its place in the
process tree; shares of the rows' sum, which is 1.5-1.9x what the device
served, since read_bytes counts readahead the process triggered):

| Run | validator root process (L) | stager (its long-lived child) | stager's short-lived children (merges) | other children |
|---|---|---|---|---|
| A1, A3 (drop) | 12% | 42-43% | 36-38% | 8% |
| B2, B3 (no drop) | 16% | 36-37% | 32% | 15% |
| C1 (WORKLOAD=cold) | 24% | 35% | 34% | 7% |

(A2 and B1 ran before the rows carried a parent pid.) Spread over A's 23.6
device reads/tx at an equal read size for every process (an assumption:
the rows give bytes, not IOs), L's own reads are **~2.8/tx**, the stager and
its merges **~19/tx**, the rest ~1.9. So the read path itself is within the
budget's ~4.75 reads/tx; the excess is the stager and its merges. The stager
also writes 29.8 of the 30.8 MB/s written. No process uses more than 2.2% of
the box's read or write bandwidth ceiling (write_bytes counts pages as they
are dirtied, so write rows can also exceed the device).

## 5. E2: disk3 at 100 GiB, all-cold vs DRAM allowed, cold and warm phases (bench box, FRA)

disk3 at b9b65d3 (bundle 0.1.0-tempolang+b9b65d3cae5b: origin/main 640fff4 plus
LOAD_BIOHIST and the txgen patch for 54fdbc0d), m4-metal-large (EPYC 9254, 2x
Samsung MZQL23T8 in md RAID0, kernel 7.0.0-44), gate 4,060 MHz on CPUS 0-7,
MEM_CAP=24G, COLD=1, TL_D3_R3_PROV=3, txgen 4 pipelines on CPUs 8-23,32-47,
50,000 tx/s offered, 60 s cold then 60 s warm phase, arms interleaved A1 B1 A2
B2 A3 B3, N=3, medians [min-max]. Dataset bloat100gf (stage100's default:
`SIZE_MIB=102400 BLOAT_BALANCE=16777215`, SIGNABLE unset; 1,683,721,732 slots,
107,758,438,184 B dump, sha256 5bae52e2c441...cdf3), not section 4's
bloat100gfs. Import: 779 s. This box's DISK_CEIL: riops=2,221,180,
wiops=1,298,383, rmbs=12,419, wmbs=8,079. **Row UNVERIFIED** (VERIFY=0).

| Arm, phase | tx/s | dev reads/tx | read B/tx | B/read | writes/tx | write B/tx | node CPU us/tx | cores | block p99 ms |
|---|---|---|---|---|---|---|---|---|---|
| A (LOAD_DROP=1), cold | 1,550 [1,544-1,564] | 12.63 | 154,405 | 12,226 | 1.23 | 23,042 | 1,416 | 2.19 | 8,280 |
| A (LOAD_DROP=1), warm | 1,134 [1,131-1,148] | 19.97 | 141,453 | 7,085 | 5.71 | 30,579 | 1,589 | 1.80 | 11,344 |
| B (LOAD_DROP=0), cold | 2,210 [2,210-2,226] | 4.39 | 49,672 | 11,328 | 2.15 | 24,079 | 1,337 | 2.95 | 4,131 |
| B (LOAD_DROP=0), warm | 2,274 [2,251-2,397] | 4.12 | 46,057 | 11,187 | 4.49 | 24,647 | 1,354 | 3.09 | 4,773 |

Use of the measured limits (percent of DISK_CEIL, medians; busiest second's IOPS):

| Arm, phase | read IOPS | read MB/s | write IOPS | write MB/s | dev_util | peak IOPS |
|---|---|---|---|---|---|---|
| A, cold | 0.88% | **1.94%** | 0.15% | 0.44% | 2.38% | 58,670 |
| A, warm | 1.03% | 1.29% | 0.50% | 0.43% | 1.73% | 92,585 |
| B, cold | 0.44% | 0.88% | 0.37% | 0.66% | 1.54% | 98,204 |
| B, warm | 0.42% | 0.83% | 0.79% | 0.70% | 1.52% | 122,500 |

**No resource saturates.** The most-used disk limit is read bandwidth in A's
cold phase, at 1.94%; the node used 1.8-3.1 of its 8 gated cores. Throughput is
set by the node's serial path (block p99 of 8-11 s in A), not by the device or
by CPU capacity. Dropping the page cache every second (A) costs 30% of tx/s
in the cold phase and 50% in the warm phase, against 2.9x (cold) to 4.8x
(warm) the device reads per transaction. In A's warm phase the reads get
smaller (7.1 KB, against 12.2 KB cold) and more numerous (20.0/tx).

**Read-size histogram and page-cache hit rate: not recorded.** LOAD_BIOHIST=1
ran in every phase, but every bio-<phase>.txt is empty, and the driver did not
keep bio-<phase>.err, so the cause (bpftrace 0.20.2 on kernel 7.0) is not
known. The next run keeps the .err files.

### E2 profile: queue depth, the validator's read stalls and where they come from

A second FRA m4-metal-large box, the same code (b9b65d3) and
dataset as above; this box's DISK_CEIL: riops=2,195,419, wiops=1,331,687,
rmbs=11,515, wmbs=8,069. Two runs, N=1 each, **UNVERIFIED**: e2A1
(LOAD_DROP=1, cold and warm, no perf) and e2P1 (LOAD_DROP=1, cold, with
stage100's PROFILE=1: perf cpu-clock and sched_switch -g on one validator
process for 30 s from 15 s in). LOAD_BIOHIST ran on bpftrace 0.27.1:
bpftrace 0.20.2 on kernel 7.0 refuses biohist.sh, first for str() on rwbs (a
char array, now used as is) and then at the verifier. tx/s: e2A1 cold 1,519
and warm 1,143; e2P1 cold 1,520, so perf cost nothing visible.

**Read sizes (device requests, bio_r_*).** e2A1 cold: 15.7 reads/tx,
184,495 B/tx, mean 11,725 B, p50 4,096, p90 20,480. Of the reads, 76.4% are
<= 4 KiB, 2.6% <= 8K, 10.9% <= 16K, 2.8% <= 32K, 4.4% <= 64K, 2.8% <= 128K,
none larger. Warm: 20.6 reads/tx, mean 6,986 B, 86.4% <= 4 KiB. 99.97% of
read requests carry the readahead flag. Page-cache hit rate (system-wide,
cachestat's estimate): 51.9% cold, 51.0% warm in e2A1; 75.1% in e2P1 cold.

**Queue depth (iostat -x 1, seconds with >= 2,000 reads/s in the load
phases).**

| Run | device | r/s med (p90) | r_await ms med (p90) | rareq-sz kB med | aqu-sz med (p90) | aqu-sz med, seconds with < 1,000 w/s |
|---|---|---|---|---|---|---|
| e2A1 | md127 | 21,473 (28,476) | 0.07 (0.25) | 9.0 | 1.84 (6.72) | 1.72 |
| e2A1 | each NVMe | ~10,750 (~14,200) | 0.07 (0.28) | 9.0 | 0.95 | 0.89 |
| e2P1 | md127 | 20,192 (27,311) | 0.07 (0.26) | 11.2 | 1.78 (9.82) | 1.61 |
| e2P1 | each NVMe | ~10,270 (~13,700) | 0.08 (0.30) | 11.3 | 0.95 | 0.86 |

The p90 of aqu-sz comes from write bursts (commits). Apart from those, the
node keeps **about 1.7 reads in flight on the array, ~0.9 per drive**, each
answered in ~70 us: the reads are issued nearly one at a time.

**The profiled process.** stage100's profile() takes the oldest
sx_validator_full (pgrep -o), here pid 95917. It reads 46.5 MB/s, ~23% of the
node's read bytes. Its child 96199 reads 153 MB/s and was **not** profiled.
Over the 30 s window, 95917 was on CPU 2.38 s (7.9%; R in 8.4% of 10 ms
samples), in D 9.9% of samples (folio_wait_bit_common 6.7%: waiting on a
device read) and in S 81.7% (futex_do_wait 76.2%: waiting on other
processes). Its 103,534 switches out were 59,543 futex waits, 42,909 blocking
reads, 413 fsync and 669 other. That is ~0.94 blocking reads per transaction
at 1,520 tx/s, and ~65 us of read stall per transaction (9.9% of 30 s over
~45,600 transactions).

**Where its blocking reads come from** (user frames symbolized with the syms of
a validator rebuilt from b9b65d3, byte-identical to the profiled ELF):

| Share | stack (innermost first) |
|---|---|
| 95.5% | v2d_read < v2_pget < v2_slot_k < sd2r_slot < d3_slot < bk_state_sload < tp_miss_slot < sx_sfind_s < hd_ent |
| 3.8% | v2d_read < v2_pget < v2_load_chain < v2_rd_load < v2e_advance_lim < sd2r_advance < d3x_advance < d3x_tick < d3_idle |
| 0.7% | v2d_read < v2_pget < v2_slot_k < sd2r_slot < d3_slot < bk_state_sload < pr_covers < _cold < pr_try |
| <0.1% | v2d_read < v2_pget < v2_acct_page < sd2r_account < d3_v2_account < d3_acct < bk_state_config_commitment < tp_cc_load < tp_miss_acct |
| <0.1% | v2d_read < v2_rd_load < v2e_advance_lim < sd2r_advance < d3x_advance < d3x_tick < d3_idle < d3_commit_to0 < d3_commit_to |

So in this process cold slot misses (tp_miss_slot) are read one buffered
pread64 at a time, and this agrees with the device's queue depth of ~1. Yet
this process spends 8x more time waiting on futexes than on reads. Whether the
process that does most of the reading (96199) is read-bound the same way
needs a profile of that pid: profile() should pick the top reader from
disk-<phase>.procs instead of pgrep -o.

### E2 prefetch A/B: TL_V3_PF and TL_D3_R3_PF at 100 GiB all-cold (diagnostic)

**UNVERIFIED, diagnostic only** (VERIFY=0, no Rust replay yet). Main 7ab6dd2,
one FRA m4-metal-large box with 2x Micron 7450 (not the Samsung drives of the
rows above, so compare these arms only with each other), DISK_CEIL
riops=2,029,813, wiops=1,236,435, rmbs=12,217, wmbs=9,302. bloat100gf,
WORKLOAD=disk LOAD_DROP=1, TL_D3_R3_PROV=3, 50,000 tx/s offered, 60 s cold
then 60 s warm, arms interleaved A1 B1 C1 A2 B2 C2 A3 B3 C3, N=3, medians
[min-max]. A: TL_V3_PF=0 TL_V3_PF_BLK=1 (a plain v2 bundle's default). B:
TL_V3_PF=4 TL_V3_PF_BLK=1. C: B plus TL_D3_R3_PF=1.

| Arm | cold tx/s | warm tx/s | cold reads/tx | read B/read, cold | <= 4 KiB, cold | <= 128 KiB, cold | pc hit, cold | aqu-sz md (drive) | r_await ms |
|---|---|---|---|---|---|---|---|---|---|
| A | 1,463 [1,425-1,472] | 1,182 [1,182-1,319] | 16.3 | 11,590 | 77.2% | 2.9% | 75.2% | 2.08 (1.07) | 0.09 |
| B | 1,556 [1,555-1,576] | 1,397 [1,390-1,405] | 15.1 | 11,688 | 75.7% | 2.6% | 76.1% | 2.38 (1.38) | 0.10 |
| C | **1,860 [1,810-1,869]** | **1,521 [1,503-1,521]** | 12.9 | 14,636 | 67.1% | 6.1% | 56.4% | **6.65 (2.86)** | 0.18 |

Reads/tx, sizes and the hit rate are the device requests from LOAD_BIOHIST
(bio_r_*, medians); aqu-sz and r_await are iostat -x medians over the seconds
with >= 2,000 reads/s and < 1,000 writes/s in the load phases. No read was
larger than 128 KiB in any arm.

Against A, B is +6% cold and +18% warm, and C is +27% cold and +29% warm.
C triples the array's queue depth (2.1 to 6.7), cuts device reads per
transaction by a fifth, and makes them larger (14.6 KB on average, 6% at
64-128 KiB). The device stays under 3% busy in every arm.

**The profiles do not show the steady-state reader.** profile() now takes the
process that read the most in a 2 s window 15 s after the RPC answers. At that
point the top reader is still startup work. In A it was d3x_child, waiting in
d3x_r3_settle. In B it was the state-root process, 84% in futex waits on r3's
root (r3_root < d3s_take < state_root). In C it was a merge child
(v2m_merge_g < v2m_child < _cold < v2m_start) that exited after about 3 s. Its
blocking reads were 95% v2_rewrite < v2_commit_data. The steady-state reader
needs the pick later in the phase (PROFILE_AT past the first blocks) or
repeated.

### E2 arm C rerun after the exit-86 fix, 150 s phases (diagnostic)

**UNVERIFIED, diagnostic only** (no Rust replay yet). Main 46ccd63 (it holds
the v3_pf re-read fix, #1050). One FRA m4-metal-large box with 2x Samsung
MZQL23T8, DISK_CEIL riops=2,218,430, wiops=1,305,690, rmbs=11,542,
wmbs=8,080. Arm C only (TL_V3_PF=4 TL_V3_PF_BLK=1 TL_D3_R3_PF=1), bloat100gf,
WORKLOAD=disk LOAD_DROP=1, TL_D3_R3_PROV=3, 50,000 tx/s offered,
**DURATION=150** (150 s cold, then 150 s warm), N=3. This box ran no A or B
control, so these rows don't measure C's gain.

| | cold | warm |
|---|---|---|
| tx/s, median [min-max] | 1,516 [1,437-1,535] | 1,100 [1,074-1,210] |
| block p50 / p99 ms | 296 / 11,858 | 301 / 12,750 |
| device reads/tx (bio) | 14.6 | 19.4 |
| bytes per read: mean, p50, p90 | 11,509, 4,096, 20,480 | 8,616, 4,096, 16,384 |
| <= 4K / <= 8K / <= 16K / <= 32K / <= 64K / <= 128K | 74.2 / 6.0 / 7.1 / 4.2 / 4.5 / 4.0% | 81.6 / 4.1 / 5.2 / 3.7 / 3.7 / 1.7% |
| page-cache hit rate | 54.4% (50.5-69.8) | 51.0% |
| node CPU us/tx, cores | 1,510, 2.29 | 1,639, 1.80 |

These are lower than the 60 s arm C rows above (1,860 cold, 1,521 warm). The
runs differ in phase length (150 s against 60 s), drives and commit, and no
control ran on this box, so the gap is not attributed.

**Queue depth** (iostat -x 1, seconds with >= 2,000 reads/s and < 1,000
writes/s inside the three load windows): md127 4.65 median (p90 8.85) at
29,320 reads/s; each NVMe 2.46-2.51 (p90 4.6), with r_await 0.19 ms (p90 0.28)
and 10.8 kB per request. The device is 2-2.6% busy.

**Steady-state reader: the reads come from short-lived forked processes.**
profile() picked the top reader 2 minutes into each load phase. In two runs
of three, that process exited within seconds, and in the third the top
reader was the store's setup child, which mostly sleeps. What the picks did
catch:

1. **The merger** (v2m_child, picked in run 1, alive ~5 s): 67,776 blocking
   reads, all synchronous single-page preads, 69% from
   v2_rewrite_run < v2_commit_data < v2m_merge_g and 31% from
   v2_rewrite < v2_commit_data < v2m_merge_g, under d3x_r3_settle.
2. **r3's reveal workers** (run 3: the top three readers at ~100 MB/s each,
   alive under a second): v2_read_pages < v3p_read < v3p_from_leaves <
   v3p_sum1 < r3_psum < r3_reveal1 < r3_put.
3. **The store's child** (d3x_child, run 2): its reads are in
   v2g_slot_hh < v2g_same < v2g_fill < v2b_given < v2_finalize_given <
   d3x_apply, and it sleeps 56% of the time (d3x_r3_settle) and waits on
   futexes 39% of it.

A per-pid profile cannot weigh these against each other. Splitting the
steady-state read stalls between sites needs an off-CPU profile of the whole
node cgroup over the load window (all sx_validator_full processes, forks
included).

## Reproduce

```
# fio ceilings, on the box's fresh /data (md RAID0 of the data NVMe, ext4, lazy init off)
N=3 scripts/engine/fio_suite.sh /data OUT budget && python3 scripts/engine/fio_summary.py OUT
sudo N=3 scripts/engine/raw_suite.sh OUT2   # its device names are the PM9A3 box's: point them at a data member
# the disk load
export SD=/data/storage DS=bloat100gfs SIZE_MIB=102400 BLOAT_BALANCE=16777215 SIGNABLE=4000000 \
  TXGEN_PATCH=scripts/storage/txgen-fast-signers.patch DISK_CEIL=riops=..,wiops=..,rmbs=..,wmbs=..
sudo -E sh scripts/storage/stage100.sh prep tempolang@disk3 && sudo -E sh scripts/storage/stage100.sh data
sudo -E env VERIFY=0 bash scripts/engine/xe_box.sh d3run dA1 $SD/bundle/tl-disk3 WORKLOAD=disk LOAD_DROP=1 TPS=50000
sudo -E env VERIFY=0 bash scripts/engine/xe_box.sh d3run dB1 $SD/bundle/tl-disk3 WORKLOAD=disk LOAD_DROP=0 TPS=50000
bash scripts/engine/xe_box.sh show dA1 dB1
```
