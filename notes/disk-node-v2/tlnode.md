# tlnode: tempolang's disk node today, and what tl0 can express (constraints for the redesign)

Source: ~/tempolang at main 21725555 (read only; my clone for running things: ~/swarm/tlnode/tl).
Paths are under `src-tl/` unless they start with `docs/`, `scripts/` or `tests/`. Line numbers are at 21725555.

---

## 0. Summary

The disk node (`STATE_FILES=disk`) is the in-memory validator with `store/state.tl`'s record tables turned into a
never-evicting cache (`st_pmode=1`, `st_fetch=1`) whose misses go to `node/state_disk.tl` -> `store/eng.tl` (API v0)
-> `store/kv.tl` (ONE copy-on-write B+tree of 4 KiB pages holding tables 1-9, the table id as the first key word;
mirrored WAL; double superblock) + `store/trie_db.tl` (reth-style BranchNodeCompact nodes stored with their own hash)
on `store/filedisk.tl` (one 4 KiB pread per missed page, pwrite, fdatasync; kernel page cache, no O_DIRECT by default;
a forked syncer process for fsync tails). Everything on the block path (RPC admission, selection, execution reads, the
root, a second root when the batch was dropped, kv batch apply, checkpoint page writes) runs on the validator's single
thread. tl0 has **no threads** (no CLONE_VM anywhere); parallelism is fork + MAP_SHARED (incl. memfd mapped MAP_FIXED
over arena ranges so pointers stay valid) + futex + pipes, with single-writer words on x86 TSO (no atomic intrinsics).
There is **no io_uring code** (only docs/STORAGE.md's design). eng_layers (unfinalized block layers) is linked but the
node never calls it. The datadir is 33.9 GB because each slot costs 114 B in table 2 (64-B composite hashed key +
unstripped 32-B value + 18 B header/offset) plus ~48 B of trie nodes (own hash stored twice, 1 byte per nibble, 32-B
owner per node) plus ~23 B of preimages, in 100%-filled bulk-loaded leaves.

---

## 1. Datadir v1: tables, encodings, per-entry bytes, and why 33.9 GB vs 27.7

### 1.1 File layout (store/eng.tl header lines 33-56; store/kv.tl lines 1-130)

- One file `D/tempolang/state.kv`, sized once at creation (import: `ENG_BPE` 1,024 B per expected entry + log + 8 MiB,
  sparse; kv never grows it; exit 78 when full).
- Bytes 0 / 512: kv superblock slots; 1024: engine header sector (magic TEMPOENG, version 1, disk bytes, log bytes,
  flags bit 0 = import in progress, checksum); 4096: the WAL (gen-marker sector, then two mirrored halves of `kv_half`;
  each commit written to both halves as whole 512-B sectors of 504 payload B + 8-B tag, 128-B header); then pages
  1.. at `kv_pg_off + (p-1)*4096`.
- Page header 40 B (`KV_PH`): kind|n, checksum (disk), own page number, leaf heap start, gen. The parent entry (or
  superblock) holds the child's checksum: lost, stale or misdirected writes are detected.
- **Leaf entry** = 8-B table word + 8-B (klen | vlen<<8) + round8(klen) + round8(vlen), plus a 2-B slot in the page
  directory. Usable bytes per leaf 4,096 - 40 = 4,056.
- **Internal entry** = 96 B (`KV_IE`): child word 8 + child checksum 8 + 80-B fixed key (table word, klen word, 64 key
  bytes). Fanout `KV_IMAX` = 42; `KV_MAXH` 16.
- All tables share one tree: keys sort by (table, key bytes, a prefix first).

### 1.2 Tables and encodings (eng.tl 40-55, trie_db.tl 6-36)

| # | Table | Key | Value | Entry bytes (16 hdr + key + val + 2 dir) | Per leaf |
|---|---|---|---|---|---|
| 1 | HashedAccounts | keccak(addr) 32 | nonce BE8, balance 32, storage root 32, code hash 32 = 104 (136 with a TIP-1108 config commitment) | 154 (186) | 26 (21) |
| 2 | HashedStorages | keccak(addr) 32 ‖ keccak(slot) 32 = 64 | value 32, never stripped (zero = delete) | **114** | 35 |
| 3 | AccountsTrie | nibble path, 1 byte per nibble (nibble+1), 0-32 B | BranchNodeCompact: state_mask u16, tree_mask u16, hash_mask u16, **own hash 32**, then 32 per hash_mask bit | 16 + r8(d) + r8(38+32h) + 2 | - |
| 4 | StoragesTrie | keccak(addr) 32 ‖ nibble path d B (-> 40 B for d <= 8) | same | 98 for a bottom branch (h = 0), +32 per branch child | ~41 at h = 0 |
| 5 | Code | code hash 32 | len LE8 ‖ code[0..120) | <= 178 | - |
| 6 | CodeChunks | keccak(code hash ‖ be64 i), i >= 1 | 1,024-B chunk | 1,074 | 3 |
| 7 | Preimages | keccak(x) 32 | x: address 20 (-> 24) or slot 32 | 74 / **82** | 54 / 49 |
| 9 | Meta | 0^32 / 0^31 01 | block LE8 ‖ root 32 / len LE8 ‖ meta <= 256 (datadir.tl DD_META_LEN 104) | - | - |
| 10, 11 | unused (earlier import scratch) | | | | |

Leaf and extension children are never stored (rebuilt from table 1/2 leaves; an extension child's branch is found
with one seek). Each branch stores its own hash and its parent stores it again under hash_mask: every non-root
branch hash is on disk twice.

### 1.3 Where bloat10g(f)'s 33.9 GB goes (reconstruction from the code; matches the measured total within ~1%)

Dataset: dump 10,606 MiB = 173.8M pairs of 64 B (SLOTS = 33.9e9 / 194.9 = 173.9M). tempo's generator
(crates/state-bloat/src/generate.rs at tempo/v1.19.0, lines 210-250) computes each holder's balance-mapping slot once
per chunk and writes it for **all 4 tokens**: ~41.9M holders x 4 = ~167.8M balance slots sharing ~41.9M distinct raw
slot keys; plus the expiring-nonce ring (`write_nonce_ring`: 2 entries per ring index, ~6.0M, all distinct). Holders
are not accounts (table 1 is tiny).

| Part | Count | Bytes | Share |
|---|---|---|---|
| Table 2: 173.8M x 114 B, 35 per leaf (bulk fill 100%) | 4.97M leaves | **20.3 GB** | 60% |
| Table 4: ~0.36 branches per leaf (random 16-ary trie, n/ln 16; zempo measured 63M for 164M) = ~62.6M nodes x (40 key + 40 value + 18) + 32 B per child-branch hash (~62.6M) | ~2.05M leaves | **~8.2-8.4 GB** | 25% |
| Table 7: ~47.9M distinct raw slot keys x 82 B, 49 per leaf | 0.98M leaves | **~4.0 GB** | 12% |
| Internal pages: ~8.0M leaves / 42 + upper levels (height 6) | ~195k pages | ~0.8 GB | 2% |
| Header, WAL (import used a 256 MiB log), tables 1/3/5/6/9 | | ~0.3 GB | 1% |
| **Total** | | **~33.7 GB** (measured 33.9) | |

Removable bytes (vs docs/STORAGE.md 3.1's flat pages at ~36 B/slot plus ~15 B/slot of trie):
- the 32-B owner repeated in every table-2 entry: 173.8M x 32 = 5.6 GB;
- a 32-B value where bloat values need 3 B (16,777,215 or 1,000,000): ~5.0 GB;
- 16-B header + 2-B offset per entry (the table id stored as a full u64): 3.1 GB in table 2, 1.1 GB in table 4;
- every branch's own hash (also in its parent): 62.6M x 32 = 2.0 GB;
- trie keys of 32-B owner + 1 byte per nibble: ~2.5 GB of key bytes for ~0.5 GB of information;
- slot preimages (only `db state --format json` needs raw slot keys): 4.0 GB, and a random leaf write per new slot at
  runtime (REAL_STATE 2026-11-23: 36% of cold read waits were the commit's Preimages leaf reads).

Why 33.9 vs reth's 27.7: reth keeps more tables (it also has plain state) but tighter encodings (dup-sorted
HashedStorages store the hashed address once per dup group and compact values; nodes do not store their own hash).
tempolang has no plain-state table and is still 22% larger purely from encoding: its table 2 alone (20.3 GB) is 73% of
reth's whole datadir. (reth's exact breakdown is the reth agents'.) docs/STORAGE.md's target: <= 60 B/slot without slot
preimages, <= 95 with them (today 194.9; reth 159.5).

### 1.4 Runtime cost of these encodings

A changed slot dirties its table-2 leaf (random among 4.97M), up to ~5 table-4 leaves along its path (nodes at depth
>= 3 of a 43.5M-leaf trie land on different pages: keys are owner ‖ path, and between owner‖01 and owner‖0102 lie
all nodes under owner‖0101..), a table-7 leaf if the slot is new (random among 0.98M), and every internal page above
them. Measured: ~74 KB written and 12.9-14 KB read by the node per cold transfer (REAL_STATE 2026-11-23), against
Rust's 0.47 KB read. Each checkpoint rewrites every dirty page as a whole CoW 4 KiB page.

---

## 2. The per-block path on the validator thread

One process; its main thread runs consensus, admission, build, root and finalize in turn (drivers/sx_validator.tl ->
node/val_glue.tl hooks). Timers: build deadline `VG_BUILD_MS` 300 ms (val_glue.tl:171), cadence `VG_BLOCK_MS` 550 ms
after the parent (val_glue.tl:204; harness --tl.block-ms), selection budget `VG_SEL_MS` 100.

### 2.1 Admission (15% of the thread)

- 6 front-worker processes (`TL_RPCW`, default `VR_FR_KD` 6 over a disk store, val_rpc.tl:132; capped at 16 in
  `rfr_start`, rpc_workers.tl:930; RWP_MAX 64), cloned CLONE_FILES|SIGCHLD (one fd table, COW memory), share an epoll
  set (EPOLLONESHOT); each parses HTTP/JSON, hex-decodes, keccaks and ecrecovers every eth_sendRawTransaction
  (`rfr_stage`, rpc_workers.tl:840) and posts entries on its own MAP_SHARED ring (`RFR_N` 1,024 entries x `RFR_ES`
  12,288 B; posted word @+0, done word @+64). Session `FrontReq` (rpc_workers.tl:861).
- Between network polls the validator thread runs `node_intake` (val_glue.tl:1877) -> `vr_poll_until` ->
  `vr_fr_drain` (val_rpc.tl:286) -> `vr_fr_one` -> `pl_admit` (rpc_pool.tl:2343) -> **`pl_exec`** (rpc_pool.tl:639):
  every arriving transaction is executed in a block that is then aborted (disk misses on this thread;
  `st_persist_abort`, state_disk.tl:399, rolls the commit lists back), the answer written, `rfr_wake` (futex). A
  worker holds its request until then (`rfr_nap`: futex wait in 5 ms slices), so intake is bounded by how often the
  busy thread polls.
- `TL_SPLITVAL` (the in-memory node's mempool process owning RPC/admission, val_rpc.tl:695-760, three SPSC rings
  gin/ready/state) is forced off on disk: `spv_env() = env * (1 - st_fetch)` (val_rpc.tl:721), its forked state goes
  stale. Backpressure: TL_RPC_HOLD 32,768 pending, TL_RPC_HOLD_MS 8,000.

### 2.2 Build: selection + execution reads (execution ~11.5%)

`node_propose` (val_glue.tl:3523, cadence wait `vg_pace_wait`) -> `vt_node_propose` (propose.tl:3552; takes a
speculative block from `pr_fx_take` / `pr_sp_*` when it matches) -> `pr_propose` -> `pr_begin` (propose.tl:2648;
session `Build`: `-> Selected by pr_begin; Selected -> by pr_end`) -> `pr_at_parent` + `pr_select` (2122: nonce
lanes, fee and key checks read state at the parent) -> `pr_end` (3103) -> `pr_build` (2358) -> `imp_execute`
(node/import.tl:1672) in build mode with deadline pr_t0 + 300 ms - seal estimate; retries gated by `pr_retry_fits`
(3087).

Each state read: `st_aget` (store/state.tl:560) / `st_sfind` (760) miss -> `st_back(ST_BK_ACCT | ST_BK_SLOT)`
(state_disk.tl:467) -> `sdk_acct` -> `eng_account` (eng.tl:1930: keccak(addr), `eng_vget(1)`) or `eng_slot`
(eng.tl:1956: keccak(addr) ‖ keccak(slot), `eng_vget(2)`) -> `kv_getk` (kv.tl:1158: descent through `kv_cslot`; a
non-resident child is `sd_read` = one 4 KiB pread + `kv_chk_page`, kv.tl:751-755). No prefetch of execution reads
(state_hint_* serves only TL_PAR records); no eviction (records stay in state.tl's slabs: account 304 B, slot 152 B;
2.13 GB peak RSS under load).

### 2.3 Root (31%: td_region 22.5, of it kv trie-node lookups 10.4 and kv seeks 6.4)

At block end `state_root` (state.tl:1488) -> `st_persist_root` (state_disk.tl:353) -> `sdk_stage` (314):
`eng_abort`, then `eng_put_account` / `eng_put_slot` for **every record listed since the last commit** (not only this
block) -> `eng_root_pending` (eng.tl:1357) -> `eng_compute0` (1312): per touched account with slots `eng_sroot`
(1254, `td_sort` of its slot overlay) -> `td_trie_root(4, 2, ...)` (trie_db.tl:861) -> `td_region` (538) walking the
changed prefixes, `td_get_node` / `td_seek_node` -> `tdb_get` / `tdb_seek` (eng_layers.tl:970/977; with no layers
straight to kv_getk / kv_seekk) -> `td_build` folds the items into nodes, hashing with scalar `st_keccak256`
(`keccak256_many`, crypto/keccak.tl:267, is not used by trie_db or eng) -> the account trie `td_trie_root(3, 1, ...)`.
`sdk_pack` snapshots the inputs (128 B per listed account, 48 per slot, SDK_SNAP 64 MiB) so finalize can reuse the
staged batch.

### 2.4 Finalize (26%: kv_commit apply 7.3, checkpoint pages 5.7, second root 5.5)

`node_finalized` (val_glue.tl:3767) -> `vt_node_finalized` (node/voter.tl:1034) -> per block `bk_state_commit`
(node/state_full.tl:906) -> `st_back(ST_BK_FINAL)` -> **`sdk_final`** (state_disk.tl:419): if the lists and values
equal the snapshot taken at root time, commit the rooted batch; else (22% of big blocks: the next block was built
before this one finalized and its `eng_abort` dropped the batch) `sdk_stage` again and recompute the root -> codes ->
`eng_commit` (eng.tl:1491) -> `eng_commit0` (1513: size estimate vs kv_batch_cap, ~half the log, else rc 10) ->
`eng_stage_recs` (1557): `td_wipe` per wiped account; table-1 put and table-7 preimage only if new (A_WAS); per slot
an `eng_vget(2)` (a kv read) to decide whether its preimage exists, the table-2 put/delete, the table-7 put if new;
`td_stage` (node deletes, then puts); codes; Meta -> `kv_commit` (kv.tl:1923):
1. build the log sectors; `kv_pf` (1182) walks the batch and posix_fadvise(WILLNEED)s each Preimages leaf
   (`eng_config_prefetch(128)` = table bit 7);
2. `kv_log_append` (1910): pwrite both halves; the fdatasync goes to the syncer (`sd_sync_send`), session `KvLog`;
3. `kv_recs(..., 1)`: one root-to-leaf descent per record (`kv_ix_put` / `kv_t_put`, 1102), splits, CoW marks;
4. `kv_log_wait`;
5. if dirty nodes > `SDK_DIRTY` 131,072 pages (512 MiB; pool 524,288 pages = 2 GiB of `SDK_RAM_MIB` 4,096):
   `kv_ck_begin` (1821) -> `kv_flush` writes every dirty node children-first to free-stack pages (ascending runs of up
   to `KV_RUN` 64 pages per pwrite, `kv_wout` / `kv_wflush` 1604-1628) + the free list; the tail (fsync,
   superblock, fsync, gen marker, fsync) parks on the syncer (session `KvCkpt`, kv.tl:1785: a `KvQuiet` token is needed
   to write the log, `kv_quiet` waits for the tail before the next commit writes).
Then `st_commit_one` (state.tl:1512), `vg_commit` (val_glue.tl:4087, JOURNAL.blocks append), `vt_committed` ->
`rpool_on_block` (rpc_pool.tl:2150).

Measured split (REAL_STATE 2026-11-23, bloat10gf cold, thread on CPU 95%): build 46% (root 31, execution 11.5),
finalization 26%, admission 15%, rest 13%; ~640 us of thread per included transfer; ~677-716 tx per block every
445-475 ms.

---

## 3. Concurrency primitives in tl0 / the runtime

- **No threads.** `syscall6(56, ...)` (clone) appears three times: 32785 = CLONE_PARENT|SIGCHLD (import.tl:4202,
  exec/par_ahead.tl:2306) and 1024|17 = CLONE_FILES|SIGCHLD (rpc_workers.tl:547). No CLONE_VM anywhere; fork (57) in
  ~20 files. docs/STORAGE.md 3.2: "tl0 has no threads". Every parallel design is processes.
- **Shared memory.** mmap(MAP_SHARED|MAP_ANONYMOUS|MAP_NORESERVE) (flags 16417) before fork (`nd_mmap_shared`
  node/hex.tl:97, `nd_shm` :109). **memfd_create (319) + ftruncate + mmap(MAP_SHARED|MAP_FIXED) over an existing arena
  range** (`st_share_slab` store/state.tl:1903; the parallel trie build over mm_pool ~2243): forked workers write into
  the parent's own addresses, so pointers inside shared structures stay valid. File-backed mmap works too
  (drivers/node_follow.tl:1272). The arena is a 16 GiB bump allocator (sources.sh: "tl0 with the 16 GiB arena"), no
  free; big buffers use mmap / mremap (trie_db td_grow).
- **futex (202)** on shared words, ops 0/1 (non-private): rpc_workers.tl:625/635/683/704, node/fpx.tl:113/457,
  import.tl:3890-3931 (the TL_PAR barrier).
- **No atomic intrinsics** (no CAS, xadd or fence). Protocols are single-writer words (posted/done counters,
  generation words) relying on x86-64 TSO; every ring is SPSC; work is split statically (tx i -> worker i mod n). An
  MPMC queue or work stealing needs a new intrinsic (lock cmpxchg) in the compiler (tl0c/gen.tl, x86.tl), i.e. a
  bootstrap seed update.
- **Pipes and sockets.** pipe (22) / pipe2 (293): filedisk's syncer (1,040-B request messages, 1-B replies,
  filedisk.tl:375-470), trie_async's verifier (TA_FLUSH 256 KiB batches). socketpair + SCM_RIGHTS fd passing
  (rpc_workers.tl rwp_sendfd / rwp_recvfd), a shared epoll set.
- **Lifetime.** PR_SET_PDEATHSIG (prctl 157, 1, 9) + getppid polling; sessions with `outlives;` / `parks` / `drain`
  make a forgotten child a compile error.
- **Worker kinds that exist:**
  - TL_PAR (import.tl:1706-1760): per block, or persistent (node/vpx.tl, TL_VPX), n forked workers run txs w, w+n, ...
    recording reads and writes into a MAP_SHARED region (PX_WREG 256 MiB each); the committer replays a record whose
    reads still match, else runs the tx. Validator default `vg_par_default` = CPUs/4 workers for *verification*;
    builds sequential (TL_PAR_BUILD 0; TL_WARM_BUILD hands builds to the vpx workers). Lone validator:
    `par blocks/rep/run 0/0/0` (REAL_STATE ceiling). state_disk.tl:50: TL_VPX must stay off on disk (stale view).
  - TL_PARX (exec/par_ahead.tl): cross-block Block-STM windows for replay, the committer's write log replayed by
    workers, core pinning (`pax_place`).
  - Sender-recovery workers `rcw_*` (propose.tl:1718-2057, VG_RECW 2).
  - Speculative builds in a forked child (`pr_fork` propose.tl:3429, VG_SPEC 2).
  - trie_async (store/trie_async.tl): a forked root *verifier* fed block deltas over a pipe (follower / replay with
    in-memory state; not the disk node).
  - `st_par_hash` (state.tl ~1990): forked keccak workers over a shared slab, keccak256_many batches.
  - The syncer (filedisk.tl:375): forked by `kv_defer_on`, shares only the fd, runs fdatasync and superblock tails.
- **Why forked readers are off on disk:** a child's kv pool is a COW snapshot and the disk pages it can reach belong
  to the durable superblock at fork time; after the parent's second following checkpoint a page freed by the first can
  be reused, so a long-lived child can read a recycled page (checksum mismatch -> halt), and its state.tl cache never
  sees the parent's commits. A design with readers in other processes needs epoch-pinned page reuse (no reuse of a
  page while a reader of an older gen lives) or a MAP_SHARED page cache with versioned entries, plus a delta channel
  for the record cache.

