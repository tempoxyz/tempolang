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

## Kv page pool and one root per block (2026-11-22)

Change: `node/state_disk.tl`'s engine RAM budget 512 -> 4096 MiB (kv's page
pool 256 MiB -> 2 GiB, its dirty budget 32,768 -> 262,144 pages), and the
root reuse: `sdk_final` commits the batch `st_persist_root` already staged
and rooted when every input `sdk_stage` reads is byte for byte what it was
then (`sdk_pack`: the lists and the listed records' fields), instead of
staging again and recomputing the same root. Thread:
https://pyramid.tehq.net/threads/181ecf07-b6a2-4148-b015-7c8011a9efd8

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
