# Peer storage designs for tempolang's disk node (role: peers)

Agent 2 wrote these notes on 2026-11-23. Sources:
- tempoxyz/mojempo branches exp-store f46cd35, exp-disk 3790d20, exp-disk5 5db296b (the newest, 2026-11-23) and exp-uring e20a619, cloned at `~/swarm/peers/mojempo`.
- tempoxyz/zempo main 5a9eec3, cloned at `~/swarm/peers/zempo`.
- tempoxyz/hempo (main and PR #1).
- tempoxyz/tempolang PRs #763 and #764, with the local clone `~/tempolang` at 21725555.

Extracted copies are in `~/swarm/peers/ref/` and `~/swarm/peers/tl763/`. Numbers are quoted from each repository's own docs with their own commands. "(est.)" marks my arithmetic.

Baseline these notes aim to beat (tempolang docs/REAL_STATE.md, bloat10gf: 163.8M slots, CPUS=0-7, MEM_CAP=24G, COLD=1):

| | Rust tempo (reth v1.19.0) | tempolang disk |
|---|---|---|
| Cold tx/s | 34,663 | 1,532 |
| Warm tx/s | 33,405 | 1,865 |
| Import | 529 s | 864 s |
| Datadir | 27.7 GB (159.5 B/slot) | 33.9 GB (194.9 B/slot) |
| Device reads per cold tx | 0.47 KB | 18.5 KB |

---

## 0. One-table comparison

| | tempolang today (kv.tl + trie_db) | tempolang #763 prototype | mojempo exp-disk5 (format 10014) | zempo (TigerBeetle-style LSM) | reth |
|---|---|---|---|---|---|
| Slot record | 114 B leaf entry: 16 B header, 64 B key, 32 B value, 2 B slot | FS: sp u8, hslot[sp..32), vl u8, value stripped, plus a 2 B directory slot; owner once per page | BK_R_LEAF [7][flags/vlen][keccak(slot) 32][value stripped] = 37 B for a 3 B value, 108 per 4 KiB page, one address per page | full raw key (owner+hashed slot, 64 B) + 32 B value in 4 KiB blocks | PlainStorage + HashedStorage, MDBX |
| Trie nodes | BranchNodeCompact by nibble path (table 4), each hash stored twice | TP: branch nodes only, child hashes only, DFS pages | **none below bucket depth D**: nodes above D only (~70k per 420M-slot token), plus each bucket's top branch as a page header | path-keyed owner+path -> node, **leaves included** (164M of 227M nodes at 10 GiB) | branch nodes only (StoragesTrie) |
| B/slot on disk | 205.3 at 1 GiB, 194.9 at 10 GiB | **54.87** (no preimages), 88.85 (with), 4 KiB pages | about 46 (77 GB per validator for 1.68B slots, est. from "77 GB instead of 155 GB") | 256 (41.9 GB at 10 GiB, 420.7 GB at 100 GiB) | 152-165 |
| Write path | COW B+tree, 4 KiB leaf per dirty key, WAL of 2 halves | not built (design: WAL + delta + merge) | append-only log (PUT/CHANGE records, block padded to a page) + LSM index over it; delta per bucket <= 1,100 B | WAL + memtable, leveled LSM g=8, tiered L0 | MDBX COW, persistence thread |
| Cold reads per slot | ~9 KB/slot (18.5 KB/tx) | n/a | **3.13 reads, 18.0 KB** (from 8.8 reads, 38.7 KB) at 100 GiB | ~1.04 reads per present key | 0.47 KB/tx |
| Import | 201k entries/s, 1 core | build 0.9M slots/s per core (keccak-bound) | 20 GiB in 4 min 24 s (1.29M entries/s, 26 contended CPUs) | 295k/s on 1 core (100 GiB in 5,569 s), writes 941 GB | 335k/s |

---

## 1. mojempo (Mojo Tempo node): exp-store, exp-uring, exp-disk*

### 1.1 exp-store: a log-structured index over an append-only log (docs/store-review.md)

**The problem.** The old FlatStore kept an in-RAM hash index with one 72 B entry per key ever written. At 52M entries that was 9.6 GiB. Restart was O(index): 38.9 s warm, 139.6 s cold, 190.7 s after kill -9. Index doubling and the checkpoint ran on the executing thread, costing 1.2-6.5 s blocks. The log grew 4.4 MiB per block with nothing reclaimed.

**The rework**, in `src/store/flat.mojo` and `src/store/runs.mojo`:

- **Log, kept.** Checksummed 4 KiB pages and a single record stream. Each block commit is padded to a page. Write amplification of the data path is 1.0. The commit runs off the executing thread (begin_bg / run_bg / end_bg), with grouped fsync barriers (durable_through).
- **Memtable.** A hash table capped at 8M slots (576 MiB). It freezes at 5/8 full or after 512 MiB of log (`LOG_CAP_PAGES`, flat.mojo:67). Commit f46cd35 records that freezing every 10 blocks cost 12% at 100 GiB, so freezes must be rare.
- **Runs** (runs.mojo:27-48):
  - Each entry is 32 B (RUN_ENTRY): a 128-bit keyed SipHash fingerprint, the location of the newest value, a count delta and flags. Entries sit 127 per 4 KiB page.
  - Each page has a 16 B fence. A blocked Bloom filter uses 10 bits per entry (BLOOM_BITS, flat.mojo:72), 64 B blocks and 6 probes, capped at 256 MiB per run.
  - Fences and filters stay in RAM: 0.13 B + 1.25 B per entry.
  - Merging is size-tiered: 4 runs of one level merge into the next (MERGE_FANIN).
  - Merges run on a maintenance thread paced at 128 MiB/s with an fdatasync every 8 MiB. They run unpaced past 12 runs (flat.mojo:116-118).
- **A flush is the checkpoint.** A run carries the tip, the 128-block history and its log position. Restart opens the runs and replays at most 512 MiB to 1 GiB of log. Measured: 0.8-1.2 s at 5 GiB and 20 GiB, cold or after kill -9, down from 39-324 s.
- **Log cleaner.**
  - The log is split into zones of at least 64 MiB.
  - A zone that is at most 50% live has its live records copied forward as MOVE records, up to 4 MiB per block, and is then punched with fallocate PUNCH_HOLE.
  - Cost: 0.18 B copied per byte reclaimed.
  - Disk stayed flat at a validator's cadence: 70.5 GB over 5,000 blocks.
  - It falls behind at an unpaced 76 MiB/s of log.
- **Costs measured.**
  - Once runs exist, the store-only driver is 22% slower per block: 36 -> 44 ms, with root-phase spikes of 0.2-0.35 s every ~20 blocks (unexplained).
  - Each key that no run holds costs a cache miss per run filter. Prefetching the filter blocks took 48 -> 44 ms.
  - Fingerprints rather than keys in runs is an accepted collision risk.

### 1.2 exp-uring: per-thread io_uring (src/io/tring.mojo, perf-log 2026-11-19)

- **Ring setup.** One ring per thread, with no SQPOLL thread. TR_ENTRIES=256 and a 4 MiB fixed buffer (TR_BUF, READ_FIXED). Setup flags are tried newest first: SINGLE_ISSUER|DEFER_TASKRUN|SUBMIT_ALL|NO_SQARRAY, then fallbacks (tring.mojo:96-104). The ring fd is registered (REGISTER_RING_FDS). With MOJEMPO_URING=0 or no io_uring, it falls back to plain syscalls.
- **Microbench.** Random 4 KiB reads of a 400 GB file:
  - pread at QD1: about 13-15k IOPS per thread.
  - ring at QD64: **413-520k IOPS per thread**.
  - **O_DIRECT was no better than buffered**, so buffered was kept.
- **What won:** batched value reads (state.vread) on the thread ring. The build prefetch fell from 87/94 ms to 41/37 ms (-53%), and TPS rose 4%. The txs/block rose 29%, so per-block verify and seal look worse.
- **What lost, and was backed out to plain syscalls:**
  - single synchronous reads through the ring;
  - registered files (re-registration on every close);
  - IORING_OP_FADVISE, which is punted to io-wq. Plain fadvise64 WILLNEED batches replaced it (commits a2ca68c, 174e906, b24222a);
  - whole-batch waits in the trie warm.
- **CPU kernels alone** (crc32c with vpclmulqdq, branchless run-page search, one-load bloom probes): +11% TPS, -20% eroot.

### 1.3 exp-disk -> exp-disk5: buckets (docs/disk-design.md, src/store/bucket.mojo, src/store/bulk.mojo)

**What the validator does to the disk** (100 GiB: 4 tokens x ~410M holders, 1.68B slots, 5 validators on one NVMe):
- The bench was disk-bound on reads: 96% busy, 9.5 device reads and about 67 KB read per tx per validator.
- **Three quarters of the reads are trie nodes**: 5.6 trie nodes per tx from the warm walk against 1.85 flat values.
- Writes per tx: 5.01 slots. 59.6% of them are the nonce precompile, 1.41 are token slots, and 23% zero a slot. A cold token slot costs a whole trie path.
- One token trie: levels 0-6 are full (16.7M nodes at depth 6, 24 leaves under each), and leaves sit at depth 7-8. A branch is 532 B. Levels 0-4 (70k nodes, 37 MB per token) stay cached. A cold slot needs its depth-5, 6 and 7 nodes. With hash-keyed nodes that meant 8.8 device reads and 38.7 KB per slot.

**Options weighed** (the doc's section 2 table):

| Option | Bytes/slot | Cold reads | Verdict |
|---|---|---|---|
| A. hash-keyed nodes | 243 | 7-9 | baseline |
| B. path-keyed, one node per record | ~200 | one per missing level | rejected |
| C. path-keyed, packed by subtree (51 KB per depth-5 subtree) | ~200 | 1-2 | rejected: 4 KiB pages rewritten in place, 150 B/slot of nodes |
| **D. buckets: store no bottom nodes, rebuild them from the leaves** | 91, then 40 with compact leaves | 1-2 | **chosen** |
| F. compressing node pages | | | no: hashes are incompressible |

**Step 1 (format 10012): buckets.**
- A node whose subtree has at most BUCKET_LEAVES = 64 leaves is not stored (bucket.mojo:26).
- Bulk import wrote **4.54M node records instead of 2.335 billion**. The node-index pass went from 97 s to 0. The base shrank from 97.9M to 38.9M pages and from **409 GB to 149 GB**, with the same root.
- Reads: a walk that meets a stub looks it up in the node cache, then the last bucket rebuilt on this thread (VirtSet), then the index. Otherwise virt_build(base, address, path) reads the 1-3 pages the fences give, hashes the leaves and rebuilds the subtree. The stub's hash must match, so a torn page yields "node missing", never a wrong root.
- Results:
  - Cold microbench per slot: device reads 8.80 -> **3.13**, bytes read 38.7 -> 18.0 KB, wall 272 -> 114 us.
  - 5-validator A/B: TPS +23% (4,307 -> 5,297); read IOPS per validator 29,045 -> 6,091 (-79%); build root 163 -> 52 ms (-68%); device reads per tx 9.8 -> **1.4**. Write MB/s rose 42% because blocks grew.
  - Restart on the 100 GiB store: 0.9-1.1 s.

**Step 12.1 (format 10013): compact leaf pages.**
- BK_R_LEAF is [7][flags|vlen 6 bits, bit 7 genesis][hashed slot 32][value, no leading zeros]: 37 B for a 3 B balance, 108 per page (bulk.mojo:8-19, 50-58).
- Pages hold one address each, sorted by hashed slot, which is trie order. Fences are strict: an 8-byte prefix never straddles a page boundary, so one page answers a lookup. The importer starts a new page rather than split a bucket.
- The directory costs 12 B per ~108 slots: 182 MB at 1.64B slots (est.).
- The base is **77 GB per validator instead of 155 GB** (about 46 B/slot, est.). TPS was level.

**Step 12.2 (format 10014): bucketed accounts.**
- An account with more than 512 leaves gets a bucket depth D, chosen so a bucket averages at most BK_BUCKET_TARGET = 512 leaves. A 420M-slot token gets D = 5: 1.05M buckets of ~400 leaves, 15 KB, read as four pages at once.
- Only nodes above D are stored: 70k per token, which stay resident.
- Each bucket's first page starts with BK_R_HEAD (its top branch's RLP as imported). An unchanged bucket's top node therefore needs no hashing, and a changed one rehashes only the children its delta touches.
- **Delta.** One flat state record per bucket (key = address 20 + prefix u32 + kind, 25 B) holds every slot written since the base: hashed slot 32, vlen u8, value. The commit that writes the bucket rewrites it whole. It is capped at DELTA_MAX = 1100 B (bucket.mojo:31-37). Unwind and pruning reuse the CHANGE records.
- **Image.** A delta past its limit becomes an image: every leaf of the bucket plus its top node. The limit sits near k = sqrt(2 x leaves), about 28 slots, giving **about 1 KB per slot write instead of 2.5 KB of fresh nodes**.
- **Delta cache.** Two seqlock tiers: 2M x 256 B and 256k x 1,152 B, 0.8 GB in all. The warm and the root workers fetch the deltas for a block's buckets before the commit needs them.
- **Leaf hashing.** A leaf's depth is one past the longest prefix it shares with a neighbour, so its RLP needs no tree. Leaves are hashed eight at a time (LEAF_STRIDE = 80: a leaf RLP of at most 71 B fits one keccak block).
- Results on a quiet box (12.4, after fixing the root units' stub-path key):
  - device reads per validator 17.7k -> **6.2-7.3k/s** (-61%);
  - write MB/s 71 -> **45** (-38%);
  - datadir growth over 600 s: 34 -> 18 GB;
  - seal root 85 -> 49-54 ms;
  - TPS level with 12.1 (4,548), and it decays less: 5.5k in minute 1, 4.25-4.8k after.
- One wrong argument (the slot key instead of the stub's path for a delete's sibling) had cost 13% TPS: it sent 8.4k slot writes/s back to the execution thread.

**Step 12.5 (exp-disk5): a leaf bound.**
- Grinding slots into one bucket made writes linear in its leaves: 383 -> 5,683 B per write at 7,900 leaves.
- A bucket past BUCKET_BOUND = 2048 leaves splits into 16 sub-buckets one nibble deeper, down to 16 nibbles. Sub-bucket keys are 30 B. The parent's record becomes a split record of 16 descriptors (hash, or RLP when shorter than 32 B), at most 1,127 B.
- Cost where nothing splits: none (4,494/4,549 vs 4,565/4,460 TPS).
- Open items: sub-buckets never merge back, and split bucket base pages stay dead until the next import.

**Sustained-load lessons** (sections 8 and 11):
- Throughput decays over 10 minutes: 5.2k -> 3.3k TPS before the fixes.
- The cause is the page cache, not the work per tx. The log grows 36 MB/s, so after about 2 minutes every page read evicts another.
- Refaults: index runs 30-45% (the merge thread reading its inputs), log written this run 20-28%, base stored nodes 10-17%, base leaves 7-8%.
- **Page-cache policy 7** helped late minutes by 5-10% and is the default. It has three parts:
  - merges and zone scans read through O_DIRECT twins of their descriptors;
  - what a maintenance thread appends leaves the page cache once synced;
  - the log tail is dropped 32 MiB behind.
- **An upper cache of nodes at depth <= 5 was built, measured and rejected** (4,070 vs 4,300 TPS): its memory came out of the resident tries and the page cache. This matches tempolang's write-through node cache, which gave no cold win (REAL_STATE.md "A write-through cache of trie nodes").
- **Memory budget** (section 7):
  - One budget: the cgroup memory.max capped at 12 GiB, minus a 5 GiB runtime reserve.
  - Of the rest, 5/8 goes to resident trie nodes (368 B each) and 3/8 to the node cache.
  - malloc_trim runs from 3/4 of the budget.
  - A smaller budget (9 GiB) gave more page cache and higher sustained TPS (4,552 vs 4,377). Page cache counts against the cgroup, as with tempolang's MEM_CAP=24G.
  - A cleaner bug (scanning the bulk base as zone 0) leaked 9 GB. Fix: zones over the base are never picked.

### 1.4 mojempo bulk import (docs/bulk-import.md, src/node/bulk_import.mojo)

- Per address, in ascending order:
  - (A) Read the address's dump sections sequentially, drop zeros, hash slots on the pool, and spread them over 16^d partitions by the top nibbles of keccak(slot) into a temp file.
  - (B) Process partitions in waves, one per thread: sort, merge genesis, page the leaves, build each subtrie bottom-up, and seal and write pages from the workers at their final log offsets.
  - (C) Build the top d levels.
- Measured: 5 GiB in 69.6 s with 1.4 GB RSS (legacy: 33 min, 64.7 GB); **20 GiB (341.5M entries) in 4 min 24 s with 3.1 GB RSS**, about 1.29M entries/s on 26 contended CPUs. The 100 GiB projection is ~22 min.
- Buckets removed the node-index sort entirely.

---

## 2. zempo (Zig Tempo node): TigerBeetle-style LSM (docs/STORAGE-LSM.md, docs/MULTI-REGION.md)

- **Structure.**
  - A forest of 17 LSM trees, one per family, sharing one memtable budget.
  - Growth factor 8, up to 7 leveled levels sized from the bottom (RocksDB dynamic). L0 is tiered (up to 16 runs) because hashed keys make every flush span the whole key space.
  - Tables are files of at most 64 MiB of data, immutable and hard-linkable for snapshots.
- **Table format.**
  - Each 4 KiB data block has a 32 B header (CRC-32C binding table id and unit index), then u16 entry offsets, then entries: kind u8, key len u8, value len varint, full key, value.
  - The index has one front-coded separator per block, restarting every 16 blocks.
  - A blocked bloom filter uses 12 bits per key in upper levels and 10 in the last.
  - Values up to 128 KiB span blocks inline (no blob log).
- **Memtable.** An arena plus an open-addressing index, with versioned items chained by prev for snapshots. It swaps at 2 Mi entries or 256 MiB, and the sort is paced over beats.
- **Compaction.** Paced by bytes in "bars" (one memtable fill) split into half-bars, with work split into lanes on 4 threads. The bytes written are deterministic, independent of threads.
  - Write-amplification model: ~17 at 10 GiB, **~27 at 100 GiB**.
  - A bulk import fills only the last level (WA 6-9 until upper levels fill).
- **Reads.**
  - Value cache, then the memtables, then the runs newest first (filter, in-RAM index, one block).
  - get_batch_at reads up to 128 keys' candidate blocks in one io_uring batch: 256-entry ring, buffered, no registered fds, no pread fallback (it refuses to start without io_uring).
  - **Measured cold present key: 75 us, 1.08 blocks read**; absent key 6.3 us, 0.06 blocks. Warm: 4.3-4.8 us.
- **Memory.**
  - 7 GiB default store budget. At 100 GiB the tables' indexes and filters alone are about 6.5 GB, so the budget is 10 GiB (ZEMPO_STORE_MEMORY_GIB=10).
  - Page cache counts against the cgroup: under an 8 GB cap a warm read of an 11 GB store took 34 us.
- **Datadir.**
  - 41.9 GB at 10 GiB: storage 163.8M entries (64 B key + 32 B value = 15 GB) plus trie_stor 227.3M nodes (21.7 GB).
  - 164M of those nodes are leaves holding the hashed key and value again, about 16 GB.
  - Without the leaves it would be about 26 GB (reth-size). The table format adds about 9%.
  - At 100 GiB: 420.7 GB.
- **Import.**
  - 1,644,399,996 entries in 5,569 s on one core (**295k entries/s**), 17.5 GB peak RSS, **941 GB written**.
  - Pass 1 streams at 5.4M entries/s into bucket files (~5 min). Pass 2 takes the rest: spool sort 35% (trie nodes arrive children first and sort parent first, and keys share a 32 B owner prefix), memtable and table builder 25%, trie update 25%. The finish merges 95 runs (395 GB).
  - Their own conclusion: it needs threads per account, not a bigger budget.
- **Node pipeline around the store** (src/storage, src/state):
  - trie_store.zig: path-keyed nodes. A rewritten node replaces its predecessor and vacated paths are deleted in the same batch, so there is no GC.
  - trie_prefetch.zig: warm lanes walk the block's paths during execution, and the control thread files the results.
  - parallel_trie.zig: the root branch's 16 subtrees are computed on workers, with logs replayed in order.
  - root_ahead.zig: windows of storage changes are applied while the block executes, like reth's sparse-trie task.
  - persister.zig: one batch in flight on its own thread.
  - flat_cache.zig: hot committed values.
- **Results** (docs/RESULTS.md; e2e at 100 GiB, page cache dropped and tables re-linked before each phase, 5 cores and 24G per validator):
  - **tip20 20,645 tx/s**; against the reference (Oct 10, before its io_uring work), 20,866-21,014 vs 19,478-19,846 (1.06-1.08x).
  - At 10 GiB, tip20 runs 1.03-1.07x.
  - A disk node with about one read per cold key, root-ahead, a parallel trie and a background persister reaches reth parity at 100 GiB.

---

## 3. "Hydro" in Tempo's context

- **Hydro** is hydro.run (github.com/hydro-project/hydro), Berkeley's Rust distributed dataflow framework: typed locations (Process/Cluster/External), stream ordering and retry markers, and tick batching.
- **hempo** (tempoxyz/hempo, private) is "a Tempo node written in Hydro".
  - main holds only a README (commit 11783507). The work is the open PR #1 (+112,645 lines, 100 files) plus fix PRs #4-#8.
  - Thread [Explain the Simplex hydro system in hempo PR #1](/threads/2c1676da-4b42-4c83-ad97-5cf2b31fab3c) (Nov 5): Simplex is a sans-I/O Rust state machine that Hydro wraps and simulates. Production calls it from a Tokio loop, not a Hydro dataflow.
- **hempo's storage** (crates/hempo-state/src/store.rs, PR #1 head) is not a disk engine.
  - In memory: versioned StateViews per live block, sharing trie nodes.
  - On disk: only a whole-state snapshot ("HEMPOSNP", version, length, payload, keccak; written to .tmp, fsynced, renamed, directory fsynced) plus an append-only log of finalized blocks' changes ("HEML" frames with keccak checksums, fsynced before finalize returns).
  - Reopen loads the snapshot and replays the log, cutting a torn tail.
  - O(state) RAM: **nothing to borrow for 10/100 GiB storage.**
- **What is relevant is Hydro's optimization rule.**
  - Source: "Optimizing Distributed Protocols with Query Rewrites", SIGMOD'24: decoupling and partitioning, 2-5x on Paxos and 2PC.
  - tempolang already cites it in docs/PERF.md:188-193: find the bottleneck stage, partition it by key when it has no cross-key order, else decouple it onto its own cores.
  - The disk node's main thread is 95% busy doing build, root, finalize and admission in series. That is exactly what the rule targets. Rust spreads the same work over 20 tokio, 8 prewarm, ~80 proof/storage, 1 persistence and 1 payload-builder threads.
- The Pyramid thread "Improve Tempo storage performance" (/threads/22520f78-a919-48c3-bf1f-c45d27d72535, Nov 18) does not mention Hydro. It reports sharded MDBX at +8% TPS, and a cold-state stress batch that spent 141 s applying trie changes, 75 s writing hashed state and 0.3 s committing.

---

## 4. tempolang's own pending store work

### 4.1 PR #763: compact page format prototype (open, feat/store-page-format, +3,210/-6)

src-tl/store/pages.tl is new: 1,504 lines, all checked, no @legacy. It holds encoders, decoders and lookups only; the engine is not swapped.

- **Page header** (48 B, little-endian):

  ```
  0 kind u8 | 1 flags u8 | 2 n u16 | 4 end u16 | 6 0 u16 | 8 gen u32 | 12 checksum u32 | 16 owner 32
  ```

  The page size runs from 512 to 32,768 B. The checksum is a 64-bit multiply-xorshift folded to 32 bits, computed with its own field zeroed.
- **FS (kind 1).** One owner's run sorted by hslot. Each entry is sp u8, hslot[sp..32), vl u8, the value's last vl bytes, with a u16 directory growing down from the page's end.
  - Flags 0: the prefix is shared with the previous key, and lookup scans.
  - Flags 1: the prefix is shared with the page's first key, and lookup bisects (+0.7 B/slot).
- **FA (kind 2).** sp, haddr suffix, nonce LEB128, bl u8, balance stripped, fl u8, then the code hash, storage root and TIP-1108 commitment (32 B each) when present.
- **FP (kind 3).** Raw slot keys in FS order (rl u8, raw stripped), read only in sequence.
- **TP (kind 4).** Branch nodes in DFS pre-order: state u16, branch u16, el u8, ext nibbles, then a 32 B hash per branch child. Leaf hashes and a node's own hash are not stored.
- **Index entry** (16 B): key8 u64, page id u32, checksum u32. key8 is owner[0..4)+key[0..4) for FS/FP/TP and haddr[0..8) for FA. Lookup bisects, stepping back over equal key8s.
- **Measured on the 1 GiB dump** (22,777,212 slots):

  | | Today (tables 2 / 4 / 7) | Prototype, 4 KiB | Prototype, 16 KiB |
  |---|---|---|---|
  | B/slot | 119.9 / 47.1 / 38.3 = **205.3** | FS+FA 41.20 (99.4% fill) + TP 13.45 + index 0.21 = **54.87** | **53.56** |
  | With preimages | | **88.85** | 86.76 |

- **Speed per core:** FS encode 7.8M slots/s, decode 13.0M/s, index lookup 1.06 us, trie build 0.9M slots/s, verify 1.0M/s (keccak-bound).
- **10 GiB estimate:** 164M x 55 B = about **9.0 GB** without preimages and 14.6 GB with them, against Rust's 27.7 GB.
- **Not built yet:** WAL and delta, merge, top table and 2-nibble subtrie pages (TP is a DFS stream that can't be rewritten per subtrie), packing small owners, page allocation and free list, switching eng readers and the loader, crash DST.

### 4.2 PR #764: unfinalized block layers (closed as a PR, landed directly)

- **Where it landed:** src-tl/store/eng_layers.tl (1,068 lines) came in commit **c17d77e7** (2026-11-20, "feat(store): eng.tl unfinalized block layers"), an ancestor of main. d230d06c, which the brief names, is a later fix ("TL_SPLITVAL off over a disk store") on top of it.
- **API** (docs/STORAGE.md section 4):

  ```
  eng_stage_end(block) -> rc
  eng_root_at / eng_account_at / eng_slot_at / eng_code_at (block, ...)
  eng_has_slots[_at]
  eng_commit(block)          all layers <= block in ONE kv_commit
  eng_drop_after(block)
  eng_layers / eng_layer_tip / eng_config_layers(mib)
  ```

  Return codes: 9 pool full, 10 batch too large for kv, 12 wrong mode, 13 out of order.
- **Design** (eng_layers.tl:1-43).
  - A layer holds exactly the kv records a commit of that block would write, including td_stage trie node puts and deletes, plus wipe markers (table 0).
  - Every record is a version of its (table, key) in **one skip list** in kv key order. A key node is 256 B (LY_KN, 16 levels); a version header is 56 B (LY_VH).
  - The view at v takes a key's newest version <= v, else kv. Wipes hide older versions and every kv record under the account.
  - tdb_seek/next merge kv's cursor with the skip list, so td_trie_root over the newest layer's view computes the next root with no node copy.
- **Memory.** One arena pool of ram/4, with 5 size classes (64/128/256/640/1,088 B) and up to 65,536 layers (LY_LMAX). RAM only: close, crash or reopen drops all layers.
- **Proof of O(block):** eng_dst o (128 layers x 4 writes) gave 107 trie items per stage_end in the first quarter and 110 in the last. Wall-clock was not measured.
- **Limitations:**
  - Fixed per-block caps: ENG_ACAP 65,536, ENG_SCAP 131,072, ENG_CBUF 16 MiB.
  - A hot key's version chain makes reads O(chain).
  - No layered iterator.
  - Commit can fail with rc 10 on a long window.
  - Each trie read is O(log records) in the skip list on top of a kv B+tree lookup. The main-thread profile's td_region 22.5% / kv trie lookups 10.4% / seeks 6.4% is this path.

---

## 5. Cross-cutting findings: what worked, with numbers

1. **Don't store the bottom of the trie.** mojempo buckets: 2.335B -> 4.54M stored nodes, 409 -> 149 -> 77 GB, device reads per tx 9.8 -> 1.4, build root -68%, write bytes -38%. zempo's datadir is 4.1x the dump *because* it stores leaves. reth stores branches only. tempolang's TP (13.45 B/slot) still stores every branch. With buckets of ~512 leaves, stored nodes become about 1/400 of the slots and fit in RAM: 10 GiB has about 330k buckets, giving ~0.3M nodes = 0.2 GB (est.); 100 GiB has 3.3M buckets = 2 GB (est.).
2. **Owner once per page, hashed slot in trie order, stripped values.** mojempo's 37 B leaf, tempolang's 41.2 B FS+FA and zempo's 96 B+ with full keys show the range. Fences in RAM give one page per lookup; mojempo's strict-fence rule removes the second probe.
3. **One device read per cold key is the floor, and batching is what reaches it.**
   - mojempo ring QD64: 413-520k IOPS per thread, against 13-15k with pread at QD1.
   - zempo get_batch_at reads 128 keys per batch; mojempo state.vread batches.
   - Buffered I/O matched O_DIRECT for random 4 KiB reads (mojempo). O_DIRECT matters for *streams* (merges, scans, appends), so they don't evict lookup pages (policy 7: +5-10%).
4. **Caching committed upper nodes doesn't help cold.** mojempo's upper cache was rejected at -5%, and tempolang's write-through cache was flat. What helps is never storing them (resident tops) and not thrashing the page cache.
5. **Writes per slot are dominated by fresh trie nodes** (mojempo: 2.5 KB per cold slot write, 13.2 of 18.6 GB written). Bucket deltas cut this to about 1 KB per slot write. A logical WAL record (STORAGE.md section 3.2: ~40 B per write) plus a background merge cuts it further on the block path.
6. **Off-thread commit, persister and background merges are mandatory.**
   - mojempo: commit off the exec thread; a flush is the checkpoint; restart in about 1 s.
   - zempo: persister thread with one batch in flight.
   - Rust: persistence thread at 4.5% CPU.
   - tempolang today: finalization is 26% of the single main thread (kv_commit apply 7.3, checkpoint 5.7, second root 5.5).
7. **Restart and recovery must be O(log since the last flush).** mojempo: 0.5-1.2 s at 100 GiB.
8. **Bulk import parallelism.** mojempo partitions by the top nibbles of keccak(slot), uses waves per thread, builds subtries bottom-up and has workers write sealed pages at final offsets: 1.29M entries/s. zempo's single thread: 295k/s, writing 941 GB. tempolang today: 201k/s on one core. The #763 build rate (0.9M slots/s per core) x 8 cores is about 7M/s, so import is disk-bound (est.).
9. **Sustained-load decay is real.** mojempo lost 20-40% over 10 minutes from page-cache pressure under a cgroup cap. A 90 s bench hides it, so judge store changes on longer windows.
10. **Adversarial bucket growth needs a bound** (mojempo 2,048 leaves, then 16-way split). tempolang's FS page merge and split rule (split at 100%, join below 50%) covers this for flat pages, but a bucket-header scheme needs the same bound.

---

## 6. Design implications for tempolang (detailed)

See the structured summary. In short:

- **(a) Base and leaves.** Adopt #763's FS/FA pages as the immutable base and merge target. Align FS page boundaries to bucket boundaries (mojempo's "start a page rather than split a bucket").
- **(b) Trie: stored levels and buckets.**
  - Replace TP-for-every-branch with stored nodes only above a per-owner bucket depth D, where D = the nibble depth at which a subtree averages <= 512 leaves (~108 leaves per 4 KiB page -> buckets of 4-5 pages; or D at <= 108 leaves for one page).
  - Put each bucket's top branch (16 x 32 B child hashes) in the first FS page as a header. The upper nodes then fit in a RAM-resident top table (~2 GB at 100 GiB, est.).
  - Root per block = for each dirty bucket, rehash only the children its dirty keys touch from the bucket's leaves (already read for the value) and update the resident top. That removes td_region, kv trie-node lookups and seeks (~39% of the main thread) and TP's 13.45 B/slot.
- **(c) Finalization.** Turn the layers of eng_layers.tl into the engine's delta.
  - Finalization becomes "WAL append of the logical dirty list + fdatasync on the syncer", with no kv_commit on the main thread.
  - Merges write fresh FS pages in the background with O_DIRECT, and the page index flips with the superblock.
  - Keep the skip list but bound version chains: collapse versions <= the finalized block.
- **(d) Read batching.** Use one per-thread io_uring per worker with DEFER_TASKRUN|SINGLE_ISSUER, buffered reads and QD 64-256, issued from execution prefetch (hints) and the root planner in one batch per block. Use plain fadvise64 rather than IORING_OP_FADVISE, and plain syscalls for single reads.
- **(e) Preimages.** Remove the random Preimages put per new slot (the source of the 18.5 vs 0.47 KB/tx gap). Store FP pages co-sorted with FS (same order and owner) or off by default.
- **(f) Pipeline.** Apply Hydro's decouple and partition rule to the main thread: admission on front workers, root partitioned by owner and first nibble across workers, persist and merge on their own processes or threads.
- **(g) Import.** Parallel bulk import in the mojempo style (partition by owner + top nibbles, waves, bottom-up subtries, pages written at final offsets), writing <= 1.6x the final size.
- **(h) Bench window.** Measure under a cgroup with the page cache counted, over >= 600 s windows.
