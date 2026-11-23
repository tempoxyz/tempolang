# Rust tempo as benchmarked: how it reaches ~34k tx/s at 0.47 KB/tx (role: reth)

Scratch: ~/swarm/reth/{reth,tempo} (read-only clones). Helper sections follow below (A storage+persistence, B read path+state root, C txpool+builder+handoff), each with file:line refs. R = ~/swarm/reth/reth, T = ~/swarm/reth/tempo.

## 0. Version correction (matters for anyone reading reth source)

- "reth v1.19.0" in docs/REAL_STATE.md is really **tempo v1.19.0**: `scripts/storage/setup.sh:40,58` downloads release `tempo/v1.19.0` (tag commit `697ea978`, "chore(release): prepare v1.19.0", 2026-11-18).
- That tag pins **paradigmxyz/reth rev `31d05e14329ec25e0d559f901502c959aa04ddd8`** (T Cargo.toml:201+, crate version **2.11.0**, 2026-11-13). There is no reth v1.19.0 tag; reth tags jump v1.11.x to v2.x.
- reth 2.x has no classic MultiProofTask and no MemoryOverlayStateProvider. It uses evm2, V2 proofs, an arena sparse-trie cache task, `reth_storage_overlay`, and **storage v2** (hashed-only state, changesets in static files, history in RocksDB).

## 1. Argv and defaults that shape the run

From bench-e2e.nu `E2E_LOCAL_RETH_ARGS` (T bench-e2e.nu:28-47), `build-base-args` (T tempo.nu:2120-2145) and tempolang `scripts/storage/txgen.nu node-args` (gas limit `E2E_GAS_LIMIT` = 1e12, T bench-e2e.nu:19):

| Knob | Value in the run | Where set | Effect |
|---|---|---|---|
| persistence_threshold | **25** (reth default 50) | T bin/tempo/src/defaults.rs:204 | persist when >25 canonical blocks are in memory |
| num_state_masking_blocks | **10** (reth 30) | defaults.rs:205 | the newest 10 persisted blocks' state/trie writes stay in RAM, and overwrites collapse |
| memory_block_buffer_target | 5 (reth default) | R crates/engine/primitives/src/config.rs:17 | persist up to head-5 |
| persistence_backpressure_threshold | max(16, 2x25) = **50** | R crates/node/core/src/args/engine.rs:301-305 | engine stops draining input when 50 blocks are queued |
| suppress_persistence_during_build | **true** | defaults.rs:216 | no persistence cycle starts while a payload build is active (R crates/engine/tree/src/tree/mod.rs:2252-2257) |
| share_sparse_trie / share_execution_cache with builder | **true / true** (the flag is also on argv) | defaults.rs:217-218 | builder and validator share one cache and one preserved trie |
| cross_block_cache_size | 4 GiB (default, not on argv) | R config.rs:88-96; R crates/node/core/src/node_config.rs:43 | effectively 2^24 slots + 2^20 accounts + 2^14 codes (~2.25 GiB; split 88.88/5.56/5.56%, R crates/engine/execution-cache/src/cached_state.rs:1008-1031) |
| --builder.disable-prewarming=false | builder prewarm **on** | T crates/node/src/node.rs:118-129,200 | 8 prewarm threads run txs ahead of the builder |
| --builder.parallel | off (default) | node.rs:131-133 | sequential build |
| --engine.txpool-prewarming | off (default) | R engine.rs:274 | not in play |
| state_root_task_timeout | 4 s | R engine.rs:291 | then a serial-root fallback |
| payload builder | interval 100 ms, max_payload_tasks 1, deadline 4 | defaults.rs:169-176 | the build Freezes after its first success (T crates/payload/builder/src/lib.rs:1130) |
| txpool | additional_validation_tasks 8 (9 workers); argv: counts 200k, max-batch-size 200k, max-account-slots 150k | defaults.rs:178-199 | |
| --rpc.max-connections 10000, --rpc-cache.max-cached-tx-hashes 3M | | | the latter is not on the send path |
| MDBX | page 4 KiB, WRITEMAP, no readahead, SyncMode::Durable, growth 4 GiB | R crates/storage/db/src/implementation/mdbx/mod.rs:148-158,472,535; R crates/storage/db/src/utils.rs:6-17 | |

Thread pools with taskset 0-7 (available_parallelism = 8), from R crates/tasks/src/runtime.rs:40-56,985-1045:

- tokio 8 workers, plus blocking threads (the run observed 20 `tokio-rt`)
- cpu/rayon 8, rpc 8, storage 16
- prewarm 8, shared by engine prewarm and builder prewarm
- proof-strg **32** and proof-acct **32** (cpu x4)
- state-ovly 4
- commonware consensus 3
- dedicated `sparse-trie`, `persistence`, `payload-builder`, `builder-roots` and `builder-prewarm` threads

These match the per-thread profile in REAL_STATE.md exactly.

## 2. Storage layout, in one paragraph

Storage v2 (R crates/storage/db-api/src/models/metadata.rs:32-96; tempo import requires it, T crates/state-bloat/src/import.rs:277-281).

**MDBX holds only hashed canonical state:**
- `HashedAccounts`: keccak(addr) -> compact Account.
- `HashedStorages`: dupsort, key keccak(addr), subkey/value = keccak(slot) 32 B + big-endian U256 with leading zeros stripped. A 3-byte balance is a 35 B value.
- `AccountsTrie` / `StoragesTrie`: packed 33 B nibble keys; `StoragesTrie` is dupsort under keccak(addr). Values are BranchNodeCompact = 3x u16 masks (6 B), an optional 32 B root hash, and 32 B per set hash_mask bit.
- Bytecodes.

**Outside MDBX, and not plain state:**
- `PlainAccountState` / `PlainStorageState` are neither written nor read.
- Changesets go to static files (nippy-jar; StorageBeforeTx = 20 B address + 32 B plain slot + value).
- Account and storage history indices and tx-hash->number go to RocksDB (16 KiB blocks, 128 MiB block cache, synced WAL).

**Co-location:** every slot of a contract sits under its one hashed-address key, as an MDBX nested sub-page or sub-B-tree sorted by hashed slot. A contract's slots are therefore contiguous, though in random order within it.

**Per-slot cost:**
- ~50-55 B in `HashedStorages`.
- ~60-70 B in the block-0 static-file changeset row and ~30-50 B in the RocksDB history shard, both of which tempo's import writes for every dumped slot (import.rs:440-505).
- <10 B of trie.
- Total ≈ 159.5 B/slot measured (est. split; confirm with `tempo db stats --detailed-sizes` plus `du static_files rocksdb`).

**Implication:** roughly 100 of Rust's 159.5 B/slot is history/changeset bookkeeping for block 0, not state.

## 3. The block path

Proposer: the lone validator always proposes.

1. Consensus calls `fork_choice_updated(attrs)` and the engine hands the builder the **SavedCache** (cross-block execution cache) plus the **preserved sparse trie** (R crates/engine/tree/src/tree/payload_validator.rs:1922-1946; R crates/engine/tree/src/tree/state_root_strategy/mod.rs:982-1022).
2. The builder (one thread) pulls best txs from the pool. A `builder-prewarm` coordinator forwards each tx to the builder and also runs it on the 8-thread prewarm pool, 16 txs ahead, with FillOnMiss on the shared cache (T crates/payload/builder/src/prewarming.rs:57-250). The builder executes in order with LookupOnly on the same cache, so it finds state already loaded.
3. Each tx's state diff streams over a state hook into the engine-owned sparse-trie task (T lib.rs:435-438). That task hashes the diffs and reveals blinded paths through 16+16 proof workers (each holds an MDBX RO txn and reads the packed trie tables through the overlay), updates storage tries on rayon and the account trie on its own thread. **The root is ready almost as soon as the last tx executes.** The builder does not compute it; it awaits it (T lib.rs:824-865).
4. The built block goes out as `TempoBuiltPayload` carrying the executed block (bundle state, hashed state, trie updates). The node launcher sends `EngineApiRequest::InsertExecutedBlock` (R crates/node/builder/src/launch/engine.rs:417-421). The tree inserts it **without re-executing or re-rooting** and folds its bundle state into the execution cache (R crates/engine/tree/src/tree/mod.rs:1605-1646; R crates/engine/tree/src/tree/payload_processor/mod.rs:533-573). The sparse trie is published as the trie for the next parent (`publish_sparse_trie`, R state_root_strategy/mod.rs:817-835).
5. Persistence runs on its own thread, decoupled. It triggers when >25 canonical blocks are in memory and no build is active. One cycle writes ~20 blocks:
   - static files and RocksDB batches in parallel on the 16 storage threads;
   - then MDBX `write_hashed_state` (seek+upsert per slot) and the trie updates;
   - commit order: static files fsync, RocksDB WAL fsync, then one MDBX Durable commit (R crates/storage/provider/src/providers/database/provider.rs:569-815,4083-4109; R crates/engine/tree/src/persistence.rs:95-225).
   - Masking: hashed state and trie for the newest 10 of those blocks stay in RAM, and older writes those blocks overwrite are dropped (`disjointed_merge_batch`, provider.rs:734-754). With 1,000 hot senders and the same upper trie nodes, ~10 blocks of overwrites collapse into one write.
6. **Durability:** a crash loses ≤ ~25 in-memory blocks plus the ≤10 masked blocks' state. On restart, a partial-trie unwind runs (R crates/node/builder/src/launch/common.rs:1479-1521) and **consensus (commonware marshal) re-delivers finalized blocks above reth's persisted tip**, because the executor acknowledges finalization only after the EL reports the block persisted (T crates/consensus/src/executor/actor.rs:407,550-558). Rust does **no fsync per block**: about one fsync set per ~25 blocks (~8 s at 310 ms blocks).

