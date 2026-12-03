# NDB: the Nonce precompile's storage in its own database (TL_D3_NDB)

*Status: on by default under the stager: TL_D3_NDB defaults to 1 with TL_D3_STX=1, r3 on and its workers (TL_D3_R3_W not 0), and to 0 otherwise; TL_D3_NDB=0 turns it off. An explicit TL_D3_NDB=1 without r3 and the stager is refused. The first NDB open of an ordinary datadir copies the precompile's slots out of v2 and sets the superblock's flag, after which the datadir opens only with NDB on.*

The Nonce precompile (0x4e4f4e4345 00..) holds the expiring-nonce ring (3,000,000 slots from T11, 300,000
before), its pointer, the seen set (seen[h] for every h in the ring) and the 2D nonces (slot 0's mapping). Under
disk3 today they are v2 slots of one owner: every merge rewrites that owner's run whole (TL_V2_NRUN,
`v2_rewrite_run`: about 78k pages a merge at 75 GiB, 87-89% of a merge's FS pages before NRUN), r3's shared
workers hold and hash its trie beside every other trie, and node/state_disk3_hot.tl (d3h) keeps a resident copy
of the ring and seen set in front of v2 as the owner's miss answer.

Its size is bounded: at most 3,000,000 ring slots and as many seen entries (plus the pointer and the 2D nonces),
about 410 MB in v2q's tables. The entries stay in the state trie (consensus with Rust tempo 1.19.0). NDB changes
only where the node keeps them:

- **(a) A store of its own.** The owner's finalized slots live in a resident table (store/ndb.tl, `ndb_`) with
  its own WAL (`ndb.wal`) and checkpoint (`ndb.ckpt`), never in v2's staging, layers, pages or merges.
  `v2_rewrite_run` never runs for it; v2 keeps the owner's account, whose storage root is given.
- **(b) A root engine of its own.** A forked relay (store/ndb_r3.tl, `ndr_`) runs an r3 engine of its own (TL_NDB_W
  workers, default 4) over one account whose storage is the owner's trie, built from the table at the open as
  first writes (an empty provider: it never restarts or evicts, so it never asks the store); it forwards the
  owner's writes as they stream and posts one 32-byte storage root per close (r3's storage-root export). The
  same API over store/mpt_mem.tl (src-tl/tests/ndb_root.tl) is the tests' second implementation. r3 never sees the owner's leaves: `r3_slot` diverts them (store/r3.tl, the
  external owner, `r3_config_xown` mode Ext), and the NonceManager account leaf takes the posted root in phase 2.
  r3's side is built (docs/engine/r3.md "The external owner": the r3x_* seam, XROOT, R3_A_XR), with a model seam
  (store/r3x_model.tl) under tests/store/r3_dst.sh; store/r3x_none.tl links everywhere else.
  When the node's r3 restarts, the relay does not: `d3n_rebase` sends it the committed value of every owner slot
  the abandoned path wrote (or, when that path destroyed the owner, empties its trie and sends every nonzero cell
  of the table: `d3n_reseed`), and the entries the stager has not taken stream again. A catch-up over the
  stager's committed layers (TL_D3X_SETTLE=stream, store/v3_r3p.tl `v3p_catchup`) sends a committed destroy
  of the owner as the DEL alone (`r3_delacct_kept`: the relay already holds it) and marks the next close for an
  XROOT (`r3_xmark`), so the leaf takes the relay's root, not the pages' (tests/node/state_disk3/ndb_r3_restart.sh).
  A relay started again takes nothing a former one left (no spilled record, no dump request).
- **(c) Versions through the overlay.** Nothing answers from an unversioned table: the record table's version
  chains, overlays and journal hold every pending write of the owner's slots as they hold any slot's; NDB answers
  only record-table misses, with the finalized value, and forked readers at an older epoch get that epoch's
  value from the table's version chains.
- **(d) Crash consistency.** A checkpoint is written by the merge child that flips the superblock, at that
  merge's block M, and the superblock names it (generation, block M, the storage root at M, the NDB WAL position
  after M). Restart loads the checkpoint the superblock names, refuses one whose block or root differs, replays
  NDB's WAL up to v2's recovered head B, and refuses unless the root worker's root at B equals the storage root
  in v2's NonceManager account at B.

## Data path

```mermaid
flowchart LR
  L[validator L: record table] -- r3_slot owner diverted --> NR[NDB root worker: mpt_mem trie at r3's position]
  NR -- root N, shared word --> R3[r3 phase 2: NonceManager leaf]
  L -- d3x entries: owner slot ops --> S[stager]
  S -- WAL record, fdatasync before v2's --> W[(ndb.wal)]
  S -- apply at epoch E --> T[(NDB table, shared, versioned)]
  S -- v2_finalize_given: account + given root, no owner slots --> V2[(v2)]
  V2 -- merge child at block M --> C[(ndb.ckpt at M)]
  T -- miss answers: newest --> L
  T -- miss answers at E --> RD[forked readers]
```

