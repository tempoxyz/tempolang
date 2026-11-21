# Real-state benchmark

tempolang against Rust tempo (reth v1.19.0, `Tempo Version: 1.19.0`) on bloated
state: the same dump imported by both, then node startup and sustained txgen
load on one lone validator each. Thread:
https://pyramid.tehq.net/threads/315c369a-5954-469f-b500-fb8219f93303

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

## Commands

```
export SD=~/rsb/sd TL_FRONT=<bundle> TL_DATADIR_V1=1 CPUS=0-7 MEM_CAP=24G COLD=1 \
  SB_CG_ROOT=/sys/fs/cgroup/user.slice/user-1000.slice/user@1000.service/app.slice \
  TXGEN_TEMPO_BIN=<txgen>/release/txgen-tempo TXGEN_BENCH_BIN=<txgen>/release/bench
sh scripts/storage/setup.sh bin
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
| **Load, cold: tx/s** | **2,246 [2,211-2,248]** | **615 [600-618]** |
| Load, cold: Mgas/s | 117.5 | 32.2 |
| Load, cold: block p50 / p99 | 468 / 1,226 ms | 551 / 1,052 ms |
| Load, cold: disk read per tx | 5.9 KB | 34.8 KB |
| Load, warm: tx/s | 201 [200-201] (see below) | 720 [710-723] |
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