## 4. I/O primitives

- The only interface is stage0's `syscall6` intrinsic (Linux x86-64). Typed syscalls (`sf_sys_ok` in tl0c/safety.tl;
  ARCHITECTURE "Typed syscalls", ~1461) cover read/write/close/fork/pipe2/poll/sockets/clock/nanosleep; pread (17),
  pwrite (18), fdatasync (75), fadvise (221), mmap (9), futex (202), memfd (319), io_uring (425-427) are raw sites:
  `@trusted("reason")` and a row in ARCHITECTURE's trusted table (meter --check).
- **io_uring: none.** `grep -w io_uring` hits only docs/STORAGE.md (design 3.3, 3.7) and ARCHITECTURE.md:7892 about
  drivers/loadgen.tl, which has none. Implementable: io_uring_setup / enter / register through syscall6, the rings via
  mmap(fd, IORING_OFF_SQ_RING / CQ_RING / SQES) (file mmap already works), the SQ tail published by a plain store on
  x86 TSO after the SQE stores. Needs a pread fallback when setup returns -EPERM / -ENOSYS (containers), and the same
  batched submit/complete API in simdisk.tl so the crash DSTs cover it (STORAGE.md 3.7).
- **O_DIRECT:** filedisk.tl `sd_direct` (O_DIRECT 16384, 1 MiB page-aligned bounce buffer, 512-B alignment), off for
  the node, which relies on the page cache (under MEM_CAP 24G the page cache counts in the cgroup).
