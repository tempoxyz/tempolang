# r3 against reth's sparse-trie state root task

The same writes into the same tries, on one bench box and the same cores: r3
(store/r3.tl, docs/engine/r3.md) against reth's state root task as reth's
engine runs it (DefaultStateRootStrategy: ArenaParallelSparseTrie, proof
workers over MDBX, the trie kept across blocks).

Scripts: scripts/engine/reth_h2h/ (h2h.sh runs both engines interleaved;
build.sh builds the reth side, sr-h2h, against a pinned reth revision).

## Workload

r3_bench's (scripts/engine/r3_bench.sh): per transaction an expiring-nonce
insert, a ring update and a delete in one storage trie (3M ring, 1M window),
and 2.75 balance writes into 4 token tries of 2,000 hot slots, plus 3 fee
writes a block; 40,000 transactions per 400 ms block, the producer paced to
the block time. sr-h2h generates every key and value with r3_bench's mixer,
so with no bloat both engines hold the same state: reth's root equals r3's
(root8 12398083158574613256 after 10 blocks at the defaults).

Shapes: no bloat; the 10 GiB shape (41M leaves per token trie, 10.25M
accounts). r3_bench's bloat is virtual (its provider fabricates summaries);
reth's is real: 164M storage leaves and 10.25M accounts written to MDBX
(12 GB, page cache warm).

reth side: one state root task per block through
`DefaultStateRootStrategy::spawn_state_root`, its updates as pre-hashed
`HashedPostState` messages, one per transaction (as its execution hook sends
them); the trie published after each root and reused by the next block, its
proof workers reading the generated state (the database stays at the fill,
as between reth's persistences, so no pruning). 5 unmeasured blocks, then 10
measured. Pools at reth's defaults for the 16 cores (64 storage and 64
account proof workers, full pool for a large block). Built release with
`-C target-cpu=native`, jemalloc, asm-keccak and the keccak cache, as
reth's node builds.

Metrics: worker CPU per transaction is every thread's CPU but the producer's
(r3: its workers' process CPU); close-to-root is the wall time from the
block's last write to its root; hashes count keccak calls (r3's counter;
for reth a per-thread counter patched into alloy-primitives), split by
thread.

## Results

Bench box m4-metal-large FRA (EPYC 9254, server sv_XDO7NYJGD5Pgw), cpufreq
governor performance, THP madvise, bench cores at 4,044 MHz median under
load; both engines on CPUs 0-15; tempolang 74c790e05, reth b7cc5f53; r3 R=8,
FLUSH 16384, AHK 4; N=3 interleaved, median (range).

| shape | engine | close-to-root ms | worker CPU us/tx | hashes/tx | memory |
|---|---|---|---|---|---|
| no bloat | r3 | 9.62 (9.50-9.93) | **3.38** (3.38-3.43) | 7 | 1,079 MiB live tries |
| no bloat | reth | 22.14 (21.91-25.79) | **66.39** (66.14-66.56) | 17.9 | 628 MiB anon + 355 MiB MDBX pages |
| 10 GiB | r3 | 11.32 (11.23-11.64) | **3.93** (3.93-3.98) | 8 | 2,444 MiB live tries |
| 10 GiB | reth | 37.66 (37.33-40.49) | **81.47** (81.18-82.17) | 26.5 | ~690 MiB anon + 2.37 GB MDBX pages |

r3's memory is its workers' live units (plus its 528 MiB shared mapping);
reth's is the process's anonymous RSS and the MDBX pages it touched.

### Where reth's time goes (10 GiB)

| part | us/tx | hashes/tx |
|---|---|---|
| proof workers (proof fetching over MDBX) | 17.4 | 3.9 |
| sparse-trie task and its storage jobs (reveal, update, hash) | 63.2 | 22.6 |
| hashing task, other | 1.0 | - |

Profile (perf, frame pointers, same run): keccak 18.8% of all samples; the
arena trie's walks and RLP (`update_cached_rlp`, cursor seek/next/pop)
about 15%; rayon and crossbeam scheduling about 5%; the persistence maps
(BranchNodeCompact inserts) about 2%; sorts and allocation about 4%. So
reth's cost is the sparse trie's update and hashing, not proof fetching: it
hashes about 3x as often per transaction as r3, consistent with every
storage job pass (about 700 a block) rehashing the nonce trie's upper
levels.