## The table (store/ndb.tl)

One MAP_SHARED | MAP_NORESERVE mapping made at open before any fork: a header page followed by the reap queue,
2^24 cells of 80 bytes (hashed slot, value, stamp, previous version) in open addressing with linear probing, and
a version arena. TL_NDB_KCELLS (Ki cells, a power of two from 64 to 16384, default 16384) uses fewer of the cells, so a
test's network of small validators keeps 128 Ki cells (10 MB) resident instead of 1.25 GiB; the fill limits and
the sweep scale with it, a checkpoint holding more live keys than it allows is refused, and any other value stops
the node at open. The writer is the stager (L before the stager forks, at open). A write at epoch E (L's commit
count of that block, carried in the d3x entry) appends the cell's old (value, stamp, prev) to the arena, then
sets the value, stamp E and prev, under the cell's seqlock word. A zero value is a version like any other. L
reads the newest value (every key it misses was last changed at or before the stager's DONE, the record table's
eviction limit); a forked reader at E walks prev to the newest version at or before E, and refuses (pin newer)
when the chain leaves the 2^21-version ring or E is more than NDB_R (16) epochs behind the epoch applied. A
second write of a key in one epoch changes the value in place and leaves the cell's word as it was, so a reader
whose copy straddles it would not see the change in the word; no reader can take that value, though: readers ask
for an epoch already published, the writer writes the next one, so a cell stamped with it sends them to the
versions, which an in-place write leaves alone. The
table never halts: a full table or a failed write is an error the stager turns into its stop.

Dead keys leave the table. One seen key is born and one dies per expiring-nonce transaction, so a zeroed cell
that stayed would fill the table (the first 75 GiB smoke stopped at about 1.5M transactions). Every write of a
zero pushes (hashed slot, epoch) onto a FIFO of 2^21 entries in the shared mapping. After each block's publish
the stager calls `ndb_reap(E)`: it pops every entry whose epoch z has z + NDB_R <= E and, when that key's cell
still holds zero stamped z (not written since), deletes the cell by backward shift (the later cells of its
cluster whose home allows it move up into the hole; no tombstone). A removed key was zero at every epoch a reader
may still ask for, so absent answers it; its versions stay in the ring unreachable. Live cells stay near the
live keys plus NDB_R epochs of zeroings: at most 85% of the cells (14.26M) hold a key, room for the expiring-nonce
ring and its seen set at 3M keys each with 100k zeroings an epoch (tests/store/ndb_scale.sh). A zero with no queue
entry (a wipe queues none; a full queue loses one) sets the sweep's epoch: once it is NDB_R epochs old the reap
sweeps every cell and deletes each zero stamped NDB_R or more epochs back (`ndb_sweep`), so neither leaves cells
behind.