- **posix_fadvise:** `sd_willneed` (filedisk.tl:328, WILLNEED per page) used by `kv_pf`; whole-file RANDOM and
  SEQUENTIAL measured no win (REAL_STATE 2026-11-23).
- **preadv / pwritev:** not used by the store (only writev in drivers/loadsink.tl:187). Reads are one 4 KiB pread per
  missed page (587k preads in a 60 s profile); checkpoint writes coalesce ascending runs of up to 64 pages; the log is
  two pwrites per commit.
- **fdatasync** once per commit (on the syncer, overlapped with apply) and three per checkpoint (on the syncer).
- **fallocate / growth:** not implemented (fixed size, exit 78).

## 5. Session types / typestate, and pipeline stages

- Mechanism (tl0c/session.tl, docs/TYPESTATE.md): `session S { -> A by f; A -> B by g; A: use; B -> by end; }`; a
  state is a u64 at codegen (zero cost, byte-identical ELF); tokens are linear per function: errors 120-127 (token
  made outside a transition, undeclared operation, use after consume, dropped, consumed on some paths, a use that
  consumes, a step before the previous result is checked). Tokens cannot live in globals or arrays except through
  `parks T; drain D; outlives;` (a declared job table). A session can be declared in pieces across files.
- In use: `KvCkpt` and `KvLog` (store/kv.tl:1785, 1903: the deferred checkpoint and log flush), `Build`
  (propose.tl:2640, val_glue.tl:4527), `FrontReq` (rpc_workers.tl:861), `TxJournal` (handler.tl:2971),
  `FwChild` / `WfChild`.