Pruning after every block (stricter than reth's node: the block
persisted, only its changed nodes kept; `H2H_PRUNE=1`; N=1, with another
job on other cores, indicative): 72.6 / 93.5 us/tx (no bloat / 10 GiB),
about 41 ms to root, proof workers up to 23 us/tx and 10.6 proof hashes/tx,
362-409 MiB anon.

## With reth's pruning on (its default persistence cycle)

reth's node prunes its sparse trie after each persistence: once more than 50
blocks are in memory (persistence_threshold) it persists all but the newest 5
(memory_block_buffer_target) and the next block's task prunes every node last
changed before the oldest in-memory block (state_root_strategy's
sparse_trie_prune_target, SparseStateTrie::prune). sr-h2h does the same with
`H2H_PERSIST=50 H2H_BUFFER=5`: it holds each block's hashed state and trie
updates in memory, persists the oldest to MDBX on the producer thread (not
counted in worker CPU), and passes the in-memory chain to the next task.
`H2H_PRUNE_LOG=1` logs reth's prune summary; patch_reth.py adds the storage
nodes each prune frees (reth drops that count). A persist then prune lands
every 46 blocks, so the runs are 5 unmeasured and 140 measured blocks (3
prunes), and r3 runs 140 blocks too.

Bench box m4-metal-large FRA (EPYC 9254), another box than the table above
(bench cores at 3,678 MHz median under load, against 4,044 there), performance
governor; both engines on CPUs 0-15; tempolang f5d195382, reth b7cc5f53; N=3
interleaved, a fresh copy of the generated datadir per reth run. Pruned and
unpruned reth reach the same root (root8 7655881902176194142 no bloat,
10425107832240469736 at 10 GiB, after 145 blocks).

| shape | engine | close-to-root ms med / p90 / max | worker CPU us/tx | hashes/tx | memory over the run |
|---|---|---|---|---|---|
| no bloat | r3 | 9.67 / 9.75 / 9.86 (med 9.46-9.69) | **3.43** (3.40-3.45) | 7 | 1,097 MiB live tries, flat |
| no bloat | reth, pruning | 6.40 / 35.3 / 49.9 (med 6.35-6.44) | **62.21** (62.12-62.29) | 17.6 | anon RSS 836-854 / 2,617-2,629 / 4,248-4,252 MiB (min / med / max) |
| no bloat | reth, no pruning (N=1) | 2.85 / 19.9 / 44.2 | 55.30 | 18.1 | anon RSS 586 / 1,259 / 1,285 MiB |
| 10 GiB | r3 | 11.20 / 11.32 / 11.91 (med 11.15-11.26) | **3.93** (3.93-3.96) | 8 | 2,463 MiB live tries, flat |
| 10 GiB | reth, pruning | 8.20 / 42.8 / 54.7 (med 7.97-8.35) | **78.54** (78.44-78.66) | 26.2 | anon RSS 944-954 / 3,020-3,022 / 4,979-4,993 MiB |
| 10 GiB | reth, no pruning (N=1) | 4.56 / 38.6 / 53.4 | 73.26 | 27.2 | anon RSS 653 / 1,329 / 1,355 MiB |

r3's close-to-root columns are its own run's median, p90 and max of round 1;
reth's likewise (round 2 shown for p90 and max of the pruned rows).

What each prune freed (the same in every run, both shapes): 3,411,583 to
3,412,237 storage nodes, 0 account nodes, 0 storage tries evicted (all 6 tries
are hot and stay), about 60 ms each (`sparse_trie_prune_duration`), after the
root is sent.

Reading it:
- Pruning costs reth CPU: 62.2 / 78.5 us/tx against 55.3 / 73.3 unpruned over
  the same 140 blocks (+12% / +7%). The extra is proof fetching: the proof
  workers go from 4.7 to 10.9 us/tx (and proof hashes from 0.4 to 1.2 a tx) as
  the pruned paths are fetched again. The sparse trie's own work is unchanged
  (about 50 / 67 us/tx). r3 stays 18x / 20x lower.
- Over 140 blocks reth's median close-to-root is lower than over the 10 blocks
  of the table above (6.4 / 8.2 ms against 22 / 38) and lower than r3's (9.7 /
  11.2), but its tail is not: p90 35-43 ms and max 50-55 ms, against r3's p90
  9.8 / 11.3 ms, which stays within about 1 ms of its median.
