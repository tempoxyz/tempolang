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

Pruning after every block (reth right after a persistence: the block
persisted, only its changed nodes kept; `H2H_PRUNE=1`; N=1, with another
job on other cores, indicative): 72.6 / 93.5 us/tx (no bloat / 10 GiB),
about 41 ms to root, proof workers up to 23 us/tx and 10.6 proof hashes/tx,
362-409 MiB anon.

## Lessons

For reth, from r3:
- Hash the upper levels once at the close: a hash-ahead depth cutoff and
  hot leaves hashed once a block (r3 8 hashes/tx against 26.5).
- Keep the hot paths resident (the nonce ring and hot balances) instead of
  pruning and refetching them.
- Fixed worker ownership of first nibbles instead of rayon jobs and
  channels (about 5% of reth's samples are scheduling).

For r3, from reth:
- Epoch eviction: reth keeps only nodes changed since the last persisted
  block (0.4-0.7 GB anon here) against r3's 1.1-2.4 GB of resident tries;
  that is the model for evicting persisted subtries.
- On-demand fetches are affordable: reth's proof fetching over MDBX costs
  17-23 us/tx even pruning every block, so r3 can evict and reveal from
  disk3 at a cost well under its own budget per transaction.

## Not measured yet

- The 100 GiB shape (420M leaves per token trie; about 40 minutes to
  generate reth's MDBX on the box).
- r3 over disk3's provider (store/v3_r3p.tl) at these shapes. In this
  workload r3 makes no reveals in the measured blocks, so its provider is
  not called there.

## Reproduce

```
RETH_BIN=$(sh scripts/engine/reth_h2h/build.sh) DB=/data/h2h CPUS=0-15 \
  sh scripts/engine/reth_h2h/h2h.sh 3
```