- Limits: checking is per process and per function path; a token posted on a shared ring is a plain u64 on the other
  side, so cross-process handoffs are not typed. Inside the validator process a pipeline can be: e.g.
  `session Blk { -> Built by build_end; Built -> Rooted by root_done; Rooted -> Logged by log_append; Logged -> Durable
  by log_wait; Durable -> by applied; parks blk_q; drain blk_drain; outlives; }` makes "acknowledged before the log
  flush", "committed twice" and "reused a root that was never computed" compile errors (the KvLog shape); work in a
  helper process is a `-> Sent by send; Sent -> by on_done; Sent -> by on_lost;` pair (exactly once) plus `parks` for
  its slot table (as FwChild). Ordering between blocks (N before N+1) is not a type; it stays a runtime check
  (eng rc 13).

## 6. Tests, gates and ratchets

Measured on this 5-core, 14 GB Hand (load average < 1, other agents idle):
- `bash tests/node/state_disk/run.sh 1 200` (disk vs full on one store + restart; builds both drivers and the datadir
  tool): **12 s**, 9 passed. The default (4 seeds x 400 steps) is a few times that. **scripts/test.sh does not run
  it** (no group names it); the REAL_STATE PRs quote it by hand. A redesign should put it in a group.
- `STATE_FILES=disk sh scripts/node-devnet/build-validator.sh seed/tlc OUT`: **54 s**, 5.42 MB static ELF.
- `GROUP=store bash scripts/test.sh`: **160 s** (store=159 s, 105 checks, all pass).