- Memory: the RSS climbs between persistences from about 0.85-0.95 GB to 4.2-5.0
  GB, because the 46 unpersisted blocks' hashed state and trie updates are held
  in memory (as reth's in-memory chain holds them); the unpruned runs hold none
  and stay at 1.3 GB. The sparse trie's own share cannot be separated from that
  in RSS; what pruning removes from it is the 3.41M storage nodes a prune frees,
  whose drop shows in the run's minimum (0.84 / 0.95 GB right after a prune,
  against 1.26 / 1.33 GB steady without pruning). r3 holds 1.1 / 2.5 GB of
  resident tries and nothing else: it has no eviction yet.
- For r3's eviction: reth's epoch rule frees 3.4M nodes (about 0.4 GB) a
  persistence and pays for it with about 6 us/tx more proof fetching over MDBX.
  The same rule in r3 (evict subtries whose writes the store has persisted)
  would pay its reveals from disk3, so the cost to watch is its reveal path's
  per-node cost, not the eviction itself.

## Lessons

For reth, from r3:
- Hash the upper levels once at the close: a hash-ahead depth cutoff and
  hot leaves hashed once a block (r3 8 hashes/tx against 26.5).
- Keep the hot paths resident (the nonce ring and hot balances) instead of
  pruning and refetching them.
