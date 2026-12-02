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
cut the close's hashes 5.5-6x. Box A/B:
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

## Not measured yet

- r3 over disk3's provider on the box (above), and r3 after a cold start:
  disk3 restarts r3 every TL_D3_R3_EPOCH finalizations, and the first
  blocks after a start reveal from the provider (93k reveals over 5 blocks
  at 10 GiB, 23 s for the first block on the Hand without a warm-up).

## Reproduce

```
RETH_BIN=$(sh scripts/engine/reth_h2h/build.sh) DB=/data/h2h CPUS=0-15 \
  sh scripts/engine/reth_h2h/h2h.sh 3
```