Groups (scripts/test.sh header lines 18-28 and 570-720):
- `store` -> tests/store/run.sh (JOBS=2, ORACLE=off, KV_DST "40 2000"; 200 seeds with TL_HEAVY): trie / RLP / genesis
  vectors, alloy roots, trie_dst, mm_pool; part 1: state_dst, trie_db_dst (60 30 1 1), kv_file (5 5000),
  trie_db_canary, kv_keys / kv_scen / kv_evict; part 2: canaries, root_bench, state_crash, eng_dst, state_kill (2 4),
  datadir.sh (python3 + jq), kv_dst (40 seeds). SHARD=i/n splits it.
- `node` (tests/node/run.sh + ~45 groups: state, mempool, par, rpc_*, val_rpc, snap ...; state_full and fee are their
  own groups): SHARD=i/3, "three jobs of about six minutes each" (par alone ~4 min).
- `val_full` (+ par, build_bench, synth), `sync_bench`, `fin_follow`; `tlnet`, `bloat`, `rpconly` only when named.
  `bloat` runs 5 full-state validators with an F dump (not the disk node).
- `core`: programs, goldens, tl0 tests, bootstrap, mutants, crypto.
- `scripts/bootstrap.sh`: seed/tlc (sha256 in seed/SHA256) must rebuild itself from src-tl (seed/FILES order) byte for
  byte, stage1 == stage2 == seed. Store and node files are not in seed/FILES; only a compiler change (atomics, a new
  intrinsic) needs `bootstrap.sh --update` and a committed seed.
