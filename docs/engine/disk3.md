# disk3: the layer-2 backend over a resident record table

Owner: W1's d3core (engine swarm, lead thread c17488bd; W1 thread a8f3798d). Status: M1 steps 1-3 landed
(STATE_FILES=disk3 builds as a whole validator, matches STATE_FILES=full root for root, and roots each
pipelined block once through v2's kept layers). Numbers from the hosted Hand are smoke only.

## 1. Where it plugs in

disk2 plugs in at layer 4 (`st_back` under store/state.tl and node/state_full.tl), so every read pays
exec's table miss, then state.tl's hash probe and journal (a second copy of exec's tables), then
`st_back`; every write is listed again (ST_BK_DIRTY_*) and staged again at the root. disk3 defines the
backend itself (docs/engine/integration_map.md 1.2's symbol set) and links neither store/state.tl,
node/state_full.tl nor store/mpt_mem.tl:

| File | What |
|---|---|
| src-tl/store/v3_rt.tl | the record table (`v3t_*`, checked): entries, versions, overlay slots, journal, eviction |
| src-tl/node/state_disk3.tl | the backend (`bk_state_*`, `state_root`, `ovl_*`, checkpoints, genesis, store open; checked) |
| src-tl/node/state_disk3_stub.tl | the rest of the validator's symbol set, stubbed (section 6) |
| src-tl/node/rpc_proof_disk3.tl | eth_getProof unavailable (section 6) |
| node/sources.sh `STATE_FILES=disk3` | v2's store files + v3_rt.tl + the backend; mpt.tl first, as disk2 |

The store is datadir v2 as is (Store Format 3, state.v2, its WAL, delta layers, merger and import), so the
V2 datadir tool imports for disk3 too.

## 2. The record table (store/v3_rt.tl)

- **Entries**, one per account (224 B) or slot (160 B), in MAP_SHARED | MAP_ANONYMOUS | MAP_NORESERVE
  slabs mapped before anything forks (MADV_HUGEPAGE asked for: a DRAM miss is 114 ns with THP against
  140 ns on 4 KiB pages, docs/engine/microbench.md), found through open-addressed indexes of
  `tag << 40 | entry` cells keyed by a word-mix hash of the RAW key (addr20; addr20 + slot32): a hot
  read computes no keccak. Each entry caches keccak(addr) / keccak(slot) once computed (staging, W2).
- Each entry holds the **committed** value (the finalized store's) or an **absent** mark (a negative cache:
  an absent key is read from the store once), the account's storage emptiness (from the stored storage
  root; a slot of an account with empty stored storage is never read from the store), and the head of a
  **version chain** (newest first).
- **Pending blocks are overlay slots** (0..1039), each with a parent slot (V3T_NONE: the committed head).
  The open block is a slot too. A version is (slot, write position, value); the open block updates its own
  version in place and journals every write (`v3t_checkpoint`, `v3t_revert`).
- **A read** takes the newest version whose slot is on the current path (`v3t_on`, a mark per slot), else
  the committed value: one probe and one load when the entry has no versions, the common case after
  finality. Positioning (`v3t_position`) only moves path marks: switching forks writes no record (node/
  state_full.tl writes every record of every switched block back and forth).
- **Destroys**: an account version carries a wipe mark (the write position of its block's last destroy). A
  slot reads its newest visible version only when written after the account's newest visible wipe, else
  zero. Write positions only grow and a block opens after its parent sealed, so positions order writes
  along any path. A committed wipe zeroes the committed value of every slot entry of the account (a scan
  of the slot slab, only when it has slot entries). Slot reads look at the account only while some live
  version carries a wipe (`v3t_nwipe`).
- **Seal** keeps the open slot; **drop** unlinks a slot's versions and its descendants'; **commit**
  (`v3t_commit1`, a child of the head) collapses its versions into the committed values, re-parents its
  children to the head and drops every other subtree of the head.
- **Eviction**: CLOCK over clean entries only (no version; an account no slot entry names), between
  blocks, down to TL_V3_RT_MIB (default 8192 MiB: 1/8 accounts, 7/8 slots). The budget is soft: the hard cap
  is 3/4 of the index cells (at least 2^20 of each kind).
- Checked tl0: every region is a span global of constant size read through halting accessors; one
  `@trusted` function (`v3t_shm`, the mapping).

## 3. The backend (node/state_disk3.tl)

- **Reads**: the entry of the raw key, filled from v2 (`v2_account`, `v2_slot`, `v2_code`) on a miss.
- **Writes**: store/state.tl's semantics one for one: an sstore of the value it holds is nothing, one to an
  absent account makes it (st_touch); set_account keeps the TIP-1108 commitment; set_code and
  set_config_commitment touch; a destroy is a wipe (no slot preimages needed, unlike disk2's exit 97).
- **Blocks**: `bk_state_begin_block` opens a slot on the current position, checking the parent root (the
  state-bloat alias of node/state_full.tl for block 1); stacked calls share the slot, each checking its
  parent root; `bk_state_abort` drops it; `bk_state_commit` seals it and commits the path to it.
- **Overlays**: node/state_full.tl's header semantics (ovl_head/open/seal/drop/commit/home/has/nth/max/on).
  ovl_commit(d) takes the path's slots oldest first: positions at the slot, stages its writes into v2
  (`v2_del_account_h` for a wipe, `v2_put_account_h`, `v2_put_slot_hh` with the cached hashes,
  `v2_put_code` for a code no finalized block holds), `v2_finalize` (WAL record, fdatasync on the syncer,
  a delta layer, the forked merger), then collapses it.
- **Roots** (`state_root`): cached until a write or a move; a sealed slot keeps the root it was sealed
  with, the head is `v2_root`; otherwise the W2 seam below.
- **One root per block**: v2's kept layers mirror a chain of sealed slots from the head (`d3_kept`). A root
  stages only the path's slots above the kept ones on the path (kept layers off the path, another fork's,
  are popped first); a seal whose root was the one staged, over a fully kept path and with no destroy
  (v2 keeps no wipe), keeps its batch (`v2_keep_root`; a block that wrote nothing keeps an empty one), and
  its commit is `v2_finalize_kept`: no staging and no root. A commit whose slot is not the bottom kept
  one drops the kept layers (another fork's) and finalizes from staging. Fills stay right over kept
  layers: a key in a kept layer is always resident with a version, so v2 reads only ever answer
  non-resident keys, which no kept layer holds; the stored-storage check reads the finalized account
  (`v2_account_fin`) and pops kept layers before it lists the stored slots.
- **has_storage** (EIP-7610): the path's pending slots of the account (any non-zero answers 1), a visible
  wipe (0), the stored storage root's emptiness, and only when pending writes zeroed some stored slots, the
  store's slots compared by hashed key (`v2_next_hs`): no preimages needed.
- **Genesis**: A/S lines before the F line are kept only to root the alloc (store/state_root.tl from
  scratch: the root block 0's header carries); the store holds the genesis state (as in disk2, whose
  `sb_store_load` drops them). A disk3 node without an F line stops (exit 89).
- **Fork safety**: the table is shared memory with one writer; a state write in another process
  (`d3_owner` at begin_block, ovl_open, commits) halts with exit 93. The split mempool process reads it
  as a forked reader (section 3.1); the speculative builder child and TL_PAR's persistent workers would
  halt: section 6.
- Exits: 89 no store, 90 + rc % 10 a store call failed, 93 a forked writer, 95 a table full, 96 a code past
  16 MiB, 97 a storage check that needs slot preimages (unused now: hashed keys answer it).

## 3.1 Forked readers and the split mempool process (TL_SPLITVAL)

**The protocol** (store/v3_rt.tl, `v3t_rd_*`): a process forked after `v3t_init` reads COMMITTED values
only, never a version, and never writes.

- Each entry's word 0 is its seqlock and its flags: bits 0-2 the flags, bit 3 busy (the owner is changing
  the committed value or reusing the entry), bits 4-27 a change count, bits 28-63 the entry's **stamp**:
  the epoch (commits so far) at which its committed value last changed. A fill stamps the store's epoch.
  Writers: fills (`v3t_afill`/`v3t_sfill`), `v3t_commit1`'s collapses and wipe scans (stamp = the epoch
  the commit makes), `v3t_aset_srne` (count only), eviction and reuse (count only; a reused entry keeps
  counting, so a reader holding its old index sees the change).
- A shared header publishes the table's epoch after each commit and the **store's epoch**, raised by
  `v3t_store_ahead` right before `v2_finalize` / `v2_finalize_kept`: the store runs one block ahead of
  the table only between the two.
- A reader pins an epoch E (`v3t_rd_epoch`) and takes a resident value only when the word was even and
  unchanged around the copy, the key matched inside it, and the stamp is at most E (2: the view is too
  old, pin a newer one; 3: torn, read again). A key not found is read from the store through a v2 reader
  view taken **after** pinning E, of the finalized layers only (`v2e_finonly`), and holds at E exactly
  when the store's epoch is still E after the read (`v3t_rd_miss_ok`). A miss never trusts the index:
  eviction's backward shift can hide a resident key from a probe, and a committed destroy changes slots
  that were never resident (the reader DST found that first version of the rule wrong: section 8).

**The mempool process** (node/state_disk3_rd.tl, `d3r_*`): with TL_SPLITVAL=1, `sb_store_load`
reserves a v2 reader slot (`v2e_reserve`) and sets `st_fork_rd` 1, so node/spv.tl forks the mempool
process, which sets `st_fork_rd` 3. Every `bk_state_*`, `state_checkpoint`/`state_revert` and
`state_root` then dispatches to `d3r_*` (`d3_rd`): reads are the committed values above (misses through
node/state_disk2_rd.tl's `sd2r_*` on the reserved slot, its view moved whenever the pinned epoch moves),
and the blocks admission opens (node/rpc_pool.tl `pl_exec`, eth_call) write a private overlay with a
journal, cleared at abort; a commit halts (93), a root answers unavailable. Codes: the node's code cache
is shared now (`d3_cb` mapped with `v3t_shm`; an entry is written before its index cell and never
changes), then codes set in the process, then the store. Each block pins the newest epoch and a read whose
value is newer pins the newer one, so every value read is the committed value at the view it was read at
and views only move forward.

It replays nothing: the state stream (`ovl_mirror2*`, here) carries only the committed blocks (op 6,
`spv_post_block`), posted after `ovl_commit` committed them in the table (node/voter.tl `vt_fin_ovl`), so
the pool reclassifies on the block's state. has_storage over private writes that zeroed stored slots
answers 1 without listing the store (`d3r_n_hs1`; only admission's simulated CREATEs ask).

## 4. The W2 seam (streaming roots)

`d3_close(out32)` is the one call that roots: "close every pending block on the current path over the
committed store and give the root". Today it stages the path's writes (newest visible value per key, every
key once by stamp, wipes as deletes) and calls `v2_root_pending`. W2's streaming root engine replaces this
function and nothing else:

- **Input per write**: the record table already holds everything W2 needs per touched key: the owner's
  hashed key (`v3t_ahk`), the slot's (`v3t_shs`), and the visible value at any position (`v3t_aget`,
  `v3t_sget`); each block's touched keys are its slot's version lists (`v3t_ov_alist` / `v3t_av_next` /
  `v3t_av_ent`, the same for slots), net of reverts.
- **Proposed write log** (not built yet, follow-up): at each write, append (block slot, hashed owner 32,
  hashed slot 32 or the account leaf fields, value 32) to a per-block log in shared memory mapped before the
  fork, so a forked root process consumes it while the block executes; a revert appends nothing (the
  root engine re-reads the visible value of each logged key at close, so reverted writes cost a read, not a
  wrong root).
- **Close**: `d3_close` becomes "close block N on parent root P -> root N": the backend passes the slot
  and its parent's root, W2 answers the root; staging into v2 then happens only at finalization
  (`ovl_commit`), which already re-stages from the table.

## 5. The prefetch hook (d3pf's src-tl/store/v3_pf.tl)

Fill entry points, owner process only, each inserting the committed value and returning the resident entry
unchanged when the key is already there (a late or duplicate prefetch is harmless):
`v3t_afind(addr20)`, `v3t_afill(addr20, exists, nonce, bal32, ch32, cc32, srne)`, `v3t_sfind(addr20, slot32)`,
`v3t_sfill(acct_entry, addr20, slot32, val32)`; node/state_disk3.tl's `d3_acct` / `d3_slot` show the
v2 record layout and the empty-storage shortcut. A value filled must be the finalized one: fill misses only.
Once kept layers land (section 7) v2's reads see unfinalized kept layers too, which stays correct for a
non-resident key (a key in a kept layer always has a live version in the table). Batched probes
(the engine lead's ask): `v3t_afind_many(keys, kn, out, on)` (kn / 20 packed addresses) and
`v3t_sfind_many(keys, kn, out, on)` (kn / 52 keys, each addr20 | slot32) write each key's entry, or 0,
into out (on bytes, a word each) and return how many were found; they find and never fill. Each group of
16 hashes its keys, loads every home index cell, then the first word of each entry those cells name
(independent loads, so the group's DRAM misses overlap), and only then probes each key with
`v3t_afind` / `v3t_sfind` over lines now in cache: the answers are the single probes' by construction.
tl0 has no prefetch instruction; the independent loads are how the misses get in flight.

## 6. Stubs (follow-ups)

node/state_disk3_stub.tl answers what node/iface_state_stub.tl and node/state_store.tl answer:

- write-set mirror and dumps: `ovl_dump` (none), `ovl_load`, `ovl_ws_apply`, `ovl_mirror*`, `sf_ml_op`:
  TL_PAR's persistent verifier workers (node/vpx.tl) need them (the split mempool process does not:
  section 3.1);
- the speculative builder's fork (node/propose.tl pr_fork) shares the table and would halt (93): off in
  loads (TL_SPEC=0 in buildbench); a forked builder needs a private copy or a reader protocol;
- record hints (`state_hint_*`), slots overlays (`st_q_*`, `st_x_*`), fork hygiene (`state_fork_skip`,
  `state_cow_own`, `mm_fork_idle`), `state_dirty_drop`, `state_par_settle`, `state_pool_prefault`;
- snapshots (node/snap_stub.tl, with node/snap.tl's buffers for node/val_glue.tl); eth_getProof
  (node/rpc_proof_disk3.tl: unavailable) and its history (`sfh_*`: not linked);
- `prestate_config`, `prestate_bloat_presize`, `sf_file_size` (sizing for in-memory loads), a TEMPOSB dump
  on the F line (import it into a datadir first), `st_back` (no ST_BK_WARM).

## 7. Next steps

1. Measure on the bench box (the W1 lead's): `STATE_FILES=disk3 sh scripts/harness/pack.sh OUT` packs a
   bundle with the V2 datadir tool (Store Format 3), then `TL_FRONT_DISK3=<bundle>` with scripts/storage's
   import, load and buildbench as for disk2. The front sets TL_SPLITVAL=1 for any v2 bundle (section
   3.1).
2. The W2 write log (section 4); the expiring-nonce miss answer (section 9) and batched probes
   (section 5) landed.
3. Admission prefetch over the shared table (d3pf); the forked readers landed (section 3.1).
4. WAL pre-write landed (store/v2_wal.tl `v2w_prewrite`, store/v2_wal_file.tl `v2wd_prewrite`;
   TL_V2_PREWRITE=1, which the front sets for v2 bundles): a WAL without an id has both halves written
   with zeros and synced before its id is, so a crash leaves it to be written again and recovery stops at
   the zeros (no magic) as at unwritten blocks. Smoke on the hosted Hand, 4 KiB records each synced:
   458-511 µs appending into fallocated blocks vs 135-205 µs over pre-written ones.

## 8. Tests

- tests/store/v3_rt.sh: the table alone against a model (store/drivers/v3_rt_dst.tl: fills, reads, writes,
  destroys, checkpoints and reverts, seals, aborts, drops, commits, evictions with tiny budgets and tiny
  indexes, overlay lists checked against the model), 8 fixed seeds, two long runs, 32 rotating seeds;
  canaries 1-3 (a read ignores the wipe, a revert keeps versions, eviction drops dirty entries) each caught.
  Forked readers (the driver's 4th argument): a reader process hammers `v3t_rd_a`/`v3t_rd_s` on random
  keys, keeping each view for up to 64 reads, while the owner commits, evicts and reuses entries with
  spins inside each change (`v3t_slow`); every commit first writes its committed state into a shared ring
  of epochs (the store, whose epoch moves before the table's, as `v2_finalize` does), and every value the
  reader takes, resident or from the store, must be the ring's state at the epoch it pinned. Seeds
  1..8, a 60,000-step run and a rotating seed; canaries 4 (the seqlock ignored) and 5 (a miss trusted)
  each caught. It caught the first miss rule (no eviction since the pin and the newest evicted stamp at
  most E), which missed that the store finalizes a destroy of slots never resident before the table
  commits it.
- tests/bugrev/d3_has_storage_top: a path walk that started at the open block alone (found in review
  before landing) put back; tests/node/state_disk3 must catch it.
- tests/node/state_disk3/run.sh (GROUP=disk): STATE_FILES=full against disk3 through
  drivers/node_state_disk.tl's overlay workload: every G, E, R and C line alike per seed, the store's root
  after every commit the head's, SIGKILL early and late then reopen and a second workload, eviction under
  TL_V3_RT_MIB=1, restart against the v1 disk node's commits, and without slot preimages (alike: disk3
  needs none), and at least 40 of the 48 pipelined blocks finalized from their kept roots (48 in every
  seed run).
- The whole validator builds: `STATE_FILES=disk3 sh scripts/node-devnet/build-validator.sh seed/tlc OUT`;
  scripts/scorecard.sh builds the disk3 seam beside disk and disk2.

## 9. The expiring-nonce ring and seen set (disk2's v2q, 29247689)

disk2 holds the Nonce precompile's ring (3,000,000 slots by index) and seen set (seen[h] for every h in
the ring) resident in node/state_disk2_hot.tl over store/v2.tl's generic `v2q_*` (an open-addressing table
of hashed slots naming value entries, and `v2q_scan`, which fills it in two passes over the owner's pages,
~6 s on bloat10gf, in a forked builder). It answers record-table MISSES on the owner with the store's view.

- **It fits disk3's model as a miss answer, not as the state.** disk3's version chains, overlays and
  journal hold every pending write of those slots as they hold any slot's; a miss is by construction a key
  no pending block wrote, whose answer must be the finalized value, which is what v2q's tables hold. So
  `d3_slot` can ask them before `v2_slot` (one probe of a resident table instead of an index search, a
  page read and a decode), and the answer becomes the entry's committed value as any fill does. Reading
  ring/seen slots from v2q directly on every read (bypassing the record table) does not fit: v2q has no
  versions, so a pending block's write, a revert or a fork switch would not be seen.
- **What cannot be linked as is:** node/state_disk2_hot.tl reads store/state.tl's records (`st_sfind`,
  ST_A_SIZE spans), disk2's reader (`sd2r_*`) and eviction (`sd2e_*`); disk3 links none of them. The reuse
  is the store half (`v2q_find/get/put/del/scan`, unchanged) under a disk3 binding of about the same
  size: the forked builder over a reserved reader slot (`v2e_reserve`, as disk2), the miss answer in
  `d3_slot` for the Nonce owner, and the sync. The sync is simpler than disk2's `sd2h_sync`: a committed
  value only leaves the table at an eviction, so the eviction of a Nonce-owner slot entry writes that
  entry's committed value into v2q's table (`v2q_put`/`v2q_del` for seen, the ring value for ring[i])
  and nothing else is needed.
- **Memory:** v2q's tables are ~410 MB beside the record table; held instead as 6M v3_rt slot entries they
  would take ~1.06 GB, so the v2q tables stay the cold tier and the record table keeps only what was read.
- d3pf: ring and seen keys answered by v2q need no prefetch.

**Landed** (node/state_disk3_hot.tl, `d3h_`): `d3h_open` at `sb_store_load` forks the builder over a
`v2e_reserve` slot (finalized layers only, `v2e_finonly`; it dies with the node); `d3_slot` asks
`d3h_answer` before `v2_slot` (seen-table hits, ring[predicted or visible pointer], the absent seen
slot of the ring slot just answered); `d3_idle` runs `d3h_sync` before every `v3t_evict` (the
committed pointer then to now: each ring slot's committed value and the seen slots of the hashes it held
and holds, from the entries, `v3t_scommitted`) and `d3h_after_evict` after it (a ring that may have come
round is read again here, kept layers popped first); `d3h_commit` in `d3_commit1` drops the tables at a
committed destroy of the precompile (off 12: no chain makes one, the differential workload does: it was
the one wrong answer the check mode found, before this landed). TL_D3H_CHECK=1 reads every answer from
the store too and halts (75) on a difference. tests/node/state_disk3/run.sh: a store whose precompile
holds a ring that came round (nonce_dump.py), the workload's check_and_mark (the driver's nonce
argument) and a 1 MiB budget: alike with the check mode on and ring and seen answers given, and alike
with destroys of the precompile.