- Fixed worker ownership of first nibbles instead of rayon jobs and
  channels (about 5% of reth's samples are scheduling).

For r3, from reth:
- Epoch eviction: at each persistence reth drops every node changed before
  the oldest in-memory block, 3.41M storage nodes (about 0.4 GB) here, while
  r3 keeps 1.1-2.5 GB of resident tries; that is the model for evicting
  persisted subtries (measured in "With reth's pruning on" above).
- On-demand fetches are affordable: reth's proof fetching over MDBX costs
  17-23 us/tx even pruning every block, so r3 can evict and reveal from
  disk3 at a cost well under its own budget per transaction.

## Why r3's median close-to-root is above reth's

r3's close-to-root is the block's hashing, done at the close: each of its 8
workers takes about 15-17k marked writes a block, under FLUSH 16,384, so no
hash-ahead pass runs inside a block (the 100 GiB arm: worker_us_tx ahead
0.01, phase1 2.24, so 11.2 ms of phase 1 a worker against 11.3 ms to the
root; wakes, barriers, phase 2 and the fold are about 0.2 ms). reth hashes
as the updates arrive and leaves less to the end, at 10x the CPU. The late
passes (store/r3.tl r3_config_tail, docs/engine/r3.md "The close's
timeline and the late passes") hash before the block ends; on the Hand they
cut the close's hashes 5.5-6x; on the box (Results, 2026-12-02) TAILS 1
takes close-to-root to 0.98 / 2.66 / 3.05 ms at no bloat / 10 / 100 GiB,
below reth's. Box A/B:
`R=8 TXS=40000 BLOCKS=140 BLOATS="0 41000000 420000000" TAILS="0 1 1024"
CPUS=0-15 sh scripts/engine/r3_bench.sh 3`.

## r3 over disk3's provider on reth's keys

scripts/engine/r3_v3_bench.sh (store/drivers/r3_v3_bench.tl) builds a
datadir v2 holding sr-h2h gen's state (the same keys and values, staged
through v2's write path in key-ordered batches, each big trie at an
import's bucket depth) and runs r3_bench's blocks with R forked r3 workers
over store/v3_r3p.tl. Its roots are reth's: the built datadir's root8
equals sr-h2h gen's at BLOAT 100,000 (8689540064150000005) and 41M
(10934072819223944619), and after 5 + 140 blocks the run's equals reth's
(no bloat 7655881902176194142, 10 GiB 10425107832240469736). On the Hand
(R=3, ratios) its worker CPU is within ~10% of r3_bench's at the same
shape, with no reveals in the measured blocks (a cold start's 93k reveals
land in the 5 warm blocks). Box: `CPUS=0-15 BLOATS="0 41000000 420000000"
TAILS="0 1" DATA=/data/r3v3 sh scripts/engine/r3_v3_bench.sh 3`.

## Results: late passes, reth's retrofits and r3 over disk3's provider (bench box, 2026-12-02)

Bench box m4-metal-large FRA (AMD EPYC 9254, 48 threads), governor
performance, THP madvise; tempolang 958c2ec3 (rebased on main ae0524e70),
reth b7cc5f53 with the retrofit patches (01 AHK, 02 HOT and BATCH, 03
PRUNE_LAG, kept outside this repository; switches RETH_SR_AHK=D,
RETH_SR_HOT=1, RETH_SR_BATCH=N, RETH_SR_PRUNE_LAG=K, each off when unset, so
the unset arm runs reth's code unchanged). Every measured run on CPUs 0-15, one at a time; builds and gens
on 16-23 and 40-47 (no SMT sibling of 0-15). Bench cores' median clock per
phase (/proc/cpuinfo every 2 s, median of CPUs 0-15): 4,145 MHz (r3 late
passes), 4,037 (reth persistence cycle), 4,075 (reth switches), 4,148 (r3
over the provider). Workload as above: 40,000 tx per 400 ms block, ring 3M,
window 1M, 2,000 holders, 140 measured blocks unless stated (reth and
r3_v3_bench after 5 unmeasured). N=3 interleaved, median (range). Round 1
of the late-pass runs overlapped the datadir gens on the other cores (its
10 GiB TAILS 0 run: p90 18.24 ms against 11.49-11.53 in rounds 2-3); the
medians are over all three rounds.

### r3's late passes (TAILS)

`R=8 TXS=40000 BLOCKS=140 BLOATS="0 41000000 420000000" TAILS="0 1 1024"
CPUS=0-15 sh scripts/engine/r3_bench.sh 3` (virtual bloat).

| shape | TAILS | close-to-root ms | p90 ms | max ms | worker CPU us/tx | hashes/tx | close's hashes a worker | hashes / 1000 writes |
|---|---|---|---|---|---|---|---|---|
| no bloat | 0 | 9.63 (9.42-9.92) | 9.94 | 12.8-16.9 | 8.41 (7.53-9.52) | 7 | 36,951 | 1,294 |
| no bloat | 1 | **0.98** (0.98-1.06) | 1.04 | 6.6-6.7 | 7.16 (6.45-7.37) | 7 | 2,972 | 1,318 |
| no bloat | 1024 | 1.03 (1.03-1.21) | 1.62 | 6.7-7.0 | 7.10 (7.10-7.42) | 7 | 3,592 | 1,312 |
| 10 GiB | 0 | 11.29 (11.25-12.20) | 11.53 | 17.5-21.0 | 6.52 (5.62-6.76) | 8 | 40,594 | 1,421 |
| 10 GiB | 1 | **2.66** (2.65-2.77) | 2.78 | 8.0-8.2 | 6.95 (6.67-7.10) | 8 | 6,636 | 1,551 |
| 10 GiB | 1024 | 2.78 (2.73-2.83) | 4.35 | 8.2-8.5 | 6.74 (5.97-6.84) | 8 | 7,236 | 1,544 |
| 100 GiB | 0 | 11.74 (11.73-11.74) | 11.96 | 12.2-23.7 | 6.58 (6.22-6.74) | 8 | 41,441 | 1,451 |
| 100 GiB | 1 | **3.05** (3.05-3.08) | 3.25 | 8.3-8.6 | 6.74 (6.56-6.88) | 9 | 7,486 | 1,611 |
| 100 GiB | 1024 | 3.22 (3.21-3.24) | 5.01 | 8.8-10.2 | 7.32 (7.21-7.68) | 9 | 8,082 | 1,603 |

Roots: root8 is the same in every arm and round of a shape (no bloat
7179691180053748455, 10 GiB 9024958899679989169, 100 GiB
15208219298357179156; 27 runs).

The close's timeline (ctl_us, round 3, ms a block: phase 1 start t0, phase
1 end t1, barrier t2, root published t4):

| shape | TAILS | t0 | t1 | t2 | t4 |
|---|---|---|---|---|---|
| no bloat | 0 | 0.04 | 9.55 | 9.81 | 9.82 |
| no bloat | 1 | 0.06 | 0.77 | 1.02 | 1.04 |
| 10 GiB | 0 | 0.04 | 11.09 | 11.25 | 11.28 |
| 10 GiB | 1 | 0.14 | 2.42 | 2.72 | 2.74 |
| 10 GiB | 1024 | 0.15 | 2.62 | 3.17 | 3.20 |
| 100 GiB | 0 | 0.06 | 11.62 | 11.82 | 11.85 |
| 100 GiB | 1 | 0.15 | 2.84 | 3.21 | 3.23 |

Reading it: the adaptive late passes (TAILS 1) win. They cut close-to-root
3.8-9.8x (9.63 to 0.98, 11.29 to 2.66, 11.74 to 3.05 ms) and the close's
hashes 5.5-12x, at 2-11% more hashes over the block (hashes per 1000
writes) and worker CPU within the runs' noise (-15% to +7%). TAILS 1024
gets nearly the same median but a worse p90 (1.62 / 4.35 / 5.01 ms against
1.04 / 2.78 / 3.25). What is left at the close is phase 1 on the writes
since the last pass (t1) plus 0.3-0.4 ms of barrier, phase 2 and fold.

r3_bench's worker CPU here (6.5-8.4 us/tx at TAILS 0) is above the
3.4-3.9 us/tx of the tables above, which ran older heads (74c790e05,
f5d195382); the 100 GiB run below at a later head gave 8.0-9.2. Not
investigated here.

### reth's retrofits under reth's persistence cycle (140 blocks)

`H2H_PERSIST=50 H2H_BUFFER=5 H2H_PRUNE_LOG=1 sr-h2h run <copy> 40000 140 5
400 1 3000000 1000000 2000 1`, a fresh copy of the generated datadir per
run and the page cache dropped before it. Unset is stock reth.

| shape | arm | close-to-root ms | p90 ms | max ms | worker CPU us/tx | proof workers us/tx | hashes/tx | anon RSS min / med / max MiB |
|---|---|---|---|---|---|---|---|---|
| no bloat | unset (stock) | 6.08 (5.98-6.19) | 29.22 | 45.16 | 62.35 (62.17-62.47) | 10.88 | 17.63 | 843 / 2,636 / 4,255 |
| no bloat | PRUNE_LAG=30 | 4.77 (4.68-4.82) | **16.57** | 42.43 | 59.49 (59.42-59.73) | **7.08** | 17.95 | 842 / 2,846 / 4,439 |
| no bloat | all four | 19.18 (19.03-19.43) | 27.04 | 43.40 | **45.29** (44.84-45.38) | 7.16 | **9.70** | 846 / 2,821 / 4,437 |
| 10 GiB | unset (stock) | 8.47 (8.08-8.49) | 41.47 | 52.89 | 78.45 (78.36-78.84) | 10.57 | 26.22 | 965 / 3,019 / 5,005 |
| 10 GiB | PRUNE_LAG=30 | 7.22 (7.09-7.30) | **28.76** | 45.08 | 77.16 (77.13-77.22) | **7.00** | 26.75 | 973 / 3,271 / 5,202 |
| 10 GiB | all four | 21.68 (21.47-21.83) | 29.21 | 49.52 | **47.93** (47.74-47.94) | 7.17 | **11.60** | 990 / 3,236 / 5,212 |

(all four: AHK=4 HOT=1 BATCH=256 PRUNE_LAG=30.) Storage nodes each prune
frees: unset 3,411,586-3,412,236 (3 prunes, as before), PRUNE_LAG=30
about 620,000 then 1,392,000 twice. Roots: every run of a shape ends at the
same root8, and the same as the earlier box's: no bloat
7655881902176194142, 10 GiB 10425107832240469736 (after 5 + 140 blocks).

### reth's retrofits without persistence

At r3's 140 blocks, 10 GiB (`sr-h2h run DB/41000000 40000 140 5 400 1 ...`,
page cache warm, nothing pruned):

| arm | close-to-root ms | p90 ms | worker CPU us/tx | hashes/tx |
|---|---|---|---|---|
| unset (stock) | 4.77 (4.67-4.78) | 26.98 | 73.20 (73.13-73.30) | 27.18 |
| AHK=4 | 16.72 (16.42-16.74) | 30.75 | 63.06 (62.70-63.21) | 19.96 |
| HOT=1 | 9.82 (9.81-9.88) | 27.33 | 52.24 (51.84-52.33) | 15.15 |
| BATCH=256 | **4.29** (4.28-4.61) | **18.74** | 68.12 (67.97-68.15) | 26.63 |
| AHK=4 HOT=1 BATCH=256 | 20.39 (20.32-20.49) | 29.45 | **45.59** (45.51-45.60) | **11.59** |

root8 10425107832240469736 in every run: pruned and unpruned, switched and
unset reach the same root.

At 10 measured blocks after 5, as the first table (both shapes):

| shape | arm | close-to-root ms | p90 ms | worker CPU us/tx | hashes/tx |
|---|---|---|---|---|---|
| no bloat | unset (stock) | 26.90 (24.63-31.17) | 46.74 | 66.72 (66.26-66.75) | 17.55 |
| no bloat | AHK=4 | 28.93 (25.99-29.01) | 42.52 | 65.66 (65.47-65.85) | 13.11 |
| no bloat | HOT=1 | 41.46 (39.10-41.48) | 47.22 | 59.80 (58.93-59.88) | 12.33 |
| no bloat | BATCH=256 | 21.76 (18.20-22.35) | 38.61 | 62.62 (62.59-62.76) | 18.12 |
| no bloat | AHK=4 HOT=1 BATCH=256 | 29.76 (29.65-33.16) | 39.39 | 55.77 (55.75-56.74) | 12.53 |
| 10 GiB | unset (stock) | 38.90 (38.89-39.82) | 48.79 | 81.49 (81.20-81.82) | 26.40 |
| 10 GiB | AHK=4 | 39.73 (39.03-41.60) | 47.10 | 76.97 (75.97-77.39) | 21.88 |
| 10 GiB | HOT=1 | 32.78 (28.61-42.06) | 48.22 | 61.72 (61.34-61.75) | 14.81 |
| 10 GiB | BATCH=256 | 26.58 (22.46-31.29) | 41.63 | 79.33 (78.66-79.33) | 26.98 |
| 10 GiB | AHK=4 HOT=1 BATCH=256 | 33.41 (32.28-34.09) | 43.65 | 58.55 (57.85-59.09) | 14.29 |

root8 per shape the same in every arm (no bloat 10764148150618645652, 10 GiB
10203379261595361519 after 5 + 10 blocks). The stock rows match the first
table's (66.39 / 81.47 us/tx there).

Which switches win, for reth:
- HOT=1 is the largest CPU cut alone: -29% at 140 blocks, 10 GiB (73.2 to
  52.2 us/tx; hashes -44%), -10% / -24% over 10 blocks. It doubles the
  median close-to-root (4.8 to 9.8 ms), the p90 unchanged.
- AHK=4: -14% CPU at 140 blocks (-2% / -6% over 10), hashes -17% to -27%;
  it raises the median close-to-root 3.5x (4.8 to 16.7 ms): the deferred
  upper levels are hashed after the finish marker.
- BATCH=256: the only switch that lowers both CPU (-7%) and latency
  (median 4.77 to 4.29 ms, p90 27.0 to 18.7 ms); hashes unchanged.
- AHK=4 HOT=1 BATCH=256: -38% CPU (45.6 us/tx) and -57% hashes at 140
  blocks; median close-to-root 4.3x worse (20.4 ms), p90 29.5 against 27.0 ms.
- PRUNE_LAG=30 under the persistence cycle: proof workers -34 to -35%
  (10.9 to 7.1, 10.6 to 7.0 us/tx), proof hashes 1.19 to 0.46 a tx, total CPU only -2 to
  -5%, and the best tail of any arm (p90 29.2 to 16.6 ms, 41.5 to 28.8 ms),
  for 210-250 MiB more median RSS. With all four, CPU falls 27% / 39%
  (62.4 to 45.3, 78.5 to 47.9 us/tx) and hashes 45% / 56%, at a median
  close-to-root of 19-22 ms.

### r3 over disk3's provider on reth's keys

`CPUS=0-15 BLOATS="0 41000000" TAILS="0 1" DATA=/data/r3v3 sh
scripts/engine/r3_v3_bench.sh 3` (real leaves: the datadir v2 holds
sr-h2h gen's state; built on the other cores in about 7.5 min for both
shapes, 41M: 383 s).

| shape | TAILS | close-to-root ms | p90 ms | max ms | worker CPU us/tx | hashes/tx |
|---|---|---|---|---|---|---|
| no bloat | 0 | 9.69 (9.46-9.71) | 9.81 | 15.31 | 7.71 (7.65-9.10) | 7 |
| no bloat | 1 | **0.98** (0.98-0.99) | 1.04 | 1.93 | 7.30 (7.19-9.08) | 7 |
| 10 GiB | 0 | 11.35 (11.19-11.46) | 11.65 | 14.95 | 7.56 (6.51-8.17) | 8 |
| 10 GiB | 1 | **2.61** (2.61-2.63) | 2.75 | 4.46 | 6.87 (6.59-7.37) | 8 |

Roots: the built datadirs' root8 equals sr-h2h gen's (no bloat
16881420201192869629, 10 GiB 10934072819223944619), and in all 12 runs the
last root after 5 + 140 blocks equals reth's runs on the same shape (no
bloat 7655881902176194142, 10 GiB 10425107832240469736; the script checks
it). No reveals in measured blocks. Over real leaves r3 matches its
virtual-bloat numbers: 11.35 against 11.29 ms at TAILS 0, 2.61 against 2.66
at TAILS 1. The 100 GiB shape was not run here: its datadir build (est.
2.5-3 h) and reth's 115 GB datadir copies do not fit in a box's 2 h life.