- `scripts/scorecard.sh --check` (docs/scorecard.txt): counts only the binaries the devnets run, the full validator
  (build-validator.sh, STATE_FILES=full) and the full follower. Ratchet: max hand_written_lines 49,488, trusted_lines
  7,867, trusted_fns 954, forwarders 90, legacy_files 42, duplicates 13, dup_bodies 13, spec_only 8,
  spec_only_twins 6, dup_names / dup_renames 0; min proven_lines 12,275. Storage rows are format-checked only.
  **Disk-only files do not count** unless linked into the full builds (which link state_kv_stub.tl and
  store_load_stub.tl, or store_load.tl + the engine with STORE_LOAD=1).
- `scripts/meter.sh --check`: every tl0 file under src-tl (not tests/, bench*/): checked share >= 43.7% of function
  lines (ARCHITECTURE.md:1504) and the `@trusted` functions must equal ARCHITECTURE.md's trusted table exactly. New
  store code should be checked (STORAGE.md 5: `@total / @range / @span` on encoders and the page directory) and each new
  `@trusted` gets a table row in the same PR. Today kv.tl, filedisk.tl, trie_db.tl, state.tl, state_disk.tl,
  propose.tl, rpc_workers.tl and val_rpc.tl are `@legacy;`; eng.tl, eng_layers.tl, eng_file.tl, datadir*.tl and
  mempool.tl are checked.
- docs/PERF.md: only box-measured wins land (bench-box/ab.sh, 95% interval above zero); "a Hand is not a box".

## 7. STATE_FILES=disk vs full (keeping the in-memory node byte-identical)

- src-tl/node/sources.sh (sourced by every node build): `STATE_FILES=disk` sets SF_DISK=1 and STATE_FILES=full, then
  links `store/mpt_mem.tl store/state.tl node/state_full.tl` plus, for disk, `store/kv_rng.tl filedisk.tl kv.tl
  trie_db.tl eng.tl eng_layers.tl eng_file.tl node/state_disk.tl`; for full `store/drivers/state_kv_stub.tl`
  (st_persist_* no-ops) and `node/store_load_stub.tl` (or store_load.tl + the engine with STORE_LOAD=1).
- scripts/node-devnet/build-validator.sh:16 passes it through (default full); `STATE_FILES=disk sh
  scripts/harness/pack.sh OUT` packs a disk bundle.
- Runtime switches keyed on `st_fetch` (set only by state_disk.tl `sb_store_load`, 508): TL_RPCW default 6 vs 2,
  TL_SPLITVAL off (val_rpc.tl:721, spv.tl:78), state_full.tl:266/627/900/915.
- The rule every REAL_STATE PR follows: disk code lives in files only the disk list links, or behind st_fetch, and the
  PR shows the STATE_FILES=full validator and follower **sha256-identical** with and without the change. Changes to
  shared files (rpc_workers.tl, rpc_pool.tl, propose.tl, val_rpc.tl, import.tl, state.tl, state_full.tl) move the
  in-memory node and need a box A/B (scripts/bench-box/ab.sh).

## 8. Bench harness, and a local smoke on a 5-core / 14 GB Hand