Moves change where a key is found, so they run under a generation word in the header: odd while a step of at
most 256 removals moves cells, even otherwise. Probing readers (`ndb_get_at`, so `ndb_get` too) read it before
their probe, waiting while it is odd, and after it, and probe again when it changed. A scan of every cell (the
checkpoint's `ndbc_write`, in the forked merge child while the stager runs on) would miss a live cell moved from
an index it had not reached to one it had passed, so it reads the generation at its start and fails with 2 (no
checkpoint this generation, as when a version is gone) when it moved by the end; and `ndb_ck_start` marks a
header word with the clock before the scan and clears it after, while which `ndb_reap` defers its queue. A mark
older than 30 s (a child that died) is ignored, and so is any mark while the queue is past 7/8 full: then the
scan fails and a later generation checkpoints. The root workers' base scan (`ndb_base_at`) runs at open, with no
reap. The old reuse in place (a new key taking over a cell zeroed NDB_R epochs before when its probe met it) is
gone: removal makes it unneeded. A destroy of the precompile (`ndb_wipe`) zeroes every key at once; past the
queue's 2^21 entries the rest are counted as lost and keep their cells until written again.

tests/ndb_dst checks it against a model with keys whose homes share 65,536 cells (long clusters, so removals
move cells): 2,000 epochs churn about a million keys with the live cells bounded, a forked reader checks every
read while reaps move cells, a checkpoint at half way is written with reaps paused while the writer runs on, an
unpaused one is refused when the generation moved, and a restart from the first plus the WAL (reaping as it
replays) matches the model. Canary 4 (readers and scans ignore the generation) is caught.

## The root workers (the tests' src-tl/tests/ndb_root.tl; the node's store/ndb_r3.tl is the same API on r3)

W workers (TL_NDB_W, default 4, 1..16) share the trie by first nibble: worker w owns the nibbles x with
(x * W) >> 4 == w (r3's partition) and keeps one mpt_mem trie per owned nibble over the 63-nibble suffix of its
keys, so each subtrie's root node is the full trie's node at depth 1. `ndr_init()` maps one MAP_SHARED area
before any fork (a global page: the error word, a gone word, the started count; per worker a region of control
words (head, tail, sleep and wait words, its pid, its sequence word, its counters), 64 result entries at bn % 64
and a base entry, and a ring of 65,536 fixed 64-byte records with a kind byte each: PUT hashed slot + value,
CLOSE bn, WIPE, STOP) and reads TL_NDB_W, TL_NDR_FLUSH (a worker's hash-ahead interval, default 8192 / W; 0: at
closes only) and TL_NDR_CAN (1: every 7th root posted a bit off). `ndr_start(src, n)` forks the workers (the
producer's large private mappings left out of them, but the one at src); each scans the seam
`ndb_base_at(i, hs_out32, val_out32)` for i < n, inserts its nibbles' pairs and posts its base entry
(`ndr_base_root`). The producer appends with `ndr_put(hs32, val32)` (zero deletes) to the key's worker, and
`ndr_wipe()` and `ndr_close(bn)` (in order) to all of them, waiting on a worker's tail when its ring is full.
At a close a worker posts per owned nibble empty, or the hash of the subtrie's root node (never under 32 bytes of
RLP, so the reference a branch holds) and its single root (the full trie's root were that nibble alone: a leaf or
extension with the nibble put before its path, a branch under an extension of the nibble). Any process forked
after `ndr_init` reads a root with `ndr_root(bn, out32)`: it waits for every worker's entry (polls, then a futex
sleep on the first missing worker's sequence word; NdrErr.Old once an entry holds a later close's, NdrErr.Dead
when a worker died) and combines them: no nibble the empty trie's root, one its single root, more the hash of the
17-item branch of their references. A dead worker stays a zombie that only its parent (the producer) can tell from a
live one, so r3's producer asks the seam `r3x_dead()` (`ndr_dead`, which reaps it and posts the death) while it
waits on its own workers: an r3 worker waiting in `ndr_root` then gets NdrErr.Dead and the root fails with R3Err.Ext
instead of hanging (tests/store/ndr3_kill_p2.sh). `ndr_stop()` ends them; `ndr_stat` gives their counters. tests/store/ndr.sh
checks every root against store/mpt.tl's root of the same slots from scratch at 1, 2, 4 and 16 workers (tiny
tries too), and its canary.

## Durability

- **WAL**: per finalized block, the stager appends (block, epoch, the owner's slot ops as (hashed slot, value),
  the storage root after the block, checksum) to ndb.wal and fdatasyncs it before v2's record for that block, so
  NDB's durable head is v2's or one block ahead, never behind.