### r3 against stock reth, same box, 140 blocks

| shape | engine | close-to-root ms | p90 ms | worker CPU us/tx | hashes/tx |
|---|---|---|---|---|---|
| no bloat | r3 over the provider, TAILS 1 | **0.98** | **1.04** | **7.30** | 7 |
| no bloat | reth, persistence cycle | 6.08 | 29.22 | 62.35 | 17.63 |
| 10 GiB | r3 over the provider, TAILS 1 | **2.61** | **2.75** | **6.87** | 8 |
| 10 GiB | reth, persistence cycle | 8.47 | 41.47 | 78.45 | 26.22 |
| 10 GiB | reth, no persistence | 4.77 | 26.98 | 73.20 | 27.18 |
| 10 GiB | reth, best switches (AHK=4 HOT=1 BATCH=256) | 20.39 | 29.45 | 45.59 | 11.59 |

Same roots (above). With the late passes r3's median close-to-root is below
reth's on both shapes (6.2x / 3.2x against the persistence cycle) and its
p90 15-28x lower, at 8.5-11x less worker CPU. reth's best switches cut its CPU 38% and
raise its median close-to-root 4.3x.

### The 100 GiB cell (earlier box run)

From an earlier bench box run (m4-metal-large FRA, EPYC 9254; reth b7cc5f53
harness, the tempolang head not recorded in its log; median clock 3,056 MHz
as that log records it, sampled differently from the medians above), N=3
interleaved, 140 blocks, reth with the persistence cycle (3 prunes):