Harness (docs/REAL_STATE.md "Commands"): `scripts/storage/setup.sh bin` (tempo-reth release 1.19.0, tempo-xtask
built by cargo from tempo's tag, node_follow); `SIZE_MIB=10240 BLOAT_BALANCE=16777215 setup.sh bloat10gf`
(xtask generate-localnet + generate-state-bloat); `STATE_FILES=disk sh scripts/harness/pack.sh $TL_FRONT`;
`scripts/storage/run.sh <ds> "<axes>" reth tempolang` (axes import, disk, startup, replay, cold, load; rounds
interleaved and rotated; jsonl -> rows.sh -> docs/scorecard.txt). `load.sh`: copy the datadir, `regenesis` to a
one-validator devnet, start with bench-e2e.nu's argv (txgen.nu node-args), txgen's tip20 preset at TPS 50,000 for
DURATION 90 s cold then warm (phase k signs from accounts [1000k, 1000(k+1))), drain until 3 empty blocks, metrics
from the node's blocks (load_sum.py), /proc/diskstats, cgroup memory.max = MEM_CAP via SB_CG_ROOT, taskset CPUS,
COLD drops caches. Needs TXGEN_TEMPO_BIN / TXGEN_BENCH_BIN, nu and tempo's source at $SD/src/tempo (UV_OFFLINE=1 on
dev-georgios). The front (scripts/harness/tempo) maps reth flags to sx_validator_full's argv and node input; knobs
`--tl.build-ms / --tl.block-ms / ...` or TL_*; `TL_DATADIR_V1=1` makes tl-datadir write v1. bench-box/ab.sh is the
in-memory node's A/B (4 validators, blast), not the disk load.

Smoke ladder for a 5-core, 14 GB Hand (1-3 need no Rust):
1. `bash tests/node/state_disk/run.sh 1 200` (12 s): disk vs full equivalence + restart.
2. `GROUP=store bash scripts/test.sh` (160 s), or single scripts: `sh tests/store/eng_dst.sh`,
   `sh tests/store/kv_file.sh 5 5000`, `sh tests/store/trie_db_dst.sh 60 30 1 1`, `bash tests/store/datadir.sh`.
3. A small v1 datadir without tempo-xtask, as tests/node/state_disk/run.sh does it:
   `sh scripts/harness/build-datadir.sh dt; sh src-tl/node/genesis.sh tests/store/vectors/tempo_dev.json - > g.lines;
   python3 -I tests/store/temposb_gen.py d.bin 0x20c0000000000000000000000000000000000000,0x20c0000000000000000000000000000000000001 200000 --blocks-per-addr 10 --seed 7;
   ./dt init a.kv < g.lines; ./dt import a.kv d.bin < g.lines` (a few million pairs fit easily); drive it with
   tests/node/state_disk's driver (`tests/node/state_disk/build.sh disk OUT`, then `OUT steps seed 0 16 a.kv 1 < g.lines`).
4. A real validator over a dump: `XTASK=tempo-xtask bash tests/harness/disk-net.sh BUNDLE DUMP 180` (needs a
   cargo-built tempo-xtask, ~10-20 min on 5 cores, and /usr/bin/time, missing on this Hand: install it after each Hand
   restart); NODES=1 for a lone validator; ALT_BUNDLE=<full bundle> cross-checks every root with the full backend.
5. Load: scripts/storage/load.sh needs txgen (Rust) and nu; on a Hand use SIZE_MIB=256, CPUS=0-2 with txgen on 3-4,
   no MEM_CAP (the Hand has no cgroup memory controller, docs/scorecard.txt). Hand numbers are not claims.

## 9. Design implications