- **Checkpoint**: on every TL_NDB_CK-th generation (default 8; and when the WAL's live records pass half its ring)
  the merge child writes every nonzero (hashed slot, value) at its block M to <state>.ndbc0 or .ndbc1 (by the
  generation's parity) with its block, root and checksum, at the child's start (ndb_ck_start: the table is then
  within NDB_R epochs of M; reaps wait while it scans), fsyncs it, and its flip names it in the superblock (ndb_ck_merge: generation, block,
  root, WAL seq and offset after M). Between checkpoints the superblock carries the last one forward.
- **Restart**: v2 opens and replays its WAL to B (the owner's storage root of each record from the record header's
  given root, never from slots). NDB loads the checkpoint the superblock names (refused, "ndb refused at open",
  when its header block or root differs from the superblock's: TL_NDB_CAN=1 writes one a block off, which must be
  caught), replays the WAL's whole records in order up to the last that names B and drops those after it, and
  forks the root workers over it; their root must equal v2's NonceManager storage root at B (refused otherwise).
- **First open of a datadir**: the table is built from v2's pages of the owner (`v2_slots_iter`), and
  checkpointed at the superblock's block before the first block runs. From then on v2's run for the owner is
  never read or merged again.

## v2's side (store/v2.tl, the external storage-root owner)

- `v2_xown_arm(hk32)` before `v2_open` names the owner. A superblock with the NDB flag (word 104 bit 2, the owner
  at 208) opens with it external from recovery on; one without keeps it ordinary until `v2_xown_now()` (the first
  NDB open: after recovery and `v2_given_settle`, before any block is staged), which makes it external and every
  later superblock carry the flag. A flagged datadir opened without that owner armed is refused (21).
  `v2_xown_on()` says which; `v2_config_xown(hk32)` is arm and now in one (the tests).
- External, staging a slot of the owner or handing a bucket record of its trie is refused (36). Its storage root
  is only ever given: `v2_xown_stage(addr20, hk32, root32)` stages its account as it is but for that root (a block
  that changed only its storage still re-commits its leaf); `v2_root_pending` and `v2g_fill` (after the srs
  records) put it in, a merge (`v2m_plan`) takes the newest merged layer's, each WAL record carries it in its header
  (144 flag, 152 owner, 184 root; both encoders) and recovery gives it back from there. Records without the flag
  replay as before. Disk2's pipelined and sealer restaging (`v2_stage_layer`) refuses a layer holding the owner.
- The superblock's checkpoint fields (144 generation, 152 block, 160 root, 192 NDB WAL seq, 200 its offset) are set
  with `v2_sb_ndb_set`, written by every later superblock, read with `v2_sb_ndb(k)` / `v2_sb_ndb_root`, taken over
  at a merge's adoption, and made durable at once (first open) by `v2_sb_write_now()`. The merge calls
  `ndb_ck_merge(block)` before its flip (store/ndb_ck_none.tl: 0); nonzero fails the merge, fields unchanged.
- tests/store/v2_dst.sh and v2_kill.sh run the driver with `TL_V2_DST_XOWN=1` (external from the start) and `=2`
  (the first NDB open half way); canary `TL_V2X_CAN=1` (a merge roots the owner from its pages' record) is caught.

## Status

Baseline counters (TL_D3_R3_STATS > 0 and TL_D3X_LOG=1): the r3: line's nx=records/apply ms/nodes hashed/hash ms
(the owner's share of r3's workers), the stager's X n= line's wal= (the block's WAL record bytes), wsl= (its
slots) and wns= (of them the owner's), beside X mstat's nonce_ fields (its merge pages).

Baseline (main 2987a0bd2 with these counters; xe over disk3, bloat75gf, 150k offered, CPUS=0-7, MEM_CAP=24G,
TL_D3_R3_PROV=3; m4-metal-large, gate 4,060 MHz; N=1, 15.38M transactions): 98,540 tx/s cold. Per transaction the
owner writes 3.00 slots: 312 of the WAL's 358 B, 873 of the merges' 1,388 B of pages written and 873 of their
1,259 B read; its run (about 76k pages) is rewritten whole every merge (38% of merge time); in r3 it is 87% of the
records applied and 53% of the workers' apply and hash time.

Smokes at 75 GiB (bloat75gf, the same load, TL_D3_R3_PROV unset, N=3 interleaved with TL_D3_NDB=0):
- The first: every TL_D3_NDB=1 run stopped after about 1.5M transactions with the table full (zeroed seen keys
  kept their cells), and the mpt_mem root workers cost about 12 us of CPU per write, stalling the leader on
  their ring. Dead cells are now removed by backward shift NDB_R epochs after they die, and the root is
  r3's own engine (store/ndb_r3.tl).
- The second (r3 relay, reaping): every run went the whole way; merge pages written 214-226 B/tx against
  1,355, read 108-113 against 1,233, WAL 49 against 360 B/tx, the shared r3 workers 2.7-2.8 against 14.1 us/tx,
  shmem peak 8.9 against 13.9 GB; warm 83,160 / 82,633 / 84,318 tx/s against 71,398 / 71,714 / 72,122 (the
  control's nonce-table syncs stall it), cold 76,494 / 78,593 / 78,925 against 85,439 / 85,668 / 84,000: x3's
  nonce hooks (its clean-ring token, the owner resident, the ring dump) had no NDB answer, so the leader read
  the ring itself. They have one now (xe/xe_nst_d3.tl): cold rose to 134,718 tx/s in the next run.

The 5-minute run at 150k offered (bloat75gf-rich, xe over disk3, DURATION=300 PHASES=cold, CPUS=0-7
MEM_CAP=24G, every switch at its default but TL_D3_NDB; m4-metal-large, gate 4,061 MHz; N=3 interleaved, not
replayed: that dataset has no Rust base yet):

| | TL_D3_NDB=1 | TL_D3_NDB=0 |
|---|---|---|
| transactions in 300 s | 43.50M / 43.62M / 43.48M | 15.99M / 16.05M (the third cut at 204 s, past its cliff) |
| tx/s per 30 s window, 30 to 270 s | 143.8k to 153.1k in every window | 87k to 103k up to 150 s, then 33k to 35k, then 3k to 6k |
| finalizations over 1 s after warm-up | 0 / 0 / 0 (longest 272 / 278 / 291 ms) | 73 / 70 (from block 523 to 525 on; longest 6.1 to 6.4 s) |
| anon + shmem peak (of the 24 GiB cap) | 18.7 GB (72.7%) | 22.4 GB (86.9%) |

The control's cliff is the nonce tables' sync on L (node/state_disk3_hot.tl d3h_sync); under NDB the tables are
off (d3h_off 13) and nothing replaces the sync: the stager applies every committed write of the owner into the
table before the record table may evict it.