| engine | close-to-root ms | p90 ms | worker CPU us/tx | hashes/tx |
|---|---|---|---|---|
| r3 (TAILS 0, virtual bloat) | 11.34 (11.17-11.60) | 11.45 | **8.47** (7.99-9.20) | 8 |
| reth | **9.00** (8.47-9.02) | 41.43 | 82.05 (81.76-82.06) | 28.25 |

Worker CPU: r3 8.47 against reth 82.05 us/tx. Reth's median close-to-root
(9.00 ms) beats r3's (11.34 ms) there, while r3's p90 is 11.45 against
reth's 41.43 ms. r3's arm used virtual bloat, so the roots differ (r3 root8
15208219298357179156, reth 9166396880774748473; reth's generated state's
root8 3843668720195318011). This run's TAILS 1 arm at 100 GiB (virtual
bloat) closes in 3.05 ms. For the trie head-to-head, the check standing in
for the Rust replay is r3's root matching reth's at every step that is
checked: the built datadir's root against sr-h2h gen's, and the root after
5 + 140 blocks against sr-h2h run's, on the same keys and values.

## Not measured yet

- r3 after a cold start over disk3's provider (the warm runs are in
  "Results" above):
  disk3 restarts r3 every TL_D3_R3_EPOCH finalizations, and the first
  blocks after a start reveal from the provider (93k reveals over 5 blocks
  at 10 GiB, 23 s for the first block on the Hand without a warm-up).
- The 100 GiB shape for r3 over disk3's provider and for reth's switches
  (its datadir build, est. 2.5-3 h, and reth's 115 GB datadir copies per
  persistence run do not fit a 2 h box), and reth's switches at 140 blocks
  without persistence at no bloat.

## Reproduce

```
RETH_BIN=$(sh scripts/engine/reth_h2h/build.sh) DB=/data/h2h CPUS=0-15 \
  sh scripts/engine/reth_h2h/h2h.sh 3
```