See the structured result submitted with these notes (design_implications), repeated here:
1. Parallelism must be processes: tl0 has no threads (clone only with CLONE_PARENT|SIGCHLD or CLONE_FILES|SIGCHLD, never CLONE_VM). Every stage taken off the validator thread (persistence, root workers, prewarm, admission) is a forked process that talks over MAP_SHARED SPSC rings with futex wake (the rfr_*/spv_* pattern). Shared heaps can keep their pointers by mapping a memfd MAP_SHARED|MAP_FIXED over an arena range before fork (state.tl st_share_slab:1903). There are no CAS/xadd intrinsics, so split work statically (by owner hash or first nibble) with single-writer words; work stealing would need a compiler intrinsic and a bootstrap seed update.
2. Readers in other processes need versioned or immutable pages. Today a forked reader's kv pool is a stale COW copy, and a page freed by one checkpoint can be reused by the next, so TL_SPLITVAL and TL_VPX are forced off on disk. A redesign that pins page reuse to the oldest live reader epoch (or keeps a gen-tagged page cache in MAP_SHARED memory) unlocks admission in its own process (15% of the thread), prewarm workers and parallel root readers.
3. Hints from children are safe now: the kernel page cache is shared, and posix_fadvise(WILLNEED) or pread from a forked prefetcher warms pages for the main thread even when the child's view is stale (a hint is never trusted). So an 8-process prewarm in Rust's style (read each selected tx's sender, receiver and nonce-ring leaves while the block executes) is buildable with the primitives that exist, before any io_uring. Cold reads are first touches: sd_pread is 9.8% of the thread cold, which a cache cannot save.
4. Move persistence off the block path. Commit apply (7.3%), checkpoint page writes (5.7%) and the second root (5.5%) are ~18.5% of the thread. Commit a block as a logical WAL record (its sorted dirty list) plus an in-RAM delta, merge the delta into pages in a forked writer (STORAGE.md 3.2), and keep each unfinalized block's rooted batch across the next build (eng_layers exists but the node never calls it). That removes the 22% of big blocks that root twice.
5. Parallelize the root and keep its top in RAM. It is 31% of the thread: td_region does a kv lookup or seek per trie node through a single B+tree, hashes with scalar st_keccak256, and walks every record listed since the last commit. Keep the upper ~5-6 nibble levels resident across blocks (the write-through node cache gained only warm, +54 tx/s), compute storage roots per owner or first nibble in forked workers over memfd-shared node pages, and hash level by level with keccak256_many (crypto/keccak.tl:267, used by mpt_mem but not by trie_db or eng).
6. Datadir size is all encoding. Table 2 costs 114 B per slot (20.3 GB: a 32-B owner per entry, an unstripped 32-B value, an 8-B table word, 8-B lengths and a 2-B slot). Trie nodes are ~48 B per slot (8.3 GB: own hash stored twice, 1 byte per nibble, a 32-B owner per node), and Preimages ~4.0 GB. Owner-prefixed flat pages at ~36 B per slot, nodes without their own hash and with packed nibbles, and slot preimages that are optional or stored under their owner would bring 10 GiB to ~12-15 GB (est.), below reth's 27.7. They would also remove the random Preimages and table-4 leaf writes that dominate the ~74 KB written per transfer. It needs a Store Format bump and a re-import.
7. Use one tree per data class, not one B+tree for everything. kv puts all tables in a single tree keyed (table word, key) with 96-B internal entries (fanout 42), so trie-node lookups, slot reads and preimage writes all descend the same 6-level tree and contend for its 2 GiB pool. Flat pages behind a dense page index (16 B per page, STORAGE.md 3.1) give one read per miss and let the trie store and the slot store have their own caches and layouts.
8. io_uring has to be written from scratch: there is none in the tree (STORAGE.md describes it only as design). It can be built on syscall6 (425/426/427) with file-backed mmap of the SQ/CQ rings, publishing on x86 TSO with plain stores, plus a pread fallback for containers that refuse it. Each raw syscall wrapper must be @trusted with a row in ARCHITECTURE.md's trusted table. simdisk.tl needs the same batched submit/complete API so kv_dst and eng_dst keep covering crashes. O_DIRECT exists (filedisk sd_direct, 1 MiB bounce) but is off. An engine-owned cache would make MEM_CAP real, since the 24G cap counts the page cache.
9. Admission costs 15% because pl_exec runs every arriving transaction in an aborted block on the validator thread. Front workers already decode and ecrecover, and TL_RPCW caps them at 16 (48 workers gave cold 1,776 tx/s in one run). Moving admission's state checks to a process that holds a fresh read view (see the reader-epoch item) is the structural fix; Rust spends 35% of its CPU on 20 tokio threads for RPC and pool.
10. Overlap the block pipeline. Today the order is: cadence wait (VG_BLOCK_MS 550), then build (300 ms deadline), then root, then finalize/commit on the same thread. Rust seals a block every ~310 ms with ~11,900 transfers. A design that executes N+1 while N's root, log flush and merge run elsewhere fits session types inside the validator process (a Built -> Rooted -> Logged -> Durable session with parks/drain, the KvLog/KvCkpt shape). Handoffs across processes are plain u64s on rings and are not type-checked.
11. Keep the in-memory node unchanged: new code goes only in files the STATE_FILES=disk list in node/sources.sh links, or behind st_fetch, and each PR shows the full validator and follower sha256-identical. Changing shared files (rpc_workers, rpc_pool, propose, import, state.tl, state_full) needs a box A/B with bench-box/ab.sh. scorecard.sh --check counts only the full builds, so disk-only files never move its ratchet. meter.sh --check needs the checked share >= 43.7% and an exact trusted table, so write new store code as checked tl0 (@total/@span), not @legacy.
12. Gates to wire in: tests/node/state_disk/run.sh (12 s here) is in no test.sh group; add it, with a disk-vs-full root check over a longer workload. GROUP=store takes 160 s on a 5-core Hand. The disk validator builds in 54 s (5.4 MB ELF), so build-and-smoke loops are cheap on a Hand. Load numbers need a box: dev-georgios with CPUS=0-7, MEM_CAP=24G, COLD=1, interleaved arms, N >= 3. On bloat10gf Rust does ~34.7k cold, so the >= 1.2x goal means ~41.6k cold and ~40k warm tx/s.
13. The bulk import is single-process: it hashes, radix-sorts runs and bulk-builds kv, taking 864 s vs 529. The 4,096-bucket parallel loader in STORAGE.md 3.6 maps directly onto existing primitives: forked workers with MAP_SHARED sorters and keccak256_many. A compact format also cuts the written bytes (75.8 GB device writes today), which is where import time goes once hashing runs in parallel.