Validation path (used for others' blocks, and for the proposer only if newPayload arrives before InsertExecutedBlock): the stack is evm2 per-block cache, then CachedStateProvider (cross-block), then OverlayStateProvider (ExecutionOverlay of unpersisted blocks), then MDBX `HashedStorages.seek_by_key_subkey(keccak a, keccak s)` (R crates/storage/storage-overlay/src/provider.rs:496-545,901-966). Prewarm runs 8 threads (prewarm.rs) and sends access hints to the sparse trie.

Intake:
- jsonrpsee runs on the 8 tokio workers; decode and signature recovery happen on the RPC task.
- One tx-batcher drains up to 200k requests and spawns one task per batch.
- 9 blocking validation workers each run one batch serially, with their own DashMap StateCache (2^17 accounts / 2^18 slots) that is **reset every head** (T crates/transaction-pool/src/validator.rs:372-441,865-880; T crates/transaction-pool/src/state_cache.rs:27-45).
- Insertion is serial, under `aa_2d_pool.write()` per tx (T crates/transaction-pool/src/tempo_pool.rs:603-700).
- The builder snapshot clones the expiring-nonce BTreeSet under the read lock (T crates/transaction-pool/src/tt_2d_pool.rs:808-827).
- Intake is the largest CPU consumer (tokio 35%) but runs off the block path.

## 4. Why Rust reads only 0.47 KB/tx cold

Arithmetic first:
- Rust: 0.47 KB x 3.15M included = **~1.5 GB per 90 s cold phase (~16 MB/s)**.
- tempolang: 18.5 KB x 123k = **~2.3 GB** (node's own 14.0 KB x 123k = 1.7 GB).
- The absolute volumes are similar. The difference is that Rust's reads are **not per transaction**: they are one-time first touches plus background write-path reads. tempolang's are per-transaction random reads on the block path.

What a tip20-preset transfer touches (T contrib/bench/txgen/presets/tip20.yml):
- Sender and recipient are both drawn from the same 1,000 `users`, the token from 4, and the fee token is pathUSD.
- Its keys fall into three groups:
  - ~8-10 shared hot slots: paused, policy, reward globals, ring_ptr, fee manager, collected fees.
  - ~4-6 per-user slots over only 1,000 users, so ≤ ~6k distinct keys for the whole run.
  - **2-3 per-tx-unique slots in the NonceManager precompile**: `expiring_nonce_seen[txhash]` (absent read, then write), `ring[idx]`, and `seen[old]` once the 3M ring wraps (T crates/precompiles/src/nonce/mod.rs:123-170,186-192).

Which tier serves each read:
1. **evm2 per-block cache.** The shared slots are read once per block.
2. **Cross-block execution cache.** It is updated with the block's post-state after every block (insert_state, R crates/engine/execution-cache/src/cached_state.rs:1133-1210) and caches absent values too. It is shared by builder and validator, and the proposer's InsertExecutedBlock writes into it. From the second block on, all ~6k user keys, ~1k accounts and the hot shared slots are in RAM. The 10 GiB of bloat is never touched.
3. **ExecutionOverlay of the ≤25 unpersisted blocks.** It answers anything recently written, including the new nonce slots, before MDBX is consulted.
4. **Preserved sparse trie, epoch-pruned only after persistence, keeping nodes touched by unpersisted blocks.** Trie paths for the hot keys and the NonceManager storage trie stay in memory, and the packed trie tables are read only for first reveals.
5. **What reaches disk:**
   - one-time first touches: ~1k accounts and ~6k slots, each a dupsort descent in a huge token sub-tree, plus their trie paths (≈ 30-40k pages ≈ 150 MB, est.);
   - the persistence thread's read-modify-write descents and RocksDB history point-reads/compaction (est. most of the rest);
   - NonceManager lookups of absent random keys, which land in **one account's dupsort sub-tree** (≤ ~9M entries ≈ 0.45 GB at full ring, est.), built during the run and therefore page-cache resident.
6. **Prewarm** does not cut bytes. It moves the first-touch misses off the serial builder thread (8 threads, 16 txs ahead).

Contrast with tempolang (REAL_STATE.md "Next"): every new slot puts keccak(slot) -> slot into Preimages, keyed by slot hash alone. That is a random leaf among ~170M entries per put, on the commit path. In addition, trie nodes are re-read from kv every block (td_region 22.5%), and the commit fsyncs per block.

## 5. CPU shape to beat (REAL_STATE.md profile, 1,193 s CPU over 366 s, 3.3 cores average)

- Serial chain: payload-builder 59 s, plus engine, sparse-trie and builder-roots ≈ 105 s for ~6.2M txs, i.e. **~9.5 µs of builder-thread time per transfer** (59 s / 6.2M) and ~17 µs of whole serial chain (est.).
- tempolang today: 640 µs of main thread per included transfer (disk node), and 36 µs build per tx in memory (36 µs at 1 GiB).
- To include 1.2 x 34.7k = **41.6k tx/s**, the serial critical path must be ≤ ~24 µs/tx at 100% occupancy (1e6 / 41.6k), or less once block finish and handoff are counted. Everything else (intake, state loads, proofs, persistence) must run concurrently with it, as in Rust.
- Rust gets there with ~130 threads oversubscribed on 8 cores while using only 3.3 cores on average.

---

# A. Storage layout and persistence (helper notes)

All paths relative to ~/swarm/reth/reth unless prefixed tempo/. Line numbers are at the checked-out revs. Items marked (est.) are my arithmetic, not measurements; no datadir exists on this Hand, so `db stats` was not run.

## 0. Headline answers

- Tempo runs **storage v2** (the default): `StorageSettings::base()` = `v2()` (crates/storage/db-api/src/models/metadata.rs:32-45); `--storage.v2` default true (crates/node/core/src/args/storage.rs:34-38,56-60). Tempo does not override it. tempo's `init-from-binary-dump` hard-fails on a non-v2 DB (tempo/crates/state-bloat/src/import.rs:277-281) and `regenesis` requires `storage_v2 && use_hashed_state` (tempo/bin/tempo/src/regenesis.rs:227-231).
- v2 = **Hashed-only**: `use_hashed_state() == storage_v2` (metadata.rs:~84). **PlainAccountState / PlainStorageState are not written or read** (reads: crates/storage/storage-overlay/src/provider.rs:530-541 and 929-951 branch on `use_hashed_state()`; `write_state` in v2 only writes bytecodes to MDBX, provider.rs:2576-2589). Canonical state = `HashedAccounts` + `HashedStorages` (+ trie tables), all in MDBX.
- v2 also moves: storage + account **changesets → static files** (nippy-jar), **history indices (accounts, storages) and tx-hash→number → RocksDB**, receipts + tx senders → static files (metadata.rs:61-96). Only the hashed state, trie tables, bytecodes, indices/checkpoints stay in MDBX.
- So per slot the bloated state costs three stores: MDBX `HashedStorages` entry + static-file block-0 `StorageChangeSets` row + RocksDB `StoragesHistory` key (+ a little trie). The init path writes all three for every dumped slot (import.rs:114-130, 195-215, 296-326, 440-470). That is why the datadir is 27.7 GB for an 11.1 GB dump (159.5 B/slot).

## 1. Tables and encodings

Table defs: crates/storage/db-api/src/tables/mod.rs.

| Table | Key | Value / SubKey | line | used in v2? |
|---|---|---|---|---|
| PlainAccountState | Address (20B) | Account | 404 | no (legacy v1 only) |
| PlainStorageState | Address | dupsort; SubKey B256 slot; Value StorageEntry{key,value} | 410 | no |
| AccountsHistory / StoragesHistory | ShardedKey<Address> / StorageShardedKey -> BlockNumberList | | 431/451 | **RocksDB** in v2 |
| AccountChangeSets | BlockNumber, dupsort SubKey Address, AccountBeforeTx | | 459 | **static file** in v2 |
| StorageChangeSets | BlockNumberAddress, dupsort SubKey B256, StorageEntry | | 468 | **static file** in v2 (StorageBeforeTx) |
| HashedAccounts | B256 keccak(addr) | Account | 478 | **MDBX, canonical** |
| HashedStorages | B256 keccak(addr), dupsort SubKey B256 keccak(slot) | StorageEntry{key: hashed slot, value: U256} | 487 | **MDBX, canonical** |
| AccountsTrie | StoredNibbles (65B) / Packed 33B | BranchNodeCompact | 494, 552-565 | MDBX |
| StoragesTrie | B256 hashed addr, dupsort SubKey StoredNibblesSubKey (65B) / Packed 33B | StorageTrieEntry | 500, 567-590 | MDBX |
| Bytecodes | B256 | Bytecode | ~397 | MDBX |
| StageCheckpoints (Finish), Metadata, ChainState, PruneCheckpoints | | | 515+ | MDBX |

Codecs (external crate paradigmxyz/reth-core rev 275ce4cf, pinned at reth Cargo.toml:689-693; I read a clone):
- **StorageEntry** (primitives-traits/src/storage.rs:57-72): 32-byte key (raw, uncompressed so MDBX dupsort ordering works) + `U256::to_compact` = big-endian with leading zero bytes stripped (codecs/src/lib.rs:390-400), i.e. 32 + 0..32 B. MDBX stores the length, no length prefix. A typical TIP-20 balance (<2^64) is 32+≤8 = ≤40 B.
- **Account** (primitives-traits/src/account.rs:166+): LegacyAccount Compact = bitflags header + varint nonce + stripped-U256 balance + optional 32B bytecode_hash (~3-45 B). Optional account-ext tail only if feature on.
- **BranchNodeCompact** (codecs/src/alloy/trie.rs:56-80): state_mask u16 BE + tree_mask u16 + hash_mask u16 (6 B), then optional 32B root_hash (present iff hash_mask.count_ones()+1 == num_hashes), then N×32B hashes. Size = 6 + 32·(popcount(hash_mask) [+1]).
- **PackedStoredNibbles / SubKey** (crates/trie/common/src/nibbles.rs:148-257): 32B packed nibbles right-padded + 1B nibble count = 33 B fixed (v1 was 65 B). **StoragesTrie value = PackedStorageTrieEntry** = 33B subkey + BranchNodeCompact (crates/trie/common/src/storage.rs:55-89). v2 uses `PackedKeyAdapter` (reth_trie_db::PackedKeyAdapter; tempo import.rs:42, 335-345); v1 uses `LegacyKeyAdapter`; chosen by `with_adapter!` in write_trie_updates_sorted (provider.rs:3270-3282).
- **StorageBeforeTx** (static-file changeset row, crates/storage/db-models/src/storage.rs:11-60): address 20B + key 32B (PLAIN slot, not hashed) + stripped U256 → ~60-70 B/row before nippy-jar framing. Block-0 changeset for every dumped slot is written by tempo import.rs:440-470 (`StaticFileSegment::StorageChangeSets`).
- **StoragesHistory RocksDB key**: StorageShardedKey = address 20 + slot 32 + u64 BE highest-block = 60 B; value IntegerList (roaring-ish) of block numbers; init writes one shard `[0]` per slot via `StorageShardedKey::last` (import.rs:473-505).

### MDBX configuration (crates/storage/db/src/implementation/mdbx/mod.rs, args crates/node/core/src/args/database.rs)
- Page size: `default_page_size()` = OS page size clamped to [4096, 65536] (crates/storage/db/src/utils.rs:6-17) => **4 KiB on x86 Linux**; `--db.page-size` only at DB creation (database.rs:~40-47). Tempo sets no override (rg of page_size/sync_mode/DatabaseArg in tempo bin/crates: none).
- Geometry: size 0..8 TiB, **growth_step 4 GiB**, shrink_threshold 0 (mod.rs:148-153). max_dbs 256 (:483), **max_readers 32,000** (:51, :541).
- Flags (RW): **WRITEMAP on** (:472), **no_rdahead=true** (readahead off, since random access; :535), **coalesce=true** (:536), rp_augment_limit 256 K pages (:567). handle_slow_readers just warns >10 GiB (:498-529).
- **SyncMode::Durable** default (:158, `--db.sync-mode` unset in Tempo): every MDBX commit fsyncs data + meta. (SafeNoSync/UtterlyNoSync would add a 60 s forced steady commit, :57-66.)
- Dupsort co-location: for `HashedStorages` the key (32B hashed address) appears once and all of an account's values (32B hashed slot + value) form an MDBX nested sub-page (small) or a sub-B+tree (large; the bloated TIP-20 contracts) sorted by hashed slot. Slots of one contract are thus adjacent in sorted-hash order, but since the slot is keccak-hashed, **a given contract's slots a transfer touches (sender balance, recipient balance, nonce ring) are scattered randomly across that contract's sub-tree pages** - no locality between a user's slots. Per dup value node cost ≈ 8B node header + 2B page pointer + (32+value) B, i.e. ~50-55 B/slot at the ~100% fill an append_dup bulk load gives (est.).

### Per-slot byte budget (est., to compare with measured 159.5 B/slot)
- MDBX HashedStorages: ~50-55 B (above).
- Static-file StorageChangeSets block 0: ~60-70 B (+ nippy-jar offset index; compression of that segment not verified).
- RocksDB StoragesHistory: ~60 B key + ~10-20 B value raw ~ 75 B; after LZ4/zstd and prefix sharing probably 30-50 B (16 KiB blocks, LZ4 non-bottom, Zstd bottommost: rocksdb/provider.rs:113, 238-240, 278-283).
- Trie (AccountsTrie+StoragesTrie): small; lowest-level branches whose children are all leaves have hash_mask=0 → 33B key + 6B value (~40 B per 2-16 slots) (est. <10 B/slot).
- Sum ≈ 150-190 B, consistent with 159.5 B. **Measure with `tempo db stats --detailed-sizes` (crates/cli/commands/src/db/stats.rs also reports static files and RocksDB) + `du` of static_files/ and rocksdb/**.

### RocksDB (v2 history) options (crates/storage/provider/src/providers/rocksdb/provider.rs)
Block cache 128 MiB (DEFAULT_CACHE_SIZE :110), block size 16 KiB (:113), 6 background jobs (:116), write buffer 128 MiB per CF (:140-146), write-buffer manager 4 GiB (:150-156), auto-commit 512 MiB (:158-166), bytes_per_sync 1 MiB, WAL TTL 0. Commits use `WriteOptions::set_sync(true)` (synced_write_options :42-47; commit_batch :1444-1451) = fsync WAL each persistence cycle. TransactionHashNumbers CF has no compression/bloom (:305-319). History write does a point read of the last shard per changed (addr,slot) (storage_history_shards_to_put :1631+) - random RocksDB reads in the persistence thread.

## 4. Persistence

### Defaults for this run
tempo/bin/tempo/src/defaults.rs:208-221 (init_engine_defaults): persistence_threshold=25, num_state_masking_blocks=10, always_process_payload_attributes_on_canonical_head, suppress_persistence_during_build=true, share_sparse_trie=true, share_execution_cache=true. reth defaults otherwise: memory_block_buffer_target=5 (crates/engine/primitives/src/config.rs:17); persistence_threshold 50 and masking 30 are overridden; backpressure threshold = max(global default 16, 2×persistence_threshold) = **50** (crates/node/core/src/args/engine.rs:301-305, 690-694). Invariant checked at construction: masking + memory_block_buffer_target (10+5=15) < persistence_threshold 25 (config.rs:73-86). Cross-block execution cache default 4 GiB (config.rs:88-96).

### Threads / services
- `persistence` OS thread (spawn_os_thread, crates/engine/tree/src/persistence.rs:321; PersistenceService::run :95-130): single serial loop over SaveBlocks / RemoveBlocksAbove / SaveFinalizedBlock / SaveSafeBlock actions (mpsc). Only one action in flight (engine's `persistence_state.in_progress()`). Finalized/safe numbers are queued and written inside the next SaveBlocks commit to avoid an extra fsync (persistence.rs:60-66, 173-181, 200-211).
- Inside save_blocks_inner the work fans out on `runtime.storage_pool()` rayon scope (provider.rs:631-663): static-file writer tasks (headers, txs, senders, receipts, account changesets, storage changesets; each `write_segment` ends with `sync_all()`: static_file/manager.rs:613-625, 632-732), RocksDB tasks (tx-hash, account history, storage history; rocksdb/provider.rs:1459-1528), while the calling persistence thread does the MDBX writes. All run concurrently; the scope joins them.
- Pruner runs after the ack on the persistence thread (maybe_run_pruner persistence.rs:227-240). Tempo prune: account/storage history + bodies minimal retention (defaults.rs:224-236 MINIMAL_PEER_SYNC_RETENTION_BLOCKS).

### When persistence triggers (crates/engine/tree/src/tree/mod.rs)
`advance_persistence` (:1453-1475) is called from the engine loop after every message/poll (:551-553, 606). `get_save_blocks_input(PersistTarget::Threshold)` (:2233-2325):
1. Skip if `suppress_persistence_during_build && payload_builds.is_active()` or backfill not idle (:2252-2257). => **While a payload build is active no persistence cycle starts** (Tempo sets this true, so with 100 ms rebuild interval and constantly active builds, persistence mostly starts in gaps; in-memory chain grows until backpressure).
2. Skip unless `canonical_in_memory_state.canonical_chain().count() > persistence_threshold (25)` (:2260-2265).
3. new_db_tip = canonical_head − memory_block_buffer_target(5) (:2267-2271); skip if ≤ prev_db_tip.
4. new_partial_state_trie = max(prev_partial_state_trie, new_db_tip − num_state_masking_blocks(10)) (:2273-2276).
Steady state therefore: once head−persisted > 25 blocks, one cycle saves ~20 blocks (head−5−prev tip, >=21 at the first trigger), then the count drops to ~5-6 in memory and the next trigger needs ~25 again. A cycle is skipped, not queued, if one is in flight.
Backpressure: if a persistence is in progress and (in-memory canonical blocks − 5) ≥ 50, the engine stops draining its input channel (mod.rs:500-512, 566) i.e. stalls newPayload/FCU processing. With 11.9k-tx blocks a slow commit therefore throttles consensus delivery.
Shutdown: `persist_until_complete` (:1478-1500) flushes everything to head on Terminate (:1565-1575).

### What "state masking" means exactly (crates/storage/provider/src/providers/database/save_blocks.rs:1-130)
Two frontiers in the Finish stage checkpoint: `db_tip` (block bodies, receipts, changesets, history, tx lookup durable) and `Finish.partial_state_trie` (hashed state + trie tables durable). `partial_state_trie ≤ db_tip`; the last `num_state_masking_blocks` (10) blocks above partial_state_trie are the **masking suffix**: their hashed-state and trie updates stay only in memory (they are not written this cycle). SaveBlocksInput splits blocks into persist_rest_blocks (prev_db_tip, new_db_tip], state_trie_blocks (prev_pst, new_pst], state_trie_masking_blocks (new_pst, new_db_tip]. The writer `disjointed_merge_batch(batch, mask)` **drops any hashed-state/trie update in state_trie_blocks that a masking block overwrites** (provider.rs:734-754) - only the newest value of each slot/trie node is written when its block leaves the mask. For a workload hammering the same 1,000 accounts' balance slots and the same top trie nodes every block, this removes most MDBX write amplification: ~10 blocks' overwrites of the same keys collapse into the value as of block (db_tip−10). Cost: DB at db_tip is not a complete snapshot; reads/state roots must overlay the 10 masking blocks (see below), and restart requires a partial-trie unwind (below).

### save_blocks write order (provider.rs:537-567 -> save_blocks_inner :569-815)
1. Frontier check vs Finish checkpoint (:538-557).
2. Parallel: static files (headers, txs, senders, receipts, account+storage changesets for persist_rest_blocks) each `sync_all()` (fsync) ; RocksDB batches for tx-hash numbers + account history + storage history are built and *pushed to `pending_rocksdb_batches`* (not yet committed) (rocksdb/provider.rs:1530-1627).
3. MDBX (persistence thread), per block: HeaderNumbers, BlockBodyIndices, TransactionBlocks (insert_block_mdbx_only :838-868); `write_state` writes only Bytecodes in v2 (:2576-2589).
4. One batched `write_hashed_state(merged)` (:2831-2868): per hashed address upsert/delete in HashedAccounts; per hashed slot: `seek_by_key_subkey` + `delete_current` + `upsert` (zero => delete only) - a random read-modify-write per slot (O(log N) page descents through 4 KiB pages; cold pages hit the block device here). Then `write_trie_updates_sorted(merged)` (:3270-3282, :3215-3260): account-trie upsert/delete, storage-trie per hashed account.
5. `update_history_indices` is a no-op in v2 (:3572-3582; done in RocksDB step 2).
6. `update_pipeline_stages` + Finish checkpoint {block_number: db_tip, partial_state_trie: Some(pst) when pst<db_tip} (:765-781).
7. Back in persistence.rs on_save_blocks (:163-225): optionally save finalized/safe, then `provider_rw.commit()` (:213).
### Commit order and durability (provider.rs:4083-4109)
`commit()`: (a) `static_file_provider.finalize()` (finalize/index+sync, already synced per segment), (b) each pending RocksDB batch `commit_batch` with sync=true (WAL fsync), (c) `tx.commit()` MDBX Durable (fsync data pages + meta). MDBX commit is last, so a crash between (a)/(b) and (c) leaves static files/RocksDB ahead of MDBX; startup `check_consistency()` (node/builder/src/launch/common.rs:573-580) heals by unwinding the ahead layers. The Finish checkpoint (in MDBX) is the commit point. BAL store flushed after the commit (persistence.rs:214-218). Timings are recorded as `SaveBlocksTimings` (sf, rocksdb, mdbx, write_state, write_hashed_state, write_trie_updates...) and `CommitTimings{sf,rocksdb,mdbx}` (provider.rs:608, 4088-4105) and `PersistenceMetrics.save_blocks_duration_seconds` / `save_blocks_batch_size` (persistence.rs:219-221) - **no number is visible in source; read the `reth_...save_blocks` / `engine.persistence_duration` histograms or run with `RUST_LOG=providers::db=debug`** to get the ~21-block cycle time.

### In-memory tree and how blocks leave it
- `ExecutedBlock` (crates/chain-state/src/in_memory.rs:742-764): Arc<RecoveredBlock>, Arc<BlockExecutionOutput> (bundle state + receipts), lazily computed `trie_data` (hashed post-state + trie updates), optional BAL. The engine tree keeps these in `tree_state.blocks_by_hash`, and `canonical_in_memory_state` holds the canonical chain.
- After a save completes, `on_persistence_complete` (mod.rs:1531-1585) -> `on_new_persisted_block` (:2336-2370): `remove_persisted_blocks_until(last_persisted_block, in_memory_persisted_block.number)` (chain-state in_memory.rs:323), where in_memory_persisted_block = **last_state_trie_persisted_block** (so blocks stay in memory until their hashed state/trie is durable, i.e. ≥ masking+buffer = ~15 blocks retained), `remove_before` (mod.rs:3640), evicts cached changesets below persisted tip −CHANGESET_CACHE_RETENTION_BLOCKS, and `precompute_execution_overlay` for the new anchor.

### How reads see in-memory blocks
There is **no MemoryOverlayStateProvider in this rev** (rg: none). Instead `reth_storage_overlay` (crates/storage/storage-overlay):
- `OverlayManager` (manager.rs:49+) tracks in-memory blocks (insert_block :287, remove_blocks :385), caches changesets and builds overlays; `OverlayBuilder` (builder.rs:184+) resolves the in-memory chain ending at a parent hash.
- `ExecutionOverlay` (builder.rs:66-170): per-address accounts, per-(address, slot) storage values, storage_wipes, code hashes, and block hashes accumulated from the in-memory blocks' BundleStates (extend_state :134-170) - a plain hash map overlay of *plain* keys.
- `StateTrieOverlay` (builder.rs:36-60): TrieInputSorted = hashed-state + trie-updates of the masking/in-memory blocks for state-root/proof computation.
- `OverlayStateProvider` (provider.rs:162-190), created from an open MDBX RO provider (read txn on latest DB state, snapshot at db_tip frontiers): `basic_account` (:496-526) and `storage` (:901-926) first consult the ExecutionOverlay; if absent and the DB has moved past the overlay anchor (`historical_fallback`), use history lookups (RocksDB history info -> static-file changeset or DB); else read DB: `HashedAccounts` get by keccak(addr) (:530-541) / `HashedStorages` `cursor.seek_by_key_subkey(keccak(addr), keccak(slot))` (:929-948). So every SLOAD that misses the overlay costs 2 keccaks + an MDBX dupsort seek on 4 KiB pages.
- The engine validator wraps this with the cross-block execution cache (`CachedStateProvider::new_with_mode`, tree/payload_validator.rs:680; 4 GiB default) and builds the factory at payload_validator.rs:1405-1450; Tempo shares that cache with the payload builder (`--engine.share-execution-cache-with-payload-builder`). With 1,000 hot accounts these reads are nearly all cache hits after warm-up, consistent with only 0.47 KB/tx cold reads.
- (Not verified: exactly which provider Tempo's payload builder uses outside the shared cache; see tempo/crates/payload/builder/src/lib.rs.)

### Crash / durability model
- Lost on crash: all blocks above `db_tip` (≤ ~25 blocks in memory) plus, for blocks in (partial_state_trie, db_tip], the hashed-state/trie writes (their block data/changesets ARE durable). On restart reth reads Finish.partial_state_trie < Finish.block_number and runs a **partial-trie unwind** pipeline to partial_state_trie (launch/common.rs:1479-1520, marker `partial_state_trie_unwind` :1521; recovery logic :585-600) - it unwinds the ≤10 masking blocks of state using the static-file changesets (re-executing is not needed) and the persisted frontier becomes partial_state_trie, plus `check_consistency` heals SF/RocksDB aheadness (:573-580).
- Tempo layering: the marshal actor (commonware consensus storage, own archives under the consensus dir) is the source of truth; the executor acknowledges a finalized block to marshal **only after the EL reports it persisted** (`persisted_blocks` watch via `subscribe_persisted_block`, tempo/crates/consensus/src/executor/actor.rs:12-22 docs, :407, :550-558 `acknowledge_persisted`). On restart marshal resumes from its last processed height (tempo/crates/consensus/src/alias.rs:204-250) and re-delivers finalized blocks above reth's persisted tip via newPayload/FCU, so a crash loses no finalized block, only the work of re-executing ≤ ~25-35 blocks (persistence_threshold plus a masking unwind). For this single-validator benchmark with `--consensus.verification-mode deferred` the same applies.
- The ack gating also means finalized-block progress visible to consensus is bounded by persistence latency (blocks are acked in persist batches).

## Open items to measure
1. `tempo db stats --detailed-sizes` + `du -sh static_files rocksdb` for the true per-table split of the 27.7 GB.
2. save_blocks timing histogram / debug logs for the ~21-block commit and the sf/rocksdb/mdbx split.
3. How often `suppress_persistence_during_build` defers cycles under 50k tx/s offered (in-memory chain length vs backpressure at 50).

---

# B. Read path, prewarm, execution cache, state root (helper notes)

Paths: R = ~/swarm/reth/reth, T = ~/swarm/reth/tempo. All line numbers are from the checkouts (read-only). Items marked **[inferred]** are my reasoning, not read directly from code. NB: this reth rev has been heavily refactored vs. classic reth: **no classic MultiProofTask / revm**; EVM is `evm2`, proofs are "V2" proofs, and the state-root job is a *sparse-trie cache task* fed by proof workers.

## 0. Effective config for this benchmark

| knob | value | where |
|---|---|---|
| persistence_threshold / masking blocks | 25 / 10 (reth default 50 / 30) | T bin/tempo/src/defaults.rs:204-205; R crates/engine/primitives/src/config.rs:7,10 |
| suppress_persistence_during_build | true | defaults.rs:216 |
| share_sparse_trie_with_payload_builder | true (needs `--builder.max-tasks 1`, enforced T bin/tempo/src/lib.rs:285-292) | defaults.rs:217 |
| share_execution_cache_with_payload_builder | true (tempo can turn off via `engine_disable_execution_cache_sharing_with_builder`, lib.rs:107-114) | defaults.rs:218 |
| cross_block_cache_size | 4 GiB | R config.rs:88-96 (`default_cross_block_cache_size`), used at config.rs:267 |
| multiproof_chunk_size | 5 | R config.rs:36, 269 |
| sparse_trie_prune_depth | 4 (**vestigial**, see §3.4) | R config.rs:53, 276 |
| state_root_task_timeout | **4 s** via CLI default (`Some("4s")`) | R crates/node/core/src/args/engine.rs:291, 509-513, 762. (Constant DEFAULT_STATE_ROOT_TASK_TIMEOUT=1s at config.rs:56 is the TreeConfig-only default, overridden by CLI) |
| engine reserved_cpu_cores | 1 (but **ignored**, see §4) | config.rs:47; R crates/tasks/src/runtime.rs:218-222; R crates/node/builder/src/launch/common.rs:236-238 |
| txpool_prewarming (`--engine.txpool-prewarming`) | **false** (default; tempo does not enable it) | engine.rs:274, 393-397; config.rs:265 |
| prewarm_reuse (`--engine.prewarm-reuse`) | false | engine.rs:573-577, 664 |
| engine disable_prewarming | false (so tx prewarm in validation is ON) | engine.rs:388 |
| builder prewarming | ON: `--builder.disable-prewarming=false` => `enable_prewarming: true` | T crates/node/src/node.rs:115-132, 200 |
| builder parallel (`--builder.parallel`) | **false** (hidden, "in development") => non-parallel prewarm-assisted sequential build | T node.rs:132-133, 194-201 |
| consensus.worker-threads | 3 (commonware runtime, extra threads) | T crates/consensus/src/args.rs:145 |
| storage layout | `StorageSettings::base()` = **v2**: HashedAccounts/HashedStorages + PackedAccountsTrie/PackedStoragesTrie, history in RocksDB (assuming a freshly initialised datadir) | R crates/storage/db-api/src/models/metadata.rs:32-45, 86-88 |

## 1. State provider stack used by validation (engine tree)

Entry: `BasicEngineValidator::validate_block_with_state` (R crates/engine/tree/src/tree/payload_validator.rs; flow doc :1-80). Phases overlapped: payload-convert, tx-iterator, prewarm, receipt-root, sparse-trie state-root job, hash-post-state, deferred trie input.

Layers, top to bottom (R payload_validator.rs:636-700 `make_state_provider`):

1. **evm2 in-block cache** (`State`/read-through overlay in the EVM DB) – per block, dies after block. Reason given in the code comment (:658-668): for serial execution the main executor uses `CacheFillMode::LookupOnly` (`make_state_provider(false)`, :716-719), because evm's own cache already memoises a miss and the cache is bulk-updated after the block from the BundleState.
2. **CachedStateProvider** (R crates/engine/execution-cache/src/cached_state.rs:93-280, impl :845-940) with optional `TxPoolPrewarmCacheSnapshot` tier first (txpool.rs:1-60; unused here because txpool prewarming is off). LookupOnly: hit → return; miss → fall through to DB provider *without* inserting (:866-872, :903-909).
3. **OverlayStateProvider** over a MDBX RO tx (R crates/storage/storage-overlay/src/provider.rs). `basic_account` (:496-528), `storage` (:901-935), `bytecode_by_hash` (:593) first consult an **ExecutionOverlay** = merged in-memory (not-yet-persisted) blocks' accounts/storage/code (builder.rs:61-100, manager.rs:1-60; precomputed after each persistence, tree/mod.rs:2359-2363), then (v2) hit MDBX: `HashedAccounts.get(keccak(addr))` (:530-545) or `HashedStorages` dup-cursor `seek_by_key_subkey(keccak(addr), keccak(slot))` (:941-966). With the default (non-hashed) layout it would use PlainAccountState/PlainStorageState.
4. **MDBX** (page cache/mmap; RO txn per provider: `state_provider_factory.database_provider_ro()`, payload_validator.rs:~682).

Trie reads (proof workers, serial fallback) use the same OverlayStateProvider as `TrieCursorFactory` (provider.rs:989-1030): `InMemoryTrieCursor` (in-memory trie updates overlay, `overlay.input().nodes`) wrapped around `DatabaseAccountTrieCursor<PackedAccountsTrie>` / `DatabaseStorageTrieCursor<PackedStoragesTrie>` (v2; legacy AccountsTrie/StoragesTrie when !is_v2, :992-1019), and `HashedCursorFactory` over HashedAccounts/HashedStorages (:1030+) overlaid with in-memory hashed state.

## 2. Execution cache (cross-block)

File: R crates/engine/execution-cache/src/{lib.rs,cached_state.rs}.

* **What**: three caches in `ExecutionCacheInner` (cached_state.rs:959-985): `code_cache: FixedCache<B256, Option<Bytecode>>`, `storage_cache: FixedCache<(Address,StorageKey), StorageValue>` (flat per-slot), `account_cache: FixedCache<Address, Option<Account>>`. Library `fixed_cache` (fixed-size concurrent table, power-of-two entries, epoch-enabled, evicts on collision; stats handler counts collisions: :751-840). Not moka. I did not read the fixed_cache crate source, so "direct-mapped/one entry per bucket" is **[inferred]** from "collisions evict a different key" comments (:759-764).
* **Sizing** (:1008-1031): budget split 5.56% code / 88.88% storage / 5.56% account of 4 GiB; entry sizes rounded to 128 B (cache-line aligned bucket: :26-50): storage entry = 8 (tag) + 52 (addr+key) + 32 (value) → 128 B; account entry → 128 B; code entry = ~8 KB avg estimate → 8,320 B (:53-63). `bytes_to_entries` rounds **down** to a power of two (:995-1005). My computation: storage 3.82 GB/128 B ≈ 29.9 M → **2^24 = 16,777,216 slots (~2 GiB)**; accounts 239 MB/128 ≈ 1.87 M → **2^20 = 1,048,576**; code 239 MB/8,320 ≈ 28.7 k → **2^14 = 16,384**. So effective use is ~2.25 GiB of the nominal 4 GiB.
* **Absent values**: storage misses are stored as `U256::ZERO` (insert path :877-895, `unwrap_or_default`), so *negative* lookups are cached too (accounts: `Option<Account>` stores None).
* **Cross-block reuse**: `PayloadExecutionCache` = `Arc<Mutex<Option<SavedCache>>>` (lib.rs:35-45), one slot keyed by the block hash whose *post-state* it holds. `checkout(parent_hash)` (lib.rs:66-110): if the held hash == parent and Arc refcount ==1 → reuse (zero copy); if available but hash ≠ parent (fork) → `clear_with_hash` and reuse; if another task still holds it → `InUse` and the caller executes **without** a cache (warn "Execution cache still in use", R payload_processor/mod.rs:504-526); `Empty` → `ExecutionCache::new(cross_block_cache_size)` (:515-523, allocation of 4 GiB budget on first use).
* **Update after each block**: prewarm task `save_cache` (R payload_processor/prewarm.rs:~469-525): under the mutex, `new_cache.cache().insert_state(&execution_outcome.state)` (insert code, then per modified account all storage slots then account info; cached_state.rs:1133-1210; an inter-tx SELFDESTRUCT of a contract with code clears everything :1175-1190), then **blocks on `valid_block_rx`** (block validated) before replacing; on invalid block the cache is dropped. So the cache is exactly "post-state of the canonical tip" plus everything read during prewarm of earlier blocks. Locally built, already-executed blocks inserted with `InsertExecutedBlock` go through `PayloadProcessor::on_inserted_executed_block` (payload_processor/mod.rs:~535-580; call site tree/mod.rs:1605-1635), same `insert_state`, skipped if cache in use.
* **Sharing with the builder** (share_execution_cache_with_payload_builder): at FCU-with-attributes, `payload_builder_resources` (payload_validator.rs:1922-1944, called from tree/mod.rs:3601) does `payload_processor.cache_for(parent_hash)` and hands that `SavedCache` (an Arc clone => the engine cannot reuse it until the builder drops it) to the builder as `BuildArguments.execution_cache` (T crates/payload/builder/src/lib.rs:268-273). The builder wraps its provider: `CachedStateProvider::new(&evm_state_provider, cache, metrics)` = LookupOnly (lib.rs:306-316), and its prewarm workers use `CachedStateProvider::new_prewarm` = FillOnMiss on the **same** cache (T crates/payload/builder/src/prewarming.rs:~416-430). Net effect: the builder's prewarm threads fill the shared cache with the txs' read set; the builder's serial executor then hits it. `wait_for_caches` (payload_validator.rs:1950-1980) lets backpressure wait for the cache mutex + sparse-trie slot.

## 3. Prewarm

### 3.1 Engine (validation) prewarm — R crates/engine/tree/src/tree/payload_processor/prewarm.rs
* Thread: a named dedicated OS thread `prewarm` runs `PrewarmCacheTask::run` (mod.rs:483-486); it spawns `prewarm-txs` (prewarm.rs:166-250) which uses `in_place_scope` on the **runtime's prewarming_pool** (rayon `WorkerPool` "prewarm-NN") with a per-thread `WorkerStatefulPool` holding one EVM + one DB provider per worker (`evm_for_ctx`, :787-815; lazily created per worker per block: MDBX RO tx + CachedStateProvider::new_prewarm + nonce/balance checks disabled).
* **Thread count**: `prewarming_threads: None` → `default_threads` = `available_parallelism()` = 8 with taskset 0-7 (R crates/tasks/src/runtime.rs:1031, :218-222). (Linux available_parallelism honours sched affinity, so 8 not host cores.)
* Skipped when block has < 5 txs (`SMALL_BLOCK_TX_THRESHOLD`, payload_processor/mod.rs:55, :264-ish `prewarms_transactions`: also off for BAL parallel or disable_prewarming). Tx-converted txs are cloned to both an executor channel and a prewarm channel (convert_serial, mod.rs:~600-625; parallel path with rayon above a tx-count threshold, :233-345).
* What it does per tx (`transact_worker`, :~290-420): skips txs with index < `executed_tx_index` (main loop already past), runs `evm.transact_and_discard` fully speculatively against the parent state + shared cache (so *sender, token, precompile accounts and every slot touched* are loaded and inserted via get_or_try_insert in FillOnMiss mode), then for `index > 0` converts the tx's *account changes* into `MultiProofTargetsV2` and sends them as **access hints** (`StateRootHintStream::on_access_hint`) so the sparse-trie task can start fetching proofs for leaves that will change before real execution gets there (:300-345). Withdrawal targets are sent after dispatch (:~236). Speculative failures (wrong nonce order, etc.) are just counted. Prewarm results reuse (`prewarm_results`/`refresh_results`, MAX_REFRESH_ROUNDS 4, REFRESH_WINDOW 64) is **off** (needs --engine.prewarm-reuse).
* Stop: after main execution, `stop_prewarming_execution` flips `terminate_execution`; `terminate_caching` → `save_cache` (above).

### 3.2 Builder prewarm (tempo) — T crates/payload/builder/src/{lib.rs,prewarming.rs}
* `enable_prewarming=true`, `enable_parallel=false` → `PayloadTransactions::Prewarming(StateAwareBestTransactions::new(BestTransactionsPrewarming::new(ctx, raw_best_txs)))` (lib.rs:465-490).
* Coordinator on named thread `builder-prewarm` (prewarming.rs:57-70) takes txs from the pool's `BestTransactions` iterator in order, and schedules each on **the same runtime prewarming pool (8 threads)**; initial lookahead = 2 × pool threads = **16 txs** in flight, then 1 new tx per completed prewarm (prewarming.rs:96-130). Each worker executes the tx with nonce+balance checks disabled (non-parallel mode, :418-425) against `state_by_block_hash(parent)` + FillOnMiss shared cache; result is discarded (`return None` when !parallel, :211). The tx is forwarded to the builder thread *before* its prewarm job (:117-122), so the builder executes in pool order on its own thread (the sequential executor, lib.rs:420-437, with a state hook feeding the sparse trie, :435-438).
* Parallel-replay mode (`StorageActionReplay`, `is_parallel_candidate` = payment-lane + 2D/expiring nonce, :497-509) exists but is **off** (`--builder.parallel` default false).
* Block build stops by time budget/gas; with `--builder.gaslimit 1e12` it is time bound (build_plan in lib.rs:~500-560), consistent with ~11.9k txs per ~350 ms-class blocks.

### 3.3 Txpool prewarm
`TxPoolPrewarm` (R execution-cache/src/txpool.rs snapshots + payload_validator.rs:~1880-1920 `txpool_prewarm.start/pause`) speculatively executes pending pool txs between payloads into a `CachedReads` snapshot used as the first lookup tier. **Disabled** by default (`--engine.txpool-prewarming`), tempo doesn't flip it → not in play.

## 4. Thread pools with 8 visible cores (taskset 0-7)

`default_thread_count` ignores reserved_cpu_cores (R runtime.rs:216-222; common.rs:236-238) so nothing is subtracted.

| pool / thread | count | source |
|---|---|---|
| tokio multi-thread rt `tokio-rt` | 8 workers (tokio default = visible CPUs), keep-alive 15 s | runtime.rs:73-79,41; cli runner `try_default_runtime` |
| cpu_pool (`cpu-NN`) | 8 | runtime.rs:990 |
| global rayon pool (`rayon-NN`, implicit par_iter) | = cpu_pool = 8 | node/builder/src/launch/common.rs:238-245 |
| rpc pool `rpc-NN` | 8 | runtime.rs:996 |
| storage I/O pool `storage-NN` (persistence/save_blocks) | 16 (DEFAULT_STORAGE_POOL_THREADS) | runtime.rs:47,1002-1008 |
| **prewarm pool** `prewarm-NN` (engine tx prewarm AND builder prewarm) | **8** | runtime.rs:1031 |
| proof storage workers `proof-strg-NN` pool | **32** (cpu_pool×4) | runtime.rs:1014-1020 |
| proof account workers `proof-acct-NN` pool | **32** | runtime.rs:1022-1028 |
| bal-stream pool | 8 (unused: no BAL) | runtime.rs:1034 |
| state-trie overlay worker pool `state-ovly` | 4 | runtime.rs:51,1038-1042 |
| dedicated named OS threads (worker_map): `prewarm`, `prewarm-txs`, `sparse-trie` (priority raised, mod.rs:652), `tx-iterator`, `receipt-root`, `payload-convert`, `hash-post-state`, `serial-root`, `builder-prewarm`, `wait-exec-cache`, `wait-sparse-tri`, proof `broadcast` helpers | ~1 each, spawned per block | payload_validator.rs:35-45 table |
| commonware consensus workers | 3 | T consensus/src/args.rs:145 |

Proof workers **per block** (not whole pool): `proof_worker_count` (R state_root_strategy/mod.rs:483-520): tx_count ≤ 30 → pool/4; gas ≥ 100,000,000 → full pool; otherwise (and unknown) pool/2. Validation of an 11.9k-tx TIP-20 block (≈ 0.5-0.6 B gas at ~45-50 kgas/tx **[inferred]**) → **32 storage + 32 account workers**; builder (tx count/gas unknown at FCU, :1012-1018 `transaction_count: None`) → **16 + 16**. Each worker owns one MDBX RO tx + cursors for the whole block (proof_task/mod.rs:517-525, 575-583) and spawns on the proof pools via `broadcast` (:389-425). So ≈ 64 proof threads + 8 prewarm + 8 cpu + sparse-trie + executor on 8 cores: heavy oversubscription (taskset 0-7), all workers mostly blocked on page faults/idle-waiting.

## 5. State root pipeline (sparse trie task)

Files: R crates/engine/tree/src/tree/state_root_strategy/{mod.rs,sparse_trie.rs}; R crates/trie/parallel/src/{state_root_task.rs,proof_task/mod.rs}; R crates/trie/sparse/src/{state.rs,arena/}.

### 5.1 Data flow (overlaps with execution)
```
prewarm workers --StateAccessHint(MultiProofTargetsV2)--> hint stream ┐
executor (per tx) --state hook: StateUpdate------------> update hook  ├─> run_hashing_task (hash addr/slot keccak)
                                                                       v
                      SparseTrieCacheTask (thread "sparse-trie")  <-- ProofWorkerResult --  proof-strg / proof-acct workers
                      account trie on this thread; storage tries moved to rayon jobs   (MDBX RO txs, cursors + overlay)
```
* Execution hook: `executor.set_state_hook(...)` (builder: T lib.rs:435-438; validator: `take_execution_hook`, state_root_strategy/mod.rs:957-966). Each tx's state diff is streamed **per tx**, ends with `FinishedStateUpdates` when the hook is dropped (state_root_task.rs:25-37, 456-510).
* `SparseTrieCacheTask` (sparse_trie.rs:20-140 doc): hashing task forwards hashed updates + prefetch hints in receive order; leaf updates that hit a **blinded** node are parked, their paths become proof targets; `dispatch_pending_targets` chunks them (`chunk_size=5`; `dispatch_with_chunking` :1555-1580: chunk if >300 targets, or ≥ 2×chunk and ≥2 idle workers) and sends to `ProofWorkerHandle::dispatch` (proof_task/mod.rs:251-281): one storage job per account (per-address), one account job for all account targets. First batch starts when 64 updates queued (INITIAL_UPDATE_BATCH_SIZE, :1549; applied at :580-590) or when pending targets > chunk_size (:586).
* Storage tries: moved per address into rayon jobs (`spawn_storage_jobs`; work ≤ 16 units runs inline, INLINE_STORAGE_WORK_UNITS :1554); account trie stays on the sparse-trie thread.
* Proof computation: `provider.multiproof_v2` (R crates/storage/provider/src/providers/state/latest.rs:231-248 / overlay variant storage-overlay/src/multiproof_calculator.rs) walks `DatabaseTrieCursorFactory` + `DatabaseHashedCursorFactory` = **reads of PackedAccountsTrie / PackedStoragesTrie nodes (+ hashed leaf lookups) from MDBX through the overlay**.
* Finalize: after FinishedStateUpdates, drain; compute root + `TrieUpdates`; result sent via `state_root_tx`; the pending trie is handed back (`PendingSparseTrie`) and only published (`publish_sparse_trie` mod.rs:817-835) once the block root is accepted (valid), so a bad block never poisons the cache.
* Validation finish (`SparseTrieStateRootJob::finish`, mod.rs:1178-1250): `recv_timeout(4s)`; on timeout/err → spawn `serial-root` thread (`provider.state_root_with_updates(hashed_post_state)`, mod.rs:1096-1128) and race both (poll every 1 ms); wrong task root → serial result used. Builder: waits `handle.state_root()`, on Err falls back to sync root (T lib.rs:804-870).

### 5.2 Preserved sparse trie across blocks (share_sparse_trie_with_payload_builder)
* `overlay_manager.take_sparse_trie()` (mod.rs:932, 997) gives the previous block's trie (`PreservedSparseTrie`, anchored to a block hash; `into_trie_for(parent_hash)` succeeds only if it is for this parent, mod.rs:681-704). Else a new blind `ArenaParallelSparseTrie` is created (:660-676) → every path must be fetched from DB.
* Payload builder and engine validator share this slot: `prepare_payload_builder` (mod.rs:982-1022; requires `has_enough_parallelism()` = available_parallelism ≥ 5, config.rs:98-112; ok with 8) takes the trie when FCU-with-attributes arrives, the built block's root is published as the trie for the *next* parent (`with_on_payload_built` → `publish_sparse_trie`). Hence in steady state neither build nor validation of block N+1 starts from a blind trie.
* When the trie is reused, the proof factory is switched to `with_skip_overlay_for_reused_sparse_trie(anchor)` (mod.rs:712-717; storage-overlay/src/builder.rs:224-232, 724-740): the in-memory trie-update overlay is **skipped** because the preserved trie already contains those blocks' modifications; proofs read only the durable DB at the anchor — cheaper (no merging overlay) but means any re-fetch of a node comes from MDBX.
* Pruning (`trie.prune(prune_before_epoch)`, mod.rs:770-776; SparseStateTrie::prune trie/sparse/src/state.rs:495-525): epoch based: nodes last modified before `prune_before` collapse to hash stubs (arena compacted). `prune_before` = number of oldest in-memory (unpersisted) parent-chain block (`sparse_trie_prune_target` mod.rs:869-885) — i.e. nodes touched by the not-yet-persisted blocks are **kept** (the DB doesn't have them); unmodified-but-revealed nodes have epoch 0 and are dropped. Pruning is requested only after a persistence cycle finishes (`set_pending_sparse_trie_prune` tree/mod.rs:2364; flag read via `take_sparse_trie_prune_blocks` tree/mod.rs:162-175). So with persistence_threshold 25 and 10 masked blocks the trie grows ~tens of blocks of modified nodes between prunes. `sparse_trie_prune_depth=4` (config.rs:53) is no longer consulted by this code path (only builder/test hooks); the old "depth 4 → 16^4 paths" comment is outdated. `--engine.disable-sparse-trie-cache-pruning` would disable (mod.rs:594-600).

## 6. Why Rust reads only ~0.47 KB/tx cold (≈ 5.6 MB per 11.9k-tx block ≈ 1.4k × 4 KiB pages) [inferred, with code backing]

**What a TIP-20 transfer touches** (expiring-nonce AA tx, fee token = transfer token pathUSD-like, 1,000 funded senders/recipients):
* Tx level — nonce precompile (T crates/precompiles/src/nonce/mod.rs:123-170): `expiring_nonce_seen[hash]` read (absent; *new random key every tx*), `ring_ptr` read/write, `ring[idx]` read/write (sequential idx), `seen[old_hash]` read+zero-write once the ring has wrapped (capacity 3,000,000 at T11+: nonce/mod.rs:186-192 — at 34 k tx/s the ring wraps after ~88 s), `seen[new]` write. Fee manager (tip_fee_manager/mod.rs:68, 158-285): `validator_tokens[beneficiary]`, TIP-403 sender auth, fee debit `balance[payer]`/credit `balance[FeeManager]`, post-tx refund, `collected_fees[validator][token]` RMW (+ `two_hop_intermediate` transient).
* Transfer (tip20/mod.rs:865-880, 1189-1213, 1332-1370; rewards.rs:274-306): `paused`, `transfer_policy_id` + TIP-403 policy slots, keychain spending-limit read, T6+ receive-policy lookup for `to`, `update_rewards(from)`/`update_rewards(to)` (per-user reward info slots, global reward-per-token/opted-in supply), `balances[from]`, `balances[to]`, events (no state).
* Rough count **[estimate]**: ~8-10 *shared* hot slots (same keys every tx: paused, policy id, opted-in supply, reward globals, ring_ptr, validator_tokens, collected_fees, FeeManager balance, …), ~4-6 *per-account* slots (balance/reward info of from and to, spread over only 1,000 accounts ⇒ ≤ ~6 k distinct keys in the whole run), 2-3 *per-tx-unique* slots (`seen[hash]` absent read+write, `ring[idx]`, `seen[old_hash]`), and ~6-8 distinct *accounts* (sender EOA, token precompile, FeeManager, nonce precompile, TIP403 registry, keychain, beneficiary) + 1-2 code hashes. Total ≈ 15-25 slot reads/tx.

**Which tier serves them (mechanism → file:line):**
1. *evm2 per-block cache*: repeated reads of the same shared slot within the block (11.9k txs × ~10 shared slots) are served in-process; only first access per block leaves the evm layer (payload_validator.rs:658-668).
2. *Execution cache, cross-block* (§2): after block 1, the ~6 k account-specific slots, 1 k account infos, shared slots and 1-2 bytecodes (≈ 100's of KB) are resident in a 16.7 M-slot / 1 M-account table; at the end of each block `insert_state` writes the post-state back (cached_state.rs:1133-1210, prewarm.rs save_cache) so the next block (or the builder, via shared cache, lib.rs:306-316) never goes to disk for them. Absent-key reads are cached too (zero value). The 10 GiB bloat is irrelevant: it is not touched by these keys and the cache is keyed by slot, not page.
3. *In-memory blocks (ExecutionOverlay)*: reads of slots written in the last ≤ 25 unpersisted blocks (balances just credited/debited) are answered from RAM before MDBX (provider.rs:496-528, 901-935; builder.rs:61-100); that includes the ring/seen writes of recent blocks and `collected_fees`.
4. *Prewarm* turns the remaining misses into parallel, off-critical-path first touches and pre-sends proof hints (prewarm.rs:300-345) — it doesn't reduce bytes read, only latency.
5. *Preserved sparse trie* (§5.2): trie nodes for the hot paths (1 k accounts' leaves, token's storage subtrie for those slots, nonce-precompile's storage trie upper levels, FeeManager) are modified every block → epoch ≥ oldest unpersisted block → **never pruned** between persistence cycles and never re-read from PackedAccountsTrie/PackedStoragesTrie; `skip_overlay` removes overlay merge costs (builder.rs:724-740).
6. *MDBX page cache*: what's left is cold misses on first touch (page cache dropped before run) and, **per tx**, the random-key work around `seen[hash]`: a fresh random hashed slot needs (a) a dup-cursor seek in HashedStorages for the nonce-precompile's hashed address (read absent → cache miss by definition, provider.rs:941-966) and (b) a proof/blinded-node reveal for the leaf path in that account's storage trie (PackedStoragesTrie), plus after wrap `seen[old_hash]` (the key was written ~88 s ago; it is likely still in the execution cache/overlay if within 16.7 M-slot capacity and unpersisted, else a disk read). Neighbouring random keys inside one 11.9k-tx block share upper B-tree/trie pages, so ~1.4 k 4 KiB pages/block (~0.12 page/tx ≈ 0.47 KB/tx) is plausible if most page touches of the dup-sorted nonce subtree are resident after the first few blocks. This amortised-page explanation is **[inferred]**: I did not measure which tables the 0.47 KB/tx comes from; I'd confirm with the engine metrics `CachedStateMetrics` (hit/miss for account/storage/code, cached_state.rs:409-455) and sparse-trie proof/target counters, or iostat/blktrace per table region.
7. What would *not* be served from memory: the very first block(s) (cold cache, blind trie: each of 1 k accounts + ~6 k slot keys + trie paths ⇒ order 10-50 MB one-time) — consistent with the cold-start portion of the 0.47 KB/tx average if the run is short.

## 7. Practical implications for a competing node (Zig/OxCaml/etc.)
* Rust's read path never does per-tx DB reads for steady-state hot keys: it relies on (a) a post-state-updating cross-block KV cache, (b) in-memory unpersisted-block overlay (25-block window) and (c) a preserved, epoch-pruned sparse trie shared between builder and validator. Missing any of the three makes reads per tx scale with distinct keys (~15-25) instead of ~1-3 random ones.
* The only inherently cold, per-tx-unique keys are the expiring-nonce `seen[hash]` entries (new random key + ring slot, capacity 3 M); minimise page footprint of that subtree (e.g. keep it in RAM, batch-sort lookups by hashed key).
* CPU: validation runs 8-way prewarm (same pool as builder prewarm) + up to 32+32 proof workers + 1 sparse-trie thread on 8 cores; state root is overlapped (updates streamed per tx; hints from prewarm), final root wait = remaining proofs only; timeout 4 s then serial root.

---

# C. Txpool intake, RPC, payload builder, consensus handoff (helper notes)

Paths: `T/` = ~/swarm/reth/tempo, `R/` = ~/swarm/reth/reth. Line numbers are from these checkouts. "Inference" marks anything not directly read from code.

## 0. Effective configuration for this benchmark

| Knob | Value | Source |
|---|---|---|
| validation workers | **9** = `additional_validation_tasks` 8 + 1 critical "transaction-validation-service"; job channel capacity **18** (=2×9) | `T/bin/tempo/src/defaults.rs:193`; `T/crates/node/src/node.rs:1020`; `R/crates/transaction-pool/src/validate/task.rs:205-225` |
| `--txpool.max-batch-size` | 200000 (tempo default 50000, reth default 1) | `defaults.rs:196`; `R/crates/node/core/src/args/txpool.rs:287,416-417`; consumed at `R/crates/node/builder/src/rpc.rs:1179` |
| pool limits | pending/basefee/queued count 200000 (tempo default 50000), size caps 200 MB each, `max_account_slots` 150000 (tempo default 64) | `defaults.rs:176-199`; slots feed `AA2dPoolConfig.max_txs_per_authority` at `T/crates/node/src/node.rs:827-833` |
| `--txpool.max-pending-txns`/`max-new-txns` 200000 | only listener buffer sizes (pending / new-tx event channels), not admission limits | `txpool.rs:386-390` |
| `--rpc.max-connections` | 10000 (reth default 500) | `R/crates/node/core/src/args/rpc_server.rs:49,630`; applied `R/crates/rpc/rpc-builder/src/config.rs:185,196` |
| `--rpc-cache.max-cached-tx-hashes` | 3,000,000 (default 100k) — LRU tx-hash→(block,idx) index of the *RPC block cache*, only for tx-by-hash lookups; not on the send/validate path | `R/crates/node/core/src/args/rpc_state_cache.rs:84-87`; `R/crates/rpc/rpc-eth-types/src/cache/mod.rs:141,356,432` |
| `--builder.disable-prewarming=false` | **prewarming ENABLED** (flag default is `true` = disabled; `enable_prewarming = !builder_disable_prewarming`) | `T/crates/node/src/node.rs:118-129,200` (and 1134); `--builder.enable-prewarming` is a no-op legacy flag (:128-129) |
| `--builder.parallel` | not passed → default false (sequential prewarm, not replay) | `node.rs:131-132,200-203` |
| payload job | interval 100 ms, deadline 4 s, max_payload_tasks 1 | `defaults.rs:169-176` (max tasks at :172) |
| engine | share execution cache ✔ (flag passed; default also true), share sparse trie ✔, suppress persistence during build ✔, persistence_threshold 25, masking 10 | `defaults.rs:201-221`; `T/bin/tempo/src/lib.rs:113,286-292` |
| CPUs seen by process | taskset 0-7 → `available_parallelism()` = 8 (Linux honours affinity) | `R/crates/tasks/src/runtime.rs:220` |

Thread pools derived from 8 CPUs (`R/crates/tasks/src/runtime.rs`): tokio workers 8 (None → tokio default, :62-77); rayon cpu pool 8 (:996-1010 region), rpc rayon pool 8, **prewarming pool 8** (:1030-1031, name "prewarm"), proof storage pool 8×4 = **32**, proof account pool **32** (:1021-1028), storage-io pool 16 (`DEFAULT_STORAGE_POOL_THREADS`, :47), blocking-task limit 512 (:54). Consensus (commonware) runs in its *own* tokio runtime with 3 workers (`--consensus.worker-threads` default 3, `T/crates/consensus/src/args.rs:145-146`; runtime built `T/bin/tempo/src/lib.rs:402-414`). All of this shares the same 8 pinned cores.

## 1. RPC admission path (eth_sendRawTransaction)

1. **Server**: jsonrpsee `ServerBuilder` (HTTP+WS merged) on the reth tokio runtime; `max_connections(rpc_max_connections)` per server at `R/crates/rpc/rpc-builder/src/config.rs:185,196`; builder at `R/crates/rpc/rpc-builder/src/lib.rs:1476`. Each request is a tokio task on the 8-worker runtime. `--http.api all` just registers all modules. Tempo wraps EthApi in `TempoEthApi` (`T/crates/node/src/rpc/mod.rs:481-500`) which forwards `send_pool_transaction` to the inner reth EthApi.
2. **Decode + signature recovery, on the RPC task** (before the pool): `EthTransactions::send_raw_transaction` → `recover_raw_pool_transaction` (`R/crates/rpc/rpc-eth-api/src/helpers/transaction.rs:84-109`). For Tempo, `TempoPooledTransaction::recover_raw_transaction` (`T/crates/transaction-pool/src/transaction.rs:960-985`) does `decode_2718_exact`, then for AA txs `recover_signer_with_expiring_nonce_hash()` (verifies the AA signature — secp256k1/P256/WebAuthn — and precomputes the expiring-nonce hash); otherwise ECDSA `recover_signer`. Origin is hard-coded `TransactionOrigin::Local` (:90-93). Sender-recovery cache (`--engine.sender-recovery-cache`, default on, `engine.rs:275`) is consulted only if the pool tx type implements the cached variant; Tempo only overrides the uncached `recover_raw_transaction`.
3. **Raw-tx broadcast** (`broadcast_raw_transaction`, no subscribers → noop), then `self.inner.add_pool_transaction` (`R/crates/rpc/rpc/src/eth/helpers/transaction.rs:~85-113`).
4. **tx-batcher** (`R/crates/rpc/rpc/src/eth/core.rs:296-299`, critical task "tx-batcher"): `add_pool_transaction` (core.rs:474-488) pushes a `BatchTxRequest` on an **unbounded** mpsc channel and awaits a oneshot. `BatchTxProcessor::poll` (`R/crates/transaction-pool/src/batcher.rs:117-135`) does `poll_recv_many(buf, max_batch_size=200000)` — i.e. it drains *everything currently queued* (adaptive batch, up to 200k), then **`tokio::spawn`s one task per drained batch** and immediately loops. Batch of 1 → `pool.add_transaction`; same-origin batch → `pool.add_transactions`; mixed → `add_transactions_with_origins` (batcher.rs:~57-95). RPC txs are all Local so batches take the same-origin path. So batch size is load-dependent (1…200k); there is no timer, no fixed batch window.
5. Tempo's pool overrides `add_transaction(s)` to funnel into `add_transactions_with_origins` (`T/crates/transaction-pool/src/tempo_pool.rs:801-935`).

## 2. Pool intake and validation concurrency

### 2.1 Structure of Tempo's pool (`tempo_pool.rs:67-106`)
- `TempoTransactionPool` = a reth `Pool` that **never stores txs** (only runs validation, block info, listeners/events) + `aa_2d_pool: Arc<parking_lot::RwLock<AA2dPool>>` that stores **all** txs: protocol-nonce, 2D-nonce **and expiring-nonce** (`tempo_pool.rs:73-80`; built `node.rs:787-865`, "The Reth pool only validates and notifies").
- Validator chain: `TransactionValidationTaskExecutor` (reth) wrapping `TempoTransactionValidator` wrapping reth `EthTransactionValidator` (built with `.disable_balance_check()`, `.no_eip4844()`, custom tx type AA; `node.rs:~808-815`). `ctx.pool_config()` and `with_additional_tasks(additional_validation_tasks)` at `node.rs:1005-1043`.
- Maintenance: reth's `spawn_maintenance_tasks` + a dedicated OS thread "tempo-txpool-maintenance" running `maintain_tempo_pool` (`node.rs:1030-1038`; `T/crates/transaction-pool/src/maintain.rs:576+`).

### 2.2 Validation worker pool (reth)
- `TransactionValidationTaskExecutor::spawn` (`R/crates/transaction-pool/src/validate/task.rs:205-225`): channel capacity `(additional+1)*2` = **18** (:209); spawns 8 `spawn_blocking_task` workers + 1 `spawn_critical_blocking_task` (:211-221). Workers share one `Arc<tokio::Mutex<ReceiverStream>>`; each does `lock().await.next().await`, **releases the lock**, then runs the job (:60-66). A job is a boxed future; the Tempo `validate_each` inside it is fully synchronous, so each worker occupies one *blocking-pool* thread for the duration of a job.
- **Unit of parallelism = one job = one whole batch.** `add_transactions_with_origins` sends exactly one job per admission call (`tempo_pool.rs:866-879`: `validator.validate_each(pending, …)` inside `to_validation_task.send(job)`). A 5,000-tx batch from the batcher is validated *serially* on one worker; parallelism comes only from several batches being in flight (≤9 running, ≤18 queued; `ValidationJobSender::send` blocks the sender at capacity → backpressure to the batcher task, `task.rs:~79-91`). Inference: because `poll_recv_many` drains greedily and spawns immediately, batches fragment into many small ones under load and fill all 9 workers; at low load it is 1-tx jobs.
- All 9 workers run on blocking threads that float over the same 8 pinned cores as tokio/rayon/proof pools/consensus (no dedicated cores).

### 2.3 What `validate_each` does per tx (`T/crates/transaction-pool/src/validator.rs:372-433, 481-800`)
Per call (≙ per batch, re-done whenever the admission epoch advances):
1. `admission_epoch.read_recursive()` (parking_lot RwLock<u64>, :383), then `latest_state_provider_and_cache()` (:435-441): `chain_info().best_hash` → `client.state_by_block_hash(tip)` — a **fresh provider per call**, an `OverlayStateProvider` over the canonical in-memory blocks + a DB read transaction (`R/crates/storage/provider/src/providers/blockchain_provider.rs:844-858,156-165`; lookups: overlay map first, DB fallback `R/crates/storage/storage-overlay/src/provider.rs:496-543`). It does **not** use the engine's `SavedCache` execution cache.
2. **Own cache**: `StateCache` = three `DashMap`s (accounts, storage, bytecode) anchored to one tip hash, caps **2^17 accounts, 2^18 storage slots, 2^12 contracts**, then misses fall through uncached (`T/crates/transaction-pool/src/state_cache.rs:27-45`). Shared across all concurrent validation workers. It is **replaced with an empty cache on every new head block** (`validator.rs:865-880`), so each block starts cold.
3. One throwaway Tempo EVM (`evm_with_env`, nonce check & base-fee check disabled, `skip_valid_after_check`, `skip_liquidity_check`) per state/epoch, reused for the whole batch (:399-418).
4. Per tx (`validate_one_with_evm`, :481-760), in order: system-tx reject; fee-cap ≥ `TEMPO_T7_BASE_FEE_FLOOR`; encoded size ≤ max_tx_input_bytes; AA authorization-list/field limits; address filter; pool time bounds (`valid_before` buffer, `valid_after` ≤ 120 s); then **`evm.validate_tx`** (:568) = Tempo handler pipeline: intrinsic gas, fee-payer/**fee-token resolution** (user/validator token pref, TIP-20 paused check, **fee-token balance of payer** via TIP-20 balance slot), TIP-403 policy transfer authorization for the fee, nonce check (protocol / 2D / **expiring**), keychain authorization. Reads here: sender account (+code hash), fee-token storage slots (balance, paused, policy), FeeManager/validator-token config, TIP-403 policy slots — all through the `StateCache`.
   - **Expiring nonce** (the benchmark's tx type, nonce_key = `TEMPO_EXPIRING_NONCE_KEY`): `apply_nonce` (`T/crates/evm/src/handler.rs:1116-1240`) → `check_and_mark_expiring_nonce` (`T/crates/precompiles/src/nonce/mod.rs:123-171`): checks `valid_before` window (≤30 s pre-T11, ≤300 s from T11; ring capacity 300k → 3M at T11, :186-193), reads `expiring_nonce_seen[hash]` (**unique cold slot per tx → guaranteed cache miss** → overlay/DB lookup of an almost-always absent slot), `ring_ptr`, `ring[ptr]` and `seen[old_hash]`. In the pool path no `expiring_nonce_idx` is set, and writes are discarded, so ring_ptr/ring[ptr]/seen[old] are the *same* slots for every pool tx (cached after first). At **execution** (builder/validator), `expiring_nonce_idx` is set (prewarming.rs:105-112) so `ring[(ptr+idx)]` is a *different* slot per tx → additional per-tx cold reads (and `seen[old_hash]`), plus 3 SSTORE-reset writes (13,000 gas total, handler.rs:65-91).
   - Fee AMM: `AmmLiquidityCache::has_enough_liquidity` (:635; `amm.rs:60+`) — in-memory RwLock cache of (user_token, validator_token) pool reserves; short-circuits `true` when the fee token is itself a recent validator token (amm.rs:81-83). Not a state read in the common case.
5. Inner reth `validate_one_with_state_provider` (:686-700; `R/crates/transaction-pool/src/validate/eth.rs:441-452, 662-735`): `validate_stateless` (type, size, gas limits, chain id, fee/priority-fee, tx-gas cap) then `validate_stateful`: `basic_account(sender)` (from the EVM overlay/cache, via `CachedAccountInfoReader`, validator.rs:~690), bytecode check (EIP-3607/7702), nonce ≥ state nonce, balance check *disabled*, additional hooks, `recover_authorities` (EIP-7702 only). Returns `Valid{balance, state_nonce, …}`.
6. Post-processing: configurable-account/T14 exemption, authority recovery for AA authorization lists, 2D nonce lookup via `NonceManager::get_nonce` (skipped for expiring), then caches precomputed slots (`fee_balance_slot`, `expiring_nonce_slot`, `nonce_key_slot`) and **`precalculate_keccak_slots`** to warm the global keccak cache for the builder (validator.rs:~780-800).

Net per-tx disk-sensitive reads in validation (cold, per block cache): sender account, fee-token balance slot for the sender (1000 accounts → cached after first touch each block), and the unique `seen[hash]` slot. Everything else is shared/hot.

### 2.4 Admission, locks and epochs (`tempo_pool.rs:801-935`)
- After each tx is validated, the outcome streams over an unbounded channel back to the *calling task* (batcher task), which inserts it **immediately and serially**: `admission_epoch.read()` (parking_lot) then `add_validated_transaction` (:603-700) which takes **`aa_2d_pool.write()`** (:634) once per tx, runs `AA2dPool::add_transaction` (`tt_2d_pool.rs:233-246` → `add_expiring_nonce_transaction` for expiring txs; BTreeSet eviction-order insert) and `discard()` (tt_2d_pool.rs:1285-1321; evicts lowest priority once pending count > 200000), then fires pending/event notifications (`on_new_pending_transaction`, `notify_event_listeners`, :655-665). So **pool insertion is a single global write lock, one tx at a time**, no matter how many validation workers exist.
- Admission epoch: `RwLock<u64>` bumped (write lock) by `on_new_head_block` (validator.rs:878-880) and twice per canonical commit by the maintenance task (`maintain.rs:~625-668`, `tempo_pool.rs:120-127`). A tx validated under an older epoch that reaches insertion is **re-queued for revalidation** (`StateChangedDuringValidation`, up to `ADMISSION_ATTEMPTS = 10`, `tempo_pool.rs:56,888-912`); `validate_each` also reopens state and the cache mid-batch when the epoch changes (validator.rs:424-426). At ~3 blocks/s with batches in flight, each block commit invalidates in-flight work (cost shows up as `revalidated` metric).
- Per-block maintenance (`maintain.rs:576-700`): `AA2dPool::on_state_updates` under `aa_2d_pool.write()` (tempo_pool.rs:163; tt_2d_pool.rs:1543-1603) removes included expiring-nonce txs via the `slot_to_nonce_entry` index from the block's state diff (no DB reads); removed txs are dropped at end of iteration.

## 3. Pool → payload builder

- `TempoPayloadBuilder::try_build` calls `pool.best_transactions_for_block(attrs, ts)` (`T/crates/payload/builder/src/lib.rs:211-218`; `tempo_pool.rs:141-153`) = `aa_2d_pool.read().best_transactions_with_base_fee(basefee)` (tempo_pool.rs:1025-1033) filtered by `is_includable_at(timestamp)`.
- **Snapshot cost (important)**: `best_transactions_with_base_fee` (`tt_2d_pool.rs:808-827`) holds the pool *read* lock and **clones `by_id` (BTreeMap of all regular 2D txs) and, when `base_fee == self.base_fee`, clones `expiring_nonce_eviction_order` (BTreeSet<key+Arc<tx>>, one entry per pending expiring tx, up to 200k)**; if basefee differs it rebuilds it from `expiring_nonce_txs.values()` (O(N) with priority recomputation). It also snapshots `independent_transactions`. For this workload (all expiring-nonce txs) that is an O(pending) BTreeSet clone per build, during which the write lock is blocked → pool insertions (and RPC batch tasks) stall for its duration. Inference: with a 100–200k backlog this is several ms to tens of ms per block; verify with the `pool_fetch_duration_seconds` metric (lib.rs:492-494).
- Iterator: `BestAA2dTransactions` (tt_2d_pool.rs:2354-2560) pops the highest-priority of {regular independent, expiring set back}; `can_pay_base_fee` filters; it also subscribes to a `broadcast::channel(200)` (tt_2d_pool.rs:145,823) so txs admitted during the build join the iterator (drains ≤ MAX_NEW_TRANSACTIONS_PER_BATCH per `next`; `Lagged` notifications are simply lost — 200 capacity vs thousands of tx/s admitted).
- Wrapped in `StateAwareBestTransactions` (tracks fee-token balance changes from executed results to skip txs whose payer can no longer pay) and, with prewarming, `BestTransactionsPrewarming` (lib.rs:474-491).

## 4. Tempo payload builder (T/crates/payload/builder/src/lib.rs)

### 4.1 Job lifecycle (reth `BasicPayloadJob`, `R/crates/payload/basic/src/lib.rs`)
- Engine FCU with attributes → `process_payload_attributes` (`R/crates/engine/tree/src/tree/mod.rs:3577-3605`) → `payload_builder_resources(parent)` (execution cache + sparse-trie state-root handle + leases, `R/crates/engine/tree/src/tree/payload_validator.rs:1922-1946`) → `BuildNewPayload` to the payload builder service.
- Job: `tokio::interval(100ms)` ticks spawn a build (`lib.rs:~196,478-530`), each on a **blocking thread named PAYLOAD_BUILDER_THREAD_NAME** guarded by a **1-permit semaphore** (`max_payload_tasks=1`; `PayloadTaskGuard` :~281-283; `spawn_build_job` :413-460). Deadline = `deadline(4 s) + min(duration_until(timestamp), 3×deadline)` (:~105-122).
- **Tempo returns `BuildOutcome::Freeze`** (`T/…/lib.rs:1130`) after the first successful build, so the job builds **once per payload id** (`basic/src/lib.rs:494-497,518-520`: frozen ⇒ no more interval ticks). The 100 ms interval therefore only matters for retry after a failed/aborted attempt; the first tick fires immediately. Pacing is by the proposal budget instead (below).
- `--engine.share-sparse-trie-with-payload-builder` requires `max_payload_tasks == 1` (`T/bin/tempo/src/lib.rs:286-292`) — satisfied.

### 4.2 Build loop (`build_payload`, lib.rs:261-1131)
1. State: `provider.state_by_block_hash(parent)` (:306) wrapped in `CachedStateProvider` over the **engine's shared `SavedCache`** (`execution_cache`, :308-318; present because share-execution-cache is on and `payload_processor.cache_for(parent_hash)` matched the parent, payload_validator.rs:1929-1933). Reads hit/populate the same `ExecutionCache` the engine uses for newPayload execution.
2. Executor created (JIT support on, :429-431); **state hook** installed from `state_root_handle.take_state_hook()` (:435-438) so every executed tx streams its state diff into the engine's **sparse-trie state-root task** (proofs by 16+16 workers of the 32+32 proof pools: "half of each proof pool" for unknown tx count, `state_root_strategy/mod.rs:496-513,563-575`).
3. `builder-roots-task` (:448, 1133-1188): a blocking thread receiving `(tx, receipt)` over a crossbeam channel computing tx/receipt trie roots, bloom, and the 2718 encodings incrementally during execution.
4. **Prewarming** (`enable_prewarming = true`, `enable_parallel = false`): `PayloadTransactions::Prewarming(StateAwareBestTransactions(BestTransactionsPrewarming))` (lib.rs:474-485). `BestTransactionsPrewarming` (`prewarming.rs:39-166`) spawns "builder-prewarm" coordinator that pulls from the best-tx iterator, **forwards each tx immediately** to the builder in sequential mode (:117-121) and concurrently runs it on the **8-thread prewarm pool** (`WorkerStatefulPool`, one `TempoEvm` per worker, nonce+balance checks disabled, `prewarming.rs:168-250,~405-420`) against `CachedStateProvider::new_prewarm(...)` on the *shared execution cache* — so prewarm threads execute txs ahead (initial 2× threads = 16 txs lookahead, then one more per completed job, :134-139) purely to load state (accounts, fee-token slots, expiring-nonce ring/seen slots) into the cache; their results are discarded (`parallel == false` → returns None, :210-213). The builder thread then re-executes sequentially, hitting warm cache. This overlaps disk reads with execution. (Parallel/replay mode, `--builder.parallel`, is off.)
5. **Loop** (:509-745): each iteration checks the pacing plan (`payload_build_budget` from consensus; `plan.exhausted` ⇒ `BlockBuildStopReason::BuildBudget`, :506-542); takes `best_txs.next()`; if pool is momentarily empty and budget present, **sleeps 1 ms** and retries (:544-549); gas-limit / general-lane / Osaka RLP-size (`MAX_RLP_BLOCK_SIZE`) checks; executes `execute_transaction_without_commit` + commit (:656-663) after `invalidate_expiring_nonce_cache()`; handles nonce-too-low / ExpiringNonceReplay (skipped, not invalidated) / invalid (mark lane invalid); sends tx+receipt to roots task (:743).
6. **Pacing** (inference for the observed ~11.9k tx/block): consensus passes `build_budget = return_budget − elapsed` (`T/crates/consensus/src/consensus/application/impl.rs:183-210`); `DEFAULT_TARGET_BLOCK_TIME` = **550 ms**, network budget 50 ms (`T/crates/payload/types/src/estimator/config.rs:7-9`; `--consensus.target-block-time`, args.rs:195). The estimator (`build_time_multiplier` default 1.15, range 1.0–1.7, `estimator/mod.rs:234-241`; 75th-percentile reserve) stops the tx fill early to leave room for `builder_finish` + validator replay. So block size is bounded by time budget, not by the 1e12 gas limit (`--builder.gaslimit`, node.rs:~1088-1096; `calculate_block_gas_limit` moves the limit toward target gradually). Check `block_build_stop_reason` metric to confirm.
7. **Finish** (:786-1000): drop `roots_tx` → `executor.finish()`; take `hashed_state` precomputed by the state-root task if available, else `hashed_post_state(execution_state)` (:804-812). **The builder does not compute the state root itself**: `handle.state_root()` blocks on the engine-owned sparse-trie task (`await_state_root`, :824-853); only on error it falls back to a synchronous `state_root_with_updates` (:861-865). `skip_state_root` comes from tree config (not set here). Block assembled via `assemble_block` with roots from the roots task (:879-894). Metrics `sparse_trie_state_root_wait_duration_seconds`, `builder_finish_duration_seconds`.
8. **Output**: `TempoBuiltPayload` carrying a `BuiltPayloadExecutedBlock { recovered_block, execution_output (receipts + BundleState), hashed_state, trie_updates }` (:1099-1130), plus an encoder with a pre-populated encoded-block cache so consensus doesn't re-encode (:1100-1108,1124).
9. After the build, `on_payload_built(block_hash, state_root)` → `publish_sparse_trie` (`basic/src/lib.rs:~437-452`; `state_root_strategy/mod.rs:817-834`) stores the completed sparse trie in the overlay manager so the **next** block's state-root task starts from it (preserved trie) without re-walking from the DB.

### 4.3 Sparse-trie / cache sharing preconditions
`prepare_payload_builder` (`state_root_strategy/mod.rs:982-1018`) returns a handle only if `share_sparse_trie_with_payload_builder` ✔, `!skip_state_root` ✔ and `has_enough_parallelism` (≥5 CPUs by `available_parallelism`, `R/crates/engine/primitives/src/config.rs:106-113`; 8 pinned cores → ✔). It takes the preserved sparse trie from the previous block (`take_sparse_trie`), so the builder and engine validation are serialized on that trie ("wait-sparse-tri" lock; tree/mod.rs:1798-1800). The execution cache is exclusive-ish too: `wait_for_caches` waits for both (payload_validator.rs:1953-1980).
Engine-side txpool prewarming (`--engine.txpool-prewarming`) defaults false (`R/crates/node/core/src/args/engine.rs:274,393`) and is not enabled by Tempo.

## 5. Consensus → engine handoff (single validator, `--consensus.verification-mode deferred`)

- `VerificationMode::Deferred` = "complete application verification at finalize-vote time instead of before notarize" (`T/crates/consensus/src/args.rs:30-40,150-160`; `is_deferred_at` :42-51 picks the deferred marshal wrapper, `application/mod.rs:132-140`). It only changes *when* a proposal's `verify` runs, never whether the proposer runs it.
- **Proposer path**: `Inner::build` (`application/impl.rs:105-250`) → executor `build_proposal` → actor `execute_build` (`T/crates/consensus/src/executor/actor.rs:2455-2540`): fetch+`deliver_block(parent)` via **`engine.new_payload`** (:2596-2612) — for the proposer's own parent this is answered AlreadySeen/VALID cheaply — then **`fork_choice_updated(state, attributes)`** (`executor/mod.rs:247-275`) which starts the payload job; `run_payload_job` (actor.rs:2690-2735) calls `payload_builder_handle.resolve_kind(id, PayloadKind::WaitForPending)` (executor/mod.rs:~279-286) and hands the `TempoBuiltPayload` to consensus.
- **The built block is inserted directly, not re-executed**: on resolve the reth `PayloadBuilderService` broadcasts `Events::BuiltPayload` (`R/crates/payload/builder/src/service.rs:354-357`); the node launcher's loop subscribes (`R/crates/node/builder/src/launch/engine.rs:337-343`) and for `payload.executed_block()` sends **`EngineApiRequest::InsertExecutedBlock`** (engine.rs:417-421). The tree handler (`R/crates/engine/tree/src/tree/mod.rs:1605-1646`) skips outdated/already-known blocks, calls `payload_validator.on_inserted_executed_block` (`payload_validator.rs:1853-1868`: updates the shared execution cache with the block's BundleState via `payload_processor.on_inserted_executed_block`, `payload_processor/mod.rs:533-573`; builds the deferred trie data from the builder's `hashed_state` + `trie_updates`), inserts into `tree_state`, sets it as pending block. No EVM re-execution, no second state-root computation.
- **Proposer never verifies its own proposal** (actor.rs:236-243 comment: "the proposer is never asked to verify its own proposal"); the actor retains the built block body (`run_payload_job` returns it) to serve as parent for the next build. If a `newPayload` for the same hash arrives, `insert_block` returns `AlreadySeen` after `contains_hash` (`tree/mod.rs:3187-3192`) — cheap. **Race**: `InsertExecutedBlock` (launcher select-arm, fed by the service event at resolve time) and the executor's later `new_payload(parent)` travel on different channels with no ordering guarantee; if `new_payload` were ever handled first the block would be fully re-executed with a state-root task (and the later `InsertExecutedBlock` is dropped as "already known", mod.rs:1612-1616). Inference: the resolve→broadcast happens-before consensus even receives the payload, so in steady state InsertExecutedBlock wins; check the engine metric `inserted_already_executed_blocks` vs `newPayload` validation durations.
- **Forkchoice / finalization**: batched — a FCU is issued after `DELIVERIES_PER_FORKCHOICE_UPDATE = 8` finalized deliveries or on heartbeat (actor.rs:142,1219-1221,1747-1770; builds always carry a FCU with attributes). Finalized blocks are `new_payload`-delivered (`execute_finalization`, actor.rs:~2575) → AlreadySeen for locally built ones. Persistence is triggered from the engine as `persistence_threshold=25` blocks accumulate; `suppress_persistence_during_build` defers MDBX/static-file writes while a build job is active, so the DB write burst lands in the gap between builds.

## 6. Summary of serialization points / concurrency for the benchmark

| Stage | Concurrency | Lock / constraint |
|---|---|---|
| HTTP accept + JSON parse + decode + sig recovery (+ expiring-nonce hash) | 8 tokio workers, up to 10000 conns | none shared (RPC task) |
| tx-batcher drain | 1 task, spawns 1 tokio task per drained batch (≤200k) | unbounded mpsc |
| validation | 9 blocking workers, 1 batch per worker, serial inside a batch | job channel cap 18; tip-scoped DashMap cache (caps 131k acct/262k slot); cache reset every block |
| insertion into pool | effectively serial (one `aa_2d_pool.write()` per tx) | parking_lot RwLock on AA2dPool; admission_epoch RwLock |
| per-block maintenance | 1 OS thread | `aa_2d_pool.write()` + epoch bumps → in-flight validations revalidated (≤10 attempts) |
| payload build | 1 builder thread (max_payload_tasks=1) + roots thread + 8 prewarm workers + sparse-trie task (16+16 proof workers) | pool read lock during snapshot (O(pending) BTreeSet clone); shared SavedCache; sparse trie lock vs engine validation |
| block handoff | InsertExecutedBlock (no re-exec) | engine thread |


Metrics to check: admission `batch_size`/`validation_duration_seconds`/`revalidated`; `pool_fetch_duration_seconds`; `block_build_stop_reason`; `normal_transaction_fill_idle_duration` (1 ms sleeps = intake-limited); `sparse_trie_state_root_wait_duration_seconds`; engine `inserted_already_executed_blocks`.

