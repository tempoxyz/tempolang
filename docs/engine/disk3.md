# disk3: the layer-2 backend over a resident record table

Owner: W1 (engine swarm). Status: M2a (5b9b57cf): roots through
W2's r3 by default with finalization taking r3's roots and bucket records (section 4), admission prefetch on
in v2 bundles (section 5), the expiring-nonce ring resident; matches STATE_FILES=full root for root
(tests/node/state_disk3). Numbers from the hosted Hand are smoke only.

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
| src-tl/node/state_disk3_r3.tl | roots through W2's r3 with TL_D3_R3=1 (`d3s_*`, checked; section 4) |
| src-tl/node/state_disk3_pipe.tl | the pipelined node's store interface, `pp_st_*` (`d3p_*`, checked; section 10) |
| src-tl/node/state_disk3_stx.tl | the stager: a forked process that owns datadir v2 with TL_D3_STX=1 (`d3x_*`, checked; section 11) |
| src-tl/store/v3_r3p.tl | r3's provider over datadir v2 (`v3p_*`, checked; section 4) |
| src-tl/node/state_disk3_kid.tl | the forked build child's store side: arm, claim, base preload, ovl_dump/ovl_load (`d3c_*`, checked; section 12) |
| src-tl/node/state_disk3_par.tl | verifier workers' store side: N reader slots, hands (the path's base), claims, per-block begin/end for persistent workers, the kill rule (`d3w_*`, checked; section 14) |
| src-tl/node/state_disk3_xe.tl | the cold tier of the execution engine xe: fills, hand-backs, r3 streaming, block ranges to the stager (`d3_*`, `xc_*`, checked; section 13, [state_iface.md](state_iface.md)) |
| src-tl/node/state_disk3_stub.tl | the rest of the validator's symbol set, stubbed (section 6) |
| src-tl/node/rpc_proof_disk3.tl | eth_getProof unavailable (section 6) |
| node/sources.sh `STATE_FILES=disk3` | v2's store files + v3_rt.tl + the backend; mpt.tl first, as disk2 |

The store is datadir v2 as is (Store Format 3, state.v2, its WAL, delta layers, merger and import), so the
V2 datadir tool imports for disk3 too.

## 2. The record table (store/v3_rt.tl)

- **Entries**, one per account (224 B) or slot (160 B), in MAP_SHARED | MAP_ANONYMOUS | MAP_NORESERVE
  slabs mapped before anything forks (MADV_HUGEPAGE asked for, but shared anonymous memory is shmem, which
  the kernel backs with huge pages only under transparent_hugepage/shmem_enabled, "never" on the bench
  box: docs/PERF.md's THP rows), found through bucketized cuckoo indexes (below: "The index") of
  `tag << 32 | entry` cells keyed by a seeded hash (below, "Seed and overflow") of the RAW key (addr20; addr20 + slot32): a hot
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
  along any path. A committed wipe zeroes the committed value of every slot entry of the account that
  holds a non-zero one. Each account entry counts those (`v3t_anz`, word 216 while live, kept at every
  write of a committed slot value and every slot eviction: `v3t_snz_mv`), so a wipe of an account whose
  count is 0 reads nothing, and otherwise `v3t_wipe_scan` scans the slot slab until it has zeroed that many.
  xe's hand-back of a slot (`v3t_xo_rel_s`, under `d3_release`'s instruction budget) writes the committed
  value without the count, so xe's mark of a slot entry makes its account's count unknown
  (`V3T_ANZ_UNK`) until the account entry is evicted: a wipe of such an account scans the slab whole, as
  before the count (canary 19, a mark that leaves the count known, fails tests/store/v3_rt.sh).
  Every destroy EIP-6780 allows has count 0: the account was created in the same transaction, so its
  storage was empty (EIP-7610), as is an empty account EIP-161 deletes. Before the count the scan ran
  whenever the account had any slot entry, and d3_slot fills one for a zero answer too, so a create,
  SSTORE and SELFDESTRUCT in one transaction scanned the slab at its commit: ~10 ns an entry on the
  hosted Hand (store/drivers/v3_rt_bench.tl mode 12, min of 16: 9.6 ms at 1M entries, 42 ms at 4M,
  157 ms at 16M, 538 ms at 32M with a 1.1 s average; 2-3 s extrapolated at 100M). With it: 2.2-3.8 us
  min at 65,536 to 32M entries. A wipe of an
  account with committed non-zero slots (mode 13: not reachable under EIP-6780 except an empty account
  holding storage) still scans: 45 ms at 4M. tests/store/v3_rt.sh checks the counts against the slab at
  every full check (kind 37; canary 20, an uncounted slot, fails), and that a destroy's commit over 4M
  slot entries (DESTROY_N) costs at most 4x one over 65,536 plus 50 us (canary 18, a scanning wipe,
  fails). Slot reads look at the account only while some live version carries a wipe (`v3t_nwipe`).
- **Seal** keeps the open slot; **drop** unlinks a slot's versions and its descendants'; **commit**
  (`v3t_commit1`, a child of the head) collapses its versions into the committed values, re-parents its
  children to the head and drops every other subtree of the head. Slot versions are collapsed, unlinked
  and freed in one walk, the next version's entry asked for ahead and an account's storage mark written
  once per run of its slots (TL_D3_CFUSE=0: the two walks before; xe over disk3 on the bench box, 150k
  offered at 10 GiB, N=3: `d3s_commit1` 0.38 -> 0.20 us/tx on L).
- **Eviction**: CLOCK over clean entries only (no version; an account no slot entry names), between
  blocks, down to TL_V3_RT_MIB (default 8192 MiB, or under a memory cgroup a sixth of its memory.max
  when less, at least 1024: 4096 at MEM_CAP=24G, read at open from /proc/self/cgroup, node/state_disk3.tl
  d3_env_mib; 1/8 accounts, 7/8 slots). The budget is soft: the hard cap
  is 3/4 of the index cells (at least 2^20 of each kind). A pass walks the over-budget kind's slab at
  most twice (the first round clears reference marks) and walks past pinned entries: a version, the xe
  mark, a stamp at the stager's limit (`v3t_evict_lim`), or, for an account, slot entries naming it. The
  latest pass's pinned entries, each counted once, go on the memory line. A pass that ends over budget
  left only pinned entries and ones referenced since, so the idle pass (`v3t_evict_idle`, d3_idle's)
  skips while the epoch, the limit, xe's hand-backs, the versions, the entry counts and the budgets are
  what they were after it, rather than walking both rounds again between every two blocks; a hit's
  reference mark is not in that signature, so such an entry waits for the next commit's pass. Nothing
  holds the block path back over budget: the table's only pinned growth is the open and sealed blocks'
  versions, xe's marked entries and the stager's lag, which d3_idle already moves on (`d3x_advance`)
  before a second pass, and past the hard cap a fill halts (exit 95).
- **No first-touch faults on the block path** (`v3t_populate`, `v3t_ahead`). On 4 KiB shmem pages every
  first touch of a page is a fault that zeroes it, and a fresh slot entry touches a random page of the
  index (1 GiB of cells at the default budget) and the next page of its slab: W5's bench-box profile had
  the expiring-nonce mark's misses dominated by those faults in `v3t_sfind`. `v3t_init` (the owner,
  before anything forks, so the pages are in the owner's page tables) populates both indexes whole (the
  cells the budget sized: `acap` and `scap` × 8 bytes), the header and the journal's first 16 MiB with
  MADV_POPULATE_WRITE (Linux 5.14; on an older kernel one word per page is written with its own value),
  and `v3t_ahead` keeps each slab a window ahead of its high-water mark present (64 MiB of slot entries,
  16 MiB of accounts and of each version slab; topped up when less than half a window is left), at
  `v3t_init` and between blocks (`d3_idle`). TL_V3_RT_POP=0 turns it off (A/B). TL_V3_RT_POP=2 (default 1,
  until a box A/B) also populates the account and slot slabs to their budgets at the open, `v3t_pop_budget`
  (at the default budget most of the 10 GiB: the bytes the table is evicted back to anyway), so the
  windows are not topped up between blocks, on L, until the table outgrows its budget; the L line's
  pop_mib= counts the MiB populated so far. Hand smoke
  (tests/node/state_disk3/nonce_bench.sh, 100k-hash ring, 40 blocks of 2,000 marks, default budget, N=3
  interleaved): the validator's minor faults during the marks 3,973 per block -> 2, execution 22.1-31.0
  -> 16.1-16.2 µs per mark (the marks read seen[new] from the store here: no side table).
- **A probe's cost** (store/drivers/v3_rt_bench.tl; this Hand, a VM whose TLB misses cost more than the
  box's, 2-4M slot entries of 16 owners, ratios only; measured on the linear-probing index before "The
  index" below): a hit is two dependent misses, the home index cell and
  then the entry, 326-475 ns; a miss is one, 128-245 ns (the cell's tag rejects every other key's cell
  without touching its entry); a batched hit (`v3t_sfind_many`, groups of 16) 118-188 ns; a
  cached table (4,096 entries) 22-67 ns a hit, so the table's cost is its misses, not its code. A key cannot
  be checked and read in one line: an entry's key and value are 84 bytes, and a fingerprint in the cell would
  only be a hint, so a hit keeps its two misses unless its probe is batched (`v3t_sfind_many`,
  `v3t_shome` / `v3t_swent`) or the cells are on huge pages (below).
- **The probe's machine code** (d3probe, 2026-11-28; on the linear-probing index, before "The index"
  below). `v3t_sfind`, `v3t_afind`, the fill walks
  (`v3t_sslot`, `v3t_aslot`) and the batched probes' warming loads read the index and slab straight from
  their span globals (`v3t_six`, `v3t_aix`, `v3t_sslab`, `v3t_aslab`: one `v3t_shm` of a constant size each,
  docs/ARCHITECTURE.md "Span globals"): the cell index is masked to the index's largest size
  (`i & (cap - 1) & (V3T_SIXMAX - 1)`: the second mask changes nothing, since cap is a power of two at most
  that, but bounds it for the checker), the entry index is guarded once (1..V3T_SMAX, else the halt the
  accessor made), and the key's words are loaded once, before the walk. The checker proves every load,
  so tl0c emits no bounds or halting check for them: the accessors `v3t_sixc` / `v3t_s` / `v3t_r` and
  `mpt_sl` each carried their own (about 40 instructions a cell and again per key compare). An address's
  last four bytes are read as `load64(addr + 12) >> 32` instead of `pf_r32(addr, 20, 16)`, whose inlined
  body tl0c does not fold for constant arguments (both its branches, ~40 instructions, ran every
  hash). Instructions per probe (perf stat instructions:u over 1M and 3M probes of the bench's
  single-loop mode, 200k entries, the key's own making subtracted): hit 460 -> 265, miss 470 -> 274,
  batched hit (`v3t_sfind_many`) 880 -> 570. Cache-resident time (4,096 entries): hit 108-152 -> 53-75
  ns, miss 77-119 -> 19-29 ns; at 2M entries the walk is DRAM-bound and this Hand's load (12) hides it.
  What tl0c still emits on the hit path (the compiler's work, not this file's): an overflow trap
  (`add $k; jb`) on every proven in-span address (26 in `v3t_sfind`, where `[reg + disp]` would do);
  expression temporaries through push and pop and every let in the frame (54 frame references), with
  globals reloaded at each use; no constant folding of an inlined helper's branches; every call's
  prologue saving eight registers and the call-depth count (about 20 instructions, paid for
  `v3t_shash`'s call); the loop's fuel counter in memory. A hit stays two dependent loads (the cell
  names the entry); the entry's seven key words are independent loads off one base.
- **The index: bucketized cuckoo hashing** (W1 v3idx, 2026-11-29; store/v3_rt.tl, the comment above
  `v3t_tag`). It replaced linear probing, whose probes were bounded only by a probe limit of 1,024 cells
  (`@insns` `v3t_sfind` 175,300, `v3t_afind` 135,287 on main before it), so a probe's static bound was ~600x
  its cost. Each index's cells (cap, a power of two; the same memory as before) are cap / 8 buckets of one
  64-byte line: cell 0 the header (bytes 0-6 the fingerprints of lanes 1-7, 7 bits of the tag with bit 7
  set, 0 an empty lane; byte 7 the spill count: keys of this home living in their other bucket, sticky at
  255), lanes 1-7 `tag << 32 | V3T_CALT | entry` (the tag the hash's high 32 bits with bit 31 set, never
  0; V3T_CALT, bit 31, a cell in its key's other bucket). A key lives in its home (the hash's low bits) or
  its other bucket (`v3t_alt`: the home xor an odd offset from the tag alone, partial-key cuckoo hashing,
  so a cell moves without reading its entry). No bucket holds two cells of one tag: a fill takes the other
  bucket then, and takes an overflow cell (below, "Seed and overflow") when both hold one or no move path
  frees a lane. So a probe reads at most two buckets and compares at most one entry's key in each, by
  construction, then the overflow only while it holds entries: the home's header, the lanes
  whose fingerprint matches by word ops (`v3t_lcand`: their cells' tags, all in the one line), one entry;
  the other bucket only when the home's spill count is not 0 (a miss of a key whose home spilled nothing
  reads one line). `@insns` in the disk3 validator's builds (disk3, PIPE_PROPOSE, D3_XE=1 and D3_XE with
  PIPE_PROPOSE all alike; v3idx2, 2026-11-30): `v3t_sfind` 5,661 and `v3t_afind` 3,961 (175,300 and 135,287 on
  main before, bounds 95,152 and 68,770 there), of which the overflow walk (`v3t_sfind_st` /
  `v3t_afind_st`: V3T_STP = 64 cells, about 75 / 52 instructions a cell) is 4,847 / 3,311 and the two buckets
  the rest (~810 / ~650, the shash's 96 included); the fill's search without moves `v3t_ix_free` 1,343 (the linear
  walks `v3t_sslot` / `v3t_aslot` were 26,672). The overflow's share is its 64-cell probe: a probe of it costs
  nothing while it is empty (one compare of its count). A fill takes
  the home's first free lane, else the other bucket's (the home's spill count one more first), else frees
  one by moving cells along a breadth-first path (`v3t_ix_move`: the first 16 nodes expanded, so at most
  two moves from the key's two buckets, three from one), the path's last cell first, so every key stays in
  some cell all along, inside the index's **move sequence** (header word 16, odd while cells move; it was
  eviction's, whose backward shift moved cells): a lagging forked reader (`v3t_rd_lag_ok`) probes only
  while it is even and unchanged, since a reader that read a header before a move may miss its key, as a
  backward shift could hide one. A delete (eviction) clears its lane's fingerprint, then the cell, and
  moves nothing, so eviction no longer touches the sequence. The hard cap stays 3/4 of the cells (6/7 of
  the lanes). v3_rt_bench mode 8 at 2^24 cells filled to the cap (12,582,912 entries): no fill refused,
  11.8% of the keys in their other bucket, 33.6% of the buckets with a spill count, 3.8% of the fills moved
  cells (478,558 fills, 478,949 cells: nearly every path one move); buckets by lanes used 0-7: 1,808,
  12,406, 43,830, 103,460, 183,146, 260,265, 307,102, 1,185,135. The linear-probing index there: farthest
  cell 216 from its home. Simulated (2^24 cells, the same hash mix): linear probing's farthest cell 13 /
  53 / 211 / 1,444 at loads 1/4 / 1/2 / 3/4 / 9/10, Robin Hood's 6 / 10 / 25 / 62; either bounded by a
  limit of twice that walks ~150 static instructions a cell (at a 1/2 cap: ~16,000 and ~3,000), and Robin
  Hood moves cells on most fills, so the cuckoo index won. instructions:u per probe (v3_rt_bench modes 1, 3
  and 4 slots, 5 and 6 accounts, the keys' making (modes 2, 7) subtracted, the difference of 1M and 3M
  probes, table MiB 64: 1,048,576 cells; N 262,144 / 524,288 / 786,000 for 1/4 / 1/2 / 3/4 of the cells;
  this Hand, perf_event instructions:u; v3idx2, both over main's seeded hash and overflow), linear probing
  -> cuckoo: slot hit 214 -> 248, 222 -> 248, 246 -> 252; slot miss 228 -> 236, 254 -> 237, 402 -> 250;
  account hit 132 -> 165, 139 -> 166, 165 -> 170; account miss 158 -> 171, 184 -> 173, 328 -> 186;
  batched hit (`v3t_sfind_many`, per key with its making) 649 -> 726, 656 -> 728, 680 -> 737; a fill
  (a miss, then `v3t_sfill`, the key's making included) 1,732 -> 1,861 filling to 1/2, 1,804 -> 2,120
  from 1/2 to 3/4 (keys in their other bucket and moves). The cost no longer
  depends on the load; a hit at low load pays ~26-34 more for the header and fingerprint step (tl0c's
  codegen: the gaps above). `v3t_shome_h` / `v3t_ahome_h` (the batched probes', the nonce feeder's and
  `v3t_sprefetch`'s warming load: every caller that warms ahead of a probe goes through them) read the
  home's header, prefetch the other bucket's line only when the home's spill count is not 0, and return
  the home's first fingerprint-matching cell, so `v3t_swent` warms the key's entry rather than the home
  cell's: `@insns` 90 (was 31, one cell load; now the header, the fingerprint match, the cell and the
  conditional prefetch), and `v3t_bwarm` 4,476 (was 4,213: its 16 keys each through `v3t_shome_h`), both
  up against the ratchet because the warming load now does the probe's first step.
  tests/store/v3_rt.sh checks each tiny index's structure at every full check (kind 31, `v3t_ix_bad`:
  every cell in its key's home or other bucket, the fingerprints and the spill counts), runs seeds with
  fills limited to 6 lanes a bucket (cells move) alone and under both readers, sends fills at 2 lanes to the
  overflow (every run passes, alone and under both readers), catches canary 15 (a move keeps its cell's flag and spill count) by a probe's wrong
  answer, runs its directed reads 0 and 5 on a fill's move (section 8), and checks at every resident
  probe that a fill of the key answers its entry (kind 35, bugrev/v3t_ovf_hit_miss: a probe that found its
  key in the overflow had left its miss recorded, so the next fill of that key made a second entry). The
  version walks
  (`v3t_avis`, `v3t_svis`,
  `v3t_awipe`, so `v3t_aget`, `v3t_aexists`, `v3t_sget`) are bounded by V3T_OV: a key has at
  most one version per live overlay slot, and `v3t_begin` refuses a block when all V3T_OV are taken
  (d3_begin answers IF_INVALID). A lower cap would refuse blocks whenever finality lags that many
  (state_full.tl keeps 1,024 overlays too), so it stays. The leaves carry `@insns` at today's static
  bound (a ratchet that only goes down): `st_seed_mix` 26, `v3t_ahash` 53, `v3t_shash` 102 (57 and 97 before the keyed hash), `v3t_mum` 23,
  `v3t_cp20` 42, `v3t_shome_h` / `v3t_ahome_h` 90, `v3t_swent` 34, `v3t_bwarm` 4,476,
  `v3t_avis` / `v3t_svis` 87,434, `v3t_aexists` 87,563, `v3t_aget` 88,709, `v3t_awipe` 123,839,
  `v3t_sget` 211,907. Targets: 60-80 instructions a probe once tl0c's codegen gaps above close, ~30 a
  hash, ~40 a one- or two-version walk.
- **Seed and overflow** (W1, 2026-11-29; over the cuckoo index v3idx2, 2026-11-30). The index hash is keyed
  by a per-process seed (store/seed.tl `st_seed64`, drawn from the kernel before the owner forks; header word
  40), and a fill both of whose buckets are refused (both hold a cell of its tag, or no move path frees a
  lane: `v3t_ix_slot`) takes a cell in a small per-index overflow table (`v3t_st_*`, 4,096 cells, linear
  probes of at most 64 from an independent home, cells `tag << 32 | entry` as a lane's) that every probe,
  forked readers' included, checks after both buckets miss while it holds entries (header words 48 / 56 for
  the readers); a fill's cell number carries bit 63 (V3T_STBIT) when it is an overflow cell. Eviction's
  delete falls through to `v3t_st_del`'s backward shift, inside the move sequence (header word 16), since
  a shift can hide a key from a lagging reader's walk. `v3t_stat` 8-11 count overflow entries and the fills
  that took one, 16-18 the fills that moved cells, the cells moved and the keys in their other bucket. At
  2^24 cells filled to the cap no fill reaches it; tests reach it through fills limited to 2 lanes a
  bucket (tests/store/v3_rt.sh).
- **A fill probes once** (d3probe, 2026-11-28). A probe that misses records the key, its hash, its home's
  header (on the linear-probing index: the empty cell that ended its walk) and the index's generation
  (`v3t_ixg`, one more at every index cell written: fills, moves and eviction's deletes); `v3t_sfill`,
  `v3t_sfill_h`, `v3t_sfill1` and `v3t_afill` take the home's first free lane from that header
  (`v3t_mcell`, when the home holds no cell of the key's tag) when the key and generation are still the
  same (no cell changed since, so the key is still absent and the lane still free), and otherwise
  `v3t_ix_slot` chooses. d3_slot's and d3_acct's miss
  paths and the nonce feeder's inserts went from three walks of the key's cells to one. Bench fill (2M
  entries, N=3 interleaved): 327-430 -> 334-377 ns. tests/store/v3_rt.sh fills after another key's probe a
  quarter of the time, and canary 10 (a fill trusts a stale miss) is caught. A direct-mapped memo of
  recent cells probed before the index was tried and dropped: once 64 MiB of other writes passed between a
  key's read and its next probe (a block's write-back), its lines were as cold as the index's (bench wb:
  373-402 ns against 384-423).
- **Huge pages** would take the index's TLB misses away (docs/engine/microbench.md: 113-116 ns a dependent
  miss on THP against 139-141 without), but shared anonymous memory is shmem, and the box runs with
  shmem_enabled=never; this Hand has no hugetlb pool either (HugePages_Total 0). What a bundle would need:
  `sysctl vm.nr_hugepages` of at least the indexes' cells x 8 bytes / 2 MiB before the node starts (512 at
  the default budget's 1 GiB slot index, 64 for the account index) and the two indexes mapped
  MAP_SHARED | MAP_ANONYMOUS | MAP_HUGETLB and populated whole at `v3t_init` (a populate that fails maps them
  as now). hugetlb pages are not charged to the memory cgroup, so a MEM_CAP run would then hold ~1.1 GiB
  outside its cap: the A/B has to say so. Not built.
- Checked tl0: every region is a span global of constant size read through halting accessors; two
  `@trusted` functions (`v3t_shm`, the mapping; `v3t_madv_pop`, the populate).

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
  (`d3_owner` at begin_block, ovl_open, commits) halts with exit 93. r3's rings have one producer too:
  a forked process that reaches a stream (`d3s_*`, `v3p_catchup`) halts in `r3_prod` before it writes a
  record or a head (exit 100, naming the `D3S_P_*` site; docs/engine/r3.md "One producer"). With r3 up,
  every write wrapper (`d3s_aput`, `d3s_sput`, `d3s_akill`, `d3s_revert`, `d3s_abort`, `d3s_drop`,
  `d3s_commit1`) checks r3's handle first (`d3s_own`: one load, 0 in every forked child), so a forked
  process halts (93) before its first write to the table: TL_PAR's per-block workers (node/import.tl
  `imp_px_start`), forked with the block open, executed their share of it through `bk_state_*`, wrote the
  parent's open slot and then r3's ring heads (the R3_E_SEQ stop, exit 74, of 2026-11-27). The store's
  open now vetoes them (`if_par_veto`, node/state_disk3.tl `sb_store_load`, set again at each
  `begin_block` since the follower's front clears it): with TL_PAR or TL_PARX's run-ahead set, every
  block runs in the validator's process. The same veto keeps the speculative build in it
  (node/propose.tl `pr_fork` builds with `pr_sp_build`, as "P 1" does): with "P 2" its forked child
  classified the pool through `bk_state_*` and halted (92) at every view.
- **Reads in a forked process** (one writer, by construction): a read is a write here too. A miss fills
  the shared table (`v3t_afill`, `v3t_sfill`, `v3t_sfill_h`) and a code miss appends to the shared code
  cache (`d3_cadd`), and every hit sets its entry's referenced bit in the seqlock word (`v3t_aget`,
  `v3t_sget`), so a forked child's read raced the owner's inserts, eviction and commits. The owner is
  the process that mapped the table: its handle is word 0 of a private page `v3t_init` maps with
  MADV_WIPEONFORK (`v3t_wof`), zero-filled in every child of fork(2) or clone(2) without CLONE_VM, with
  nothing run at any fork site. Every function of store/v3_rt.tl that writes a shared word takes a
  `V3Own` (`unit V3Own = v3t_own until fork`: a token made before a fork and read after it is tl0c 118):
  the inserts, the open block's writes (`v3t_aput`, `v3t_sput`, `v3t_akill`), `v3t_revert`,
  `v3t_abort`, `v3t_drop`, `v3t_commit1`, `v3t_evict`, `v3t_evict_lim`, `v3t_stamp`,
  `v3t_aset_srne`, `v3t_store_ahead` and the helpers under them. Only `v3t_own(site)` makes one, after it reads the handle (one load per call, no
  system call); in a child it halts (exit 92, `v3_rt: a write outside the table's owner (forked), site
  S`, the `D3_O_*` sites: 1 d3_acct's miss, 2 d3_slot's, 3 d3_code_get's, 4 bk_state_set_code, 5 and 6
  the prefetch's fills, 7 the nonce feeder's adopt, 8-10 `d3s_aput`, `d3s_sput`, `d3s_akill`, 11-14
  `d3s_revert`, `d3s_abort`, `d3s_drop`, `d3s_commit1`, 15 `d3_evict_idle`, 16 `v3t_aset_srne`'s
  caller, 17 `v3t_store_ahead`'s, 18 `v3t_stamp`'s (staging's dedup), 19 `v3t_evict_lim`'s (the
  stager's view), 20 the build child's export (`d3c_export`), 21 a loaded write set's code (`ovl_load`)). `d3s_own` (93 with r3 up) and `d3_owner` (93, by pid) stay as
  the run-time backstop. What takes no token writes only the process's own words (`v3t_position`,
  `v3t_begin`, `v3t_seal`, `v3t_veil`), a hit's referenced bit (`v3t_aget`, `v3t_sget`, behind
  `d3_rd`) or is called from the stager (node/state_disk3_stx.tl: staging's dedup stamp `v3t_stamp`, eviction's
  published limit `v3t_evict_lim`). Above that, every state call dispatches through `d3_rd`
  (`bk_state_*`, `state_checkpoint`, `state_revert`, `state_root`, the prefetch's `d3pf_amay`): the owner
  (`v3t_isown`, one load, where st_fork_rd's load was) runs the backend; a forked process reads as a
  forked reader (section 3.1: committed values, misses through its reader slot, never inserting) only
  when it holds the v2 reader slot reserved for it, word 8 of its own copy of the page
  (`v3t_rdhold_set`, so its children do not: the split mempool process, and a build child armed
  with `d3c_arm` that claims with `d3c_claim`, section 12), and any other forked process (a speculative build
  child that did not claim, a recovery, parallel or verifier worker, a front worker, the mempool process's own children)
  halts there (exit 92, `state_disk3: a forked process read the state with no reader slot: pid P`)
  before it touches the table. store/drivers/v3_rt_fork.tl (tests/store/v3_rt.sh) and
  bugrev/v3_fork_fill, bugrev/v3_own_token, bugrev/v3_own_write keep it so.
- Exits: 89 no store, 90 + rc % 10 a store call failed, 92 a forked process at the table (a read with no
  reader slot, or an insert), 93 a forked writer, 100 a forked process's r3 stream, 95 a table full, 96 a
  code past 16 MiB, 97 a storage check that needs slot preimages (unused now: hashed keys answer it).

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
  a fill's move can hide a resident key from a probe, and a committed destroy changes slots
  that were never resident (the reader DST found that first version of the rule wrong: section 8).

**The mempool process** (node/state_disk3_rd.tl, `d3r_*`): with TL_SPLITVAL=1, `sb_store_load`
reserves a v2 reader slot (`v2e_reserve`) and sets `st_fork_rd` 1, so node/spv.tl forks the mempool
process, which sets `st_fork_rd` 3 and claims the slot (`d3_rd`: `d3r_start`, then
`v3t_rdhold_set`) at its first state call or at `mm_fork_idle(1)`, which node/val_harness.tl calls before
it forks its own RPC front workers and sender recovery workers: they inherit no claim (their copy of the
page is zero), so one that reads the state halts (92) instead of sharing the slot. Every `bk_state_*`,
`state_checkpoint`/`state_revert` and `state_root` then dispatches to `d3r_*` (`d3_rd`): reads are the committed values above (misses through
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

**No union in forked readers.** Every forked reader (the split mempool process, the build child,
verifier workers, xe's readers) takes its store view without the layers' union (store/v2_delta.tl
`v2l_rd_scan`, set in node/state_disk3_rd.tl `d3r_start`; TL_D3R_SCAN=0 keeps the union): a view
takes only the layers' ids and a miss searches the layers one by one. With the union, a child's claim
rebuilt it from every layer since the last merge (its finalized layers are fewer than the view it
inherited from the validator), quadratic in the layers: 0.2-463 ms a claim, median 102-143 ms, on
AWS. The driver's "kid" line (claim_us, run_us, misses) shows no cost on its small blocks: over 630
children, claims 223 us against 197 us, the rest 403 against 323 us (union first, noise).

## 4. Roots through r3 (TL_D3_R3=1, node/state_disk3_r3.tl)

`d3_close(out32)` is the one call that roots: "the root of the state at the current position". With
TL_D3_R3=0 it stages the path's writes into v2 and calls `v2_root_pending` (section 3). With
TL_D3_R3=1 (the default) it closes W2's streaming root engine (store/r3.tl, docs/engine/r3.md) and waits for its root, and
v2 roots nothing on the block path: finalization takes r3's root. (r3 was off by default since the bench-box
A/B at f024a759, bloat10gf, MEM_CAP=24G, N=2: 7,662 / 7,702 cold tx/s and 19.2 GB peak with r3 against
9,317 / 9,228 and 14.6 GB with v2 roots, because finalization rooted each block again in v2 with kept layers
off; that is what this section's given roots and kept layers remove.) Default again since W2's bench-box A/B at
main 3767d6c1 + 9c9d142e + 9a2400b7 (EPYC 9254 capped at 2.9 GHz, performance governor, bloat10gf, 60 s loads,
N=3 interleaved): TL_D3_R3=1 11,039 / 11,158 / 11,022 cold and 11,248 / 11,115 / 11,306 warm tx/s, 18.4 GB
cgroup peak, 445 CPU s; TL_D3_R3=0 6,112 / 6,288 / 6,207 cold and 6,139 / 6,073 / 6,066 warm, 12.1 GB, 572 CPU s.
Medians +77.8% cold, +85.2% warm, at +6.4 GB peak (under MEM_CAP=24G).

- **One state, following the position.** r3 holds one state; node/state_disk3_r3.tl keeps it equal to the
  record table's state at r3's position (`d3s_p`, the overlay slots from the head to `d3s_top`, the open
  block included) and moves that position to the node's (`d3_top`) before every write it streams and every
  root (`d3s_sync`): the keys the slots off the common prefix wrote are streamed at their visible value at
  the new position (accounts first: `r3_acct`, or `r3_delacct` for an absent one; a wipe on the new slots as
  `r3_delacct` then `r3_acct`; then slots by hashed key). Tries are canonical, so this equals
  node/state_full.tl's switches without writing any record.
- **Writes stream as the block executes.** The table's write calls are wrapped (`d3s_aput`, `d3s_sput`,
  `d3s_akill`): each streams the key's new visible value with the cached hashed keys (`v3t_ahk`,
  `v3t_shs`), so r3's workers apply and hash ahead (TL_D3_R3_FLUSH writes per worker between passes,
  default 4096) and the close does only the tail. TL_D3_R3_TAIL=T (and TL_D3_R3_TAILH=1, the hot leaves too) adds
  r3's late passes, timed to end as the block does (docs/engine/r3.md "The close's timeline and the late passes";
  off by default).
- **Undone writes.** A revert (`d3s_revert`) captures the keys the journal's records from the checkpoint
  name before `v3t_revert`, an abort (`d3s_abort`) the open slot's lists before `v3t_abort`; both stream
  the restored values after. A drop (`d3s_drop`) of a slot on the path positions the table at its parent
  first, so the sync still sees the dropped slots' lists. A commit (`d3s_commit1`) of r3's bottom slot only
  shortens `d3s_p`. A wipe that is undone (its slot dropped, reverted or switched away) is rebuilt: r3
  dropped the account's storage at the wipe, so `r3_delacct`, `r3_acct`, the store's slots by hashed key
  (`v2_slots_iter` / `v2_next_hs`) when no visible wipe hides them, then every slot of the account the
  current path wrote (`d3s_rebuild`).
- **Given roots** (store/v2_wal.tl: W2's `v2_finalize_given` and `v2_given_settle`, W1's `v2_keep_given`). At store open
  `v2_given_settle` merges every layer (a recovery has replayed the WAL with v2's own roots first, so every
  replayed record's root is checked), and from then on v2's RAM summaries and TT pages are the pages' state
  (the superblock's block M) and the layers M+1.. carry no summary changes. Each merge roots its layers over
  the pages itself and halts (V2_HALT + 23, exit 116) unless that is the newest finalized block's given root;
  a forked merge exports the summaries its root changed and the node takes them at the adoption
  (`v2g_export`, `v2g_adopt`): the root check of given roots, off the validator thread. With r3's bucket
  records (`v2g_buckets` before each finalization, docs/engine/r3.md "Flat merges") a merge installs each dirty
  bucket's record instead of rebuilding it from its leaves; every TL_V2_RECHECK-th merge (16) re-roots fully and
  compares (exit 119 on a mismatch). The node does not pass them yet (W1). Tries are not made or
  deepened for given blocks (correct; slower merges for tries that grow). Tests: tests/store/v2_dst.sh modes
  G, H, I and tests/store/v2_kill.sh's given section (canaries 41-44), tests/store/v2g.sh (section 8).
- **Kept layers with r3** (`d3s_keep`). A sealed slot whose root came from r3's last close, taken at that slot,
  over the kept chain (another fork's kept slots popped first) and without a destroy, is staged alone and kept
  as v2's next unfinalized layer with that root and the storage roots r3 exported for that close
  (`r3_sroot_get` records: every account the close's writes changed), through `v2_keep_given`; its commit is
  `v2_finalize_kept` (the WAL record from the layer, nothing rooted). A kept layer needs every storage root exact:
  an owner r3 did not export is taken from the store when its staged slots change nothing (`v2g_same`: r3
  exports no account whose storage its writes left as it was, such as a delete of an absent slot), else the
  keep is refused. (A finalization from staging can still leave a root unknown, zero, when r3 exported no
  owner whose storage changed: `bk_state_has_storage` then answers from the store's slots, `d3_any_stored`, and a
  fill reads that owner's slots from the store.) Fills over kept layers stay right as in section 3 (a key in a kept layer is resident with a
  version); the rebuild of an undone wipe lists the store's slots over the kept layers on the path (another
  fork's popped first) and streams the path's writes after them.
- **Finalization from staging** (`d3s_fin`: a slot that was not kept, such as one with a destroy, another fork's
  chain, or a seal without a root). r3 closes at the head and then at the slot, so the second close's export
  names every account the slot changed over the head; that root must be the one the slot was sealed with
  (exit 73), then `v2_finalize_given` with it. Two r3 closes, on the rare path only.
- **Bucket records** (W2's flat merges: store/v2_merge.tl `v2g_buckets`, store/v2_root.tl's v2f_ section). After a close r3
  exports a record per bucket of a v2 trie (D >= 1) the close's writes touched: the bucket's summary at the
  close's state (`r3_bk_n`, `r3_bk_get`, gone once block bn + 2 closes). They follow the storage roots' rule: a kept
  slot's are copied at its keep from the close at that slot into a ring arena (`d3s_bk_keep`, 256 MiB NORESERVE,
  mapped at open) and handed to v2 right before its `v2_finalize_kept` (`d3s_bk_kept`); a finalization from staging
  copies the second close's and hands them right before `v2_finalize_given`. A set that is gone, overflowed or has no
  room is none: v2 drops the record of every bucket the block's layer touched, so such buckets are rebuilt;
  records from a close whose previous one was another state can cover more buckets than the slot changed,
  each at the slot's own state, which is what v2 keeps. Merges install records instead of rebuilding buckets;
  every TL_V2_RECHECK-th merge (16) rebuilds and compares them (exit 119), and the given-root check still
  holds every installed hash. r3 learns a trie's depth once per start, so after an adoption that loaded a
  trie at a new depth (`v2g_stat(11)` moved) r3 restarts at its next root (counted as depthrestarts).
- **The provider** (store/v3_r3p.tl; with TL_D3_R3_PROV=0, off by default, below a bucket each worker keeps the
  leaves it read and answers with their branch, docs/engine/r3.md "Cold buckets") answers from the pages alone under given roots (`v2l_off` around every
  `r3p_sum` and `r3p_leaves`): a state at or after r3's base whose summaries and leaves agree. r3 starts and
  restarts over the pages with the finalized layers above them streamed first (`v3p_catchup`: each layer's
  accounts, then its slots, oldest first), so it never asks about a prefix a layer changed; the slots above
  the head (kept layers included) are what the next sync streams. Each worker holds a generation-only reader
  epoch (`v2e_reserve_gen`): the pages it reads stay, and the delta ring reuses layer bytes as if it did not
  exist. Every TL_D3_R3_EPOCH finalizations (256) r3 restarts at a block whose adoption left at most 8 layers
  (or past twice the epoch), so the pinned pages go back to the store and the resident tries are rebuilt on
  demand. An inline r3 (TL_D3_R3_W=0, tests) does not restart. Reading the layers too (canary 3) changes no
  answer, by construction: the layers' keys were streamed, so r3 never asks about a prefix holding one; a
  restart that streams no layer (canary 4) gives wrong roots.
- **Memory** (r3 on before this: 19.2 GB peak against 14.6 GB with v2 roots, box N=2). Two costs are gone. (1)
  Finalization rooted in v2 on the validator thread, so every v2 root rewrote summaries, LEAF value slots and
  staging arrays the forked workers still shared copy-on-write: up to the node's whole private v2 heap copied
  once per r3 epoch. Now v2 roots nothing on the block path (summaries change only at an adoption's import).
  (2) Each worker's reader epoch pinned the delta ring's bytes for 256 finalizations; now it pins its
  generation only. What r3 adds is its own: the shared mapping (`R3_SHB`, 528 MiB) and each worker's resident
  tries, which grow with the keys an epoch touches until its restart (eviction of persisted subtries is r3's
  next lever, docs/engine/r3.md). The peak has to be measured on the box (MEM_CAP=24G) before it counts.
- **Measured (smoke, this Hand: 5 vCPUs shared with other jobs; ratios only).** tests/store/v2g.sh's driver,
  BENCH 1 (blocks of ~1.8k and ~9.8k writes over bucket-16 tries, every block kept and finalized two behind,
  merges every 32 blocks; R=2 and 4, N=3 interleaved): validator-thread ms per block for the root plus the keep
  and the kept finalization, v2's (`v2_root_pending`, `v2_keep_root`) against r3's (close to root, then
  `v2_keep_given` with r3's storage roots): ~1.8k writes 11.3-13.3 against 4.7-5.8 (2.0-2.8x), ~9.8k writes
  53.8-55.7 against 18.2-19.1 (2.9-3.0x). The root alone: 8.3-9.6 against 1.5-2.3, and 43.1-45.0 against
  4.8-6.5. Staging the writes costs 1.05-1.3x more with r3 (they also stream into r3's rings as they are
  written, on the executing thread), and `v2_keep_given` 1.3-1.6x more than `v2_keep_root` (it reads the stored
  fields the root's preparation read before); counted in, ~9.8k-write blocks take 30.8-31.3 against 64.8-66.5
  ms (2.1x). tests/node/state_disk3's 400-step overlay workload (blocks of a few writes, R=4 on 5 shared vCPUs)
  is still slower end to end with r3: r3's per-close barriers dominate blocks that small. Long run, 1,600
  blocks of ~8.5k writes (bucket 16, R=4; tries that grow are never made or deepened under given roots):
  root plus finalization 13.2 ms against 51.8 with v2's, flat by quarter (10.5, 10.2, 9.7, 10.4 ms of
  keep and finalization against 9.1, 8.3, 8.3, 8.6), 51 merges each, no finalization waited for a merge
  (`v2m_stat(2)` 0). Merge CPU (the forked merges' user + system time, RUSAGE_CHILDREN) per finalization over
  the same run, with W2's records (37645e2e): v2's roots 9.3 ms (299 ms a merge), r3 without records 11.9
  ms (381), r3 with records 7.7 ms (246 ms a merge; ~2.8k records a block, 865k installed, 56k checked by the
  every-16th re-root). Handing them costs the validator thread ~1.4 ms a block here (10.6 -> 12.0 ms keep and
  finalization). Small state (96k leaves): W2's 5.2M-leaf numbers are in docs/engine/r3.md.

Exits: 74 an r3 call failed (a worker died or halted, or r3's export overflowed twice at a finalization from
staging), 73 r3's root differs from the one a slot was sealed with, or r3's state and the batch disagree on an
account's existence (v2's 19).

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

**Off in v2 bundles again (Nov 28, the box A/B right below).** scripts/harness/tempo now sets TL_V3_PF=0 and
TL_V3_PF_BLK=1 for v2 bundles when unset (the binary's defaults). With the stager (TL_D3_STX=1) and the RPC
hold on, the admission prefetch caps the mempool process: at 150k offered txgen gets ~30k through with it and
46-67k without, and the consensus process then fills its blocks. Bench boxes (m4-metal-large FRA, EPYC 9254 at
4.15 GHz, performance governor), bundle pack.sh at 0420b199, K=1, cold, MEM_CAP=24G, DURATION=60, TXGEN_PIPES=4,
N=3 interleaved on per dataset and rate (one box per dataset/rate pair, two for bloat10gf), harness defaults
otherwise; "off" is TL_V3_PF=0 TL_V3_PF_BLK=1; serial busy and build us/tx from scripts/engine/loadprof's
psamp.py and breakdown.py (the validator thread's CPU share and P lines' b per transaction); 150k mp0 is
TXGEN_SEND_ARGS="--max-pending 0":

| Dataset | Offered | Prefetch | cold tx/s (runs) | med | warm tx/s (runs) | med | offered cold/warm (med) | read B/tx cold/warm (med) | serial busy cold/warm (med) | build us/tx cold/warm (med) | cgroup peak GB (max) |
|---|---|---|---|---|---|---|---|---|---|---|---|
| bloat10gf | 50k | on | 27,991, 28,178, 27,897 | 27,991 | 28,156, 28,204, 27,695 | 28,156 | 29,335 / 29,347 | 104 / 178 | 0.77 / 0.72 | 21.8 / 20.5 | 25.8 |
| bloat10gf | 50k | off | 29,504, 29,880, 29,988 | 29,880 | 29,744, 30,412, 30,226 | 30,226 | 31,017 / 31,544 | 100 / 180 | 0.81 / 0.76 | 22.1 / 20.9 | 25.8 |
| bloat10gf | 150k mp0 | on | 28,921, 28,981, 28,460 | 28,921 | 29,004, 28,870, 28,591 | 28,870 | 31,096 / 30,241 | 101 / 174 | 0.78 / 0.73 | 21.7 / 20.4 | 25.8 |
| bloat10gf | 150k mp0 | off | 29,772, 29,238, 29,920 | 29,772 | 31,448, 31,303, 31,511 | 31,448 | 67,262 / 61,446 | 96 / 378 | 0.85 / 0.84 | 24.4 / 22.7 | 25.8 |
| bloat75gf | 50k | on | 25,324, 25,124, 25,362 | 25,324 | 17,654, 20,165, 18,784 | 18,784 | 26,467 / 19,791 | 332 / 3,281 | 0.72 / 0.52 | 23.2 / 23.3 | 25.8 |
| bloat75gf | 50k | off | 26,710, 26,462, 27,082 | 26,710 | 20,481, 19,491, 20,133 | 20,133 | 27,918 / 21,586 | 328 / 3,331 | 0.75 / 0.55 | 23.2 / 23.8 | 25.8 |
| bloat75gf | 150k mp0 | on | 26,630, 26,545, 26,533 | 26,545 | 19,587, 19,146, 20,524 | 19,587 | 29,469 / 22,079 | 291 / 2,738 | 0.74 / 0.55 | 23.3 / 23.4 | 25.8 |
| bloat75gf | 150k mp0 | off | 27,730, 28,255, 27,881 | 27,881 | 24,445, 25,165, 24,801 | 24,801 | 65,214 / 46,082 | 246 / 2,368 | 0.82 / 0.70 | 26.5 / 24.3 | 25.8 |
Off wins in every cell, cold and warm at both sizes (75 GiB 50k warm by median; its runs overlap). The
serial thread gets busier (0.77 -> 0.85 cold at 10 GiB 150k) and build us/tx rises (21.7 -> 24.4) since the
block path reads its own cold keys, but blocks fill faster than the prefetch saved. The cgroup peak is the
24 GiB cap in every arm (page cache included), no OOM.

The earlier A/B that turned it on: Bench box (m4-metal-large, performance
governor, bloat10gf, cold, MEM_CAP=24G, 45 s phases, N=2, eb545aea, TL_D3_R3=0), off against on:
hot load 10,886 / 10,896 -> 11,343 / 11,196 cold and 10,504 / 10,619 -> 10,805 / 10,628 warm tx/s;
WORKLOAD=cold 5,739 / 5,717 -> 7,849 / 7,894 cold and 7,541 / 7,647 -> 8,444 / 8,349 warm (TL_V3_PF_BLK=1:
7,779 / 7,863 cold). On an earlier, slower box at 326f1c2, 75 GiB hot was neutral (4,029 / 4,040 -> 4,043 / 4,077).

**In the node (TL_V3_PF, binary default 0).** disk3's `bk_state_begin_block` calls `d3pf_block`
(node/state_disk3_pftx.tl) once the block is open. node/import.tl's imp_execute1 publishes the block it is about
to run right before `state_begin_block` (`hd_hx_t0` / `hd_hx_n`, its senders in `imp_senders`; a tx whose
sender a TL_PAR worker still recovers, `imp_px_need`, is skipped) and clears `hd_hx_n` around it, so built and
verified blocks alike are read ahead and any other `state_begin_block` reads nothing. No shared file changes:
the full validator and follower build byte-identical. node/state_disk3_pfb.tl's `d3pf_txs`:

1. derive: per tx node/state_disk3_pftx.tl reads the fields (fee token, calls, expiring nonce, as the
   handler reads them) and node/state_disk3_pf.tl's `v3k_*` turn them into keys (TIP-20 balances and config
   words, the FeeManager's user token, the TIP-403 receive policy, the sender's account, the expiring nonce's
   seen entry from `v3k_exph`, the handler's hash); per block the fee keys, the nonce ring from its pointer
   and the precompile accounts (no ring or seen keys while node/state_disk3_hot.tl holds them resident,
   d3h_st 1: v3k_nres). The list deduplicates through a hash set (16,384 keys; a block past that is
   read in several batches);
2. `d3_prefetch`: keys the table holds are dropped (probed in two batches, store/v3_rt.tl's `v3t_afind_many` /
   `v3t_sfind_many`), each slot's owner account added; one `v3p_run`; accounts
   filled first through `d3_afill_rec` (the miss path's own fill), then slots through `d3_scold` (the miss
   path's rule for reading the store at all, then, as d3_slot does, node/state_disk3_hot.tl's d3h_answer before the
   batch's value) and `v3t_sfill`;
3. counters: `d3pf_stat` (blocks, keys, held, accounts and slots filled, over capacity, owner missing) beside
   the execution-time misses `d3_stat` 3 and 4; TL_V3_PF=2 prints "state_disk3: pf blocks .. keys .. held ..
   filled a/s .. misses a/s .. pages .. ios .. over .." (over: keys a full list or batch dropped) after each of the first 16 blocks, then every 64; TL_V3_PF=3 the
   same line with no prefetch. The ring and page list are set up at store open (d3pf_open): the block path is a @run
   path, which may not map memory (tl0c error 61), so v2d_read_batch never sets a ring up (store/uring.tl's
   ur_get_batch_up: the ring when this process set one up, else pread).

A prefetch changes no result, only when a read happens: v3p_run answers each key as v2_account / v2_slot
would at that moment, a key the table does not hold has no version on any path, and v2's committed state
moves only at a commit, which updates the entries it wrote. tests/node/state_disk3/run.sh runs its workload
with TL_V3_PF=2 (src-tl/tests/d3pf_front.tl prefetches keys the workload uses before every block), with and
without a 1 MiB table budget, alike with STATE_FILES=full, with fewer execution-time misses than the same run
under TL_V3_PF=3, and a canary (TL_V3_PF=8: prefetched slots filled zero) caught.

**From admission (TL_SPLITVAL=1 with TL_V3_PF=1 or 2).** The split mempool process reads cold keys ahead
as it admits, and the validator takes them through store/v3_pf.tl's side table (shared memory only
admission writes; its rule: an entry of epoch E at view horizon T is taken only when no layer since T wrote
the key or wiped its owner and nothing T held was popped; DST in tests/store/v3_pf.sh):

- Store open (`d3pf_open`, before the fork): with the reader slot reserved (`st_fork_rd` 1),
  `v3p_side_init`, `v3p_open_epoch`, and `v3p_sfirst` 1. The write horizon is noted at every layer the
  validator makes or drops: `v3p_note_staged` right before `v2_keep_root` (`d3_keep`) and before
  `v2_finalize` (`d3_commit1`; not before `v2_finalize_kept`, whose layer was noted at its keep),
  `v3p_note_pop` before `v2_unfin_pop` (`d3_kpop_to`). disk3 calls no `v2_unfin_drop`.
- Admission: node/rpc_pool.tl's `pl_admit` asks `rpc_acct_known(pl_from20)` right after it recovers the
  sender; disk3 links its own RPC state seam (node/rpc_state_disk3.tl, node/rpc_files.sh), whose
  `rpc_acct_known` given `pl_from20` reads transaction `pl_t` ahead (`d3pf_admit`, node/state_disk3_pfb.tl),
  so no shared source changes and the full validator and follower build byte-identical. In the mempool
  process only:
  the validator's epoch e0 (`v3p_vepoch`), the view pinned (`d3r_pin`, `sd2r_begin`), the transaction's
  keys (`v3k_from_tx`, the ring and seen keys aside: `v3k_nres` 1), the ones the table holds dropped
  (`v3t_rd_a` / `v3t_rd_s`), each slot's owner added, one `v3p_run` at the process's view (its own
  io_uring ring, `v3p_warm` 1: admission's own reads then hit v2's page cache), then
  `v3p_side_put(e0, v3p_view_top())`. Keys of a page freed under the view (V3P_BAD) are not put.
- Validator: `v3p_run` with `v3p_sfirst` takes each key's side entry first (V3P_SIDE: no resolve, no read),
  so the block-begin batch reads only what admission did not; an execution-time miss asks the side table
  before the store (`d3pf_side_acct` in `d3_acct`, `d3pf_side_slot` in `d3_slot` after
  `d3h_answer`: a keccak of the key, then one 256-byte entry). TL_V3_PF_BLK=0 derives no keys at block
  begin at all (the block path then only asks the side table at its misses).
- Counters (TL_V3_PF=2): the validator's line adds "side a/s X/Y" (execution-time misses the side table
  answered), "side batch B" (batch keys it answered), "batch reads R" (batch keys read from the store) and
  "refused miss/torn/stale/epoch"; the mempool process prints "state_disk3: adm pf txs .. keys .. resident
  .. read .. pages .. ios .. puts .. bad .." after each of its first 16 admissions, then every 4096.
- tests/node/state_disk3/run.sh: TL_SPLITVAL=1 TL_V3_PF_SPLIT=1 (src-tl/tests/d3pf_front.tl forks a child
  that reads as the mempool process and, before each block, reads the block's draw ahead into the side
  table): alike with STATE_FILES=full at TL_V3_PF_BLK 1 and 0, with and without the 1 MiB budget, the
  side table answering and the store reads at execution below TL_V3_PF=3's; the canary TL_V3_PF=9 (the
  rule not applied) is caught. tests/store/v3_pf.sh runs half its batches side-first.
- Hand smoke (ratios only; bloat1gf, cached, load.sh tip20 expiring at 3,000 offered, 20 s cold, N=1): store
  reads at execution after 16 blocks 1,036 accounts / 15,655 slots without the prefetch (TL_V3_PF=3), 9 / 459
  with TL_V3_PF=2 (side batch 5,975, batch reads 189) and 56 / 546 with TL_V3_PF_BLK=0 (side a/s 978 /
  11,174). tx/s fell on the Hand (1,435 without, 1,173 and 862 with): the mempool process pays a batch per
  admission (its slow admissions 378 -> 600) while a cached store makes cold reads cheap, so only the bench
  box at 10 and 75 GiB says whether it pays.
- **TL_V3_PF_ADM** (d3warm, 2026-11-28; default 1, today's behaviour): what admission's reads ahead feed.
  1: the side table and the mempool process's own epoch cache; 2: the epoch cache only (no side table is
  mapped, the validator asks none and pays no keccak at its misses). The block-begin batch alone, with no
  admission reads ahead, is TL_V3_PF=4; it loses on the bench box (8100c46a, 10 GiB, 150k offered, N=3
  interleaved: TL_V3_PF=0 30,575 / 31,127 / 31,296 cold and 33,071 / 32,399 / 33,264 warm tx/s against TL_V3_PF=4
  28,289 / 28,393 / 28,479 and 29,239 / 30,071 / 29,881, -9%: 99.6% of the block's keys were already resident,
  so the block-begin derivation is serial cost with nothing to fill; it stays off). In both modes `d3pf_admit_list` puts every answer of its batch into the
  mempool process's epoch cache (node/state_disk3_rd.tl `d3r_batch_fill`: the caches `d3r_cacct` /
  `d3r_cslot` already fill on a miss) when the miss rule holds for the batch as a whole: eviction's
  sequence taken (`d3r_probe(1)`) before the residency probes, `d3r_miss_ok` after the last read, with the
  slot rule (it asks the view for at least what the account rule asks). Nothing is put when a page was freed
  under the view. So once admission reads a slice ahead BEFORE it validates it, pl_validate's misses are
  cache hits instead of a pread chain each. The hook W4 calls (node/rpc_pool.tl is theirs): in the
  intake loop, for each transaction of the slice once it is decoded into pool slot t with its sender at
  pl_from20, `rpc_acct_known(bufaddr(pl_from20))` with `pl_t = t` (node/rpc_state_disk3.tl: d3pf_admit adds
  its keys), then one `rpc_admit_flush()` (one view, one hash batch, one io_uring page read), then
  pl_validate each; pl_admit must then not call rpc_acct_known again for those transactions (it would only
  list keys already resident or cached, but costs the derivation). Today pl_admit calls it per transaction
  right before pl_validate and node/spv.tl flushes after the slice, so the flush only helps the
  validator (mode 1). Counters: the mempool process's "rd lag=" line ends in " ahead=" (keys put), the
  test front's child prints "d3r reads= ... ahead=". TL_D3R_CCHK=1 (tests) reads every answer the epoch
  cache gives from the store too at the same epoch under the miss rule and halts (75) on a difference; 2
  is its canary (batch slots put with a bit flipped). tests/node/state_disk3/run.sh: modes 1 and 2 (with the
  1 MiB budget, and with TL_V3_PF_BLK=0), with the stager, the lagging view and the check on: alike,
  ahead > 0, no side table in 2; the canary caught in 3 of 3 seeds.
- Admission runs in ONE process holding the reserved reader slot. If admission moves into several front
  processes (W4), each needs its own reader slot (`v2e_reserve` before the fork) or the hook must stay in
  the mempool process.

## 6. Stubs (follow-ups)

node/state_disk3_stub.tl answers what node/state_store.tl answers:

- write-set mirror: `ovl_ws_apply`, `ovl_mirror*`, `sf_ml_op` (`ovl_dump` and `ovl_load` are the build child's,
  section 12):
  TL_PAR's persistent verifier workers (node/vpx.tl) need them (the split mempool process does not:
  section 3.1);
- the speculative builder's fork (node/propose.tl pr_fork) shares the table and halts at its first state
  read (92, `d3_rd`; before 2026-11-27 it read, filled and wrote the table, then halted at its first write,
  93): off in loads (TL_SPEC=0 in buildbench); the store's side of a forked builder over the pending
  blocks is section 12 (W3's glue calls it);
- record hints (`state_hint_*`), slots overlays (`st_q_*`, `st_x_*`), fork hygiene (`state_fork_skip`,
  `state_cow_own`; `mm_fork_idle` is node/state_disk3.tl's: section 3.1), `state_dirty_drop`,
  `state_par_settle`, `state_pool_prefault`;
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
3. Admission prefetch over the side table landed (section 5, TL_V3_PF, off by default): A/B TL_V3_PF=1 against
   0 (and TL_V3_PF_BLK=0) with TL_SPLITVAL=1 on the bench box at 10 and 75 GiB.
4. WAL pre-write landed (store/v2_wal.tl `v2w_prewrite`, store/v2_wal_file.tl `v2wd_prewrite`;
   TL_V2_PREWRITE=1, which the front sets for v2 bundles): a WAL without an id has both halves written
   with zeros and synced before its id is, so a crash leaves it to be written again and recovery stops at
   the zeros (no magic) as at unwritten blocks. Smoke on the hosted Hand, 4 KiB records each synced:
   458-511 µs appending into fallocated blocks vs 135-205 µs over pre-written ones.
5. r3 (section 4): finalization takes r3's root and keeps layers (landed); deferred roots for the
   pipelined node landed (section 10: block N+1 executes while r3's workers root N). Next: a provider view that advances (the pages-only
   provider can move to a newer generation's index with its fork's summaries, since r3 never asks about a
   prefix written since its base) instead of the epoch restarts; tries made and deepened under given roots
   (the merge knows each owner's leaf count: the node can promote at the adoption); r3's eviction of
   persisted subtries for its memory.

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
  1..8, a 60,000-step run and a rotating seed. Canaries 4 (the seqlock ignored) and 5 (a miss trusted)
  are caught at every seed by directed reads (READER=3, below: the reader parks inside an entry copy
  while a commit changes it, or before the store read of a miss while the next block commits).
  xe-owned entries (section 13, the driver's 5th argument): keys marked xe-owned between blocks,
  written at every commit in the model only, handed back and compared, alone and with both readers; canaries
  11 (eviction drops a marked entry), 12 (a reader trusts one) and 13 (a lagging reader answers one from a view
  behind its epoch) each caught. It caught the first miss rule (no eviction since the pin and the newest evicted stamp at
  most E), which missed that the store finalizes a destroy of slots never resident before the table
  commits it. One writer (store/drivers/v3_rt_fork.tl, seeds 1..8 of each mode): a forked reader holding
  the reader slot reads 20,000 random keys, resident and missed, only through the reader protocol and
  takes the store's values while the owner fills and evicts with spins inside each change; a forked child
  on the owner's miss path, or filling an account, a slot or a hashed slot, evicting with no budget or
  writing an account in a block it opens with its own token, halts in `v3t_own` (exit 92) with the
  owner's index cells, live counts, high-water marks and version heads unchanged; a reader's
  own child holds no slot and halts at its first read; after each, every index cell names a used entry
  of a key of the state, once, at its hash, with the store's value. bugrev/v3_fork_fill (the handle
  without MADV_WIPEONFORK: the child inserts, and in mode 1 the owner's index breaks) and
  bugrev/v3_own_token and bugrev/v3_own_write (a token made before the fork, filling or evicting: 118).
- tests/bugrev/d3_has_storage_top: a path walk that started at the open block alone (found in review
  before landing) put back; tests/node/state_disk3 must catch it.
- tests/node/state_disk3/run.sh (GROUP=disk): STATE_FILES=full against disk3 through
  drivers/node_state_disk.tl's overlay workload: every G, E, R and C line alike per seed, the store's root
  after every commit the head's, SIGKILL early and late then reopen and a second workload, eviction under
  TL_V3_RT_MIB=1, restart against the v1 disk node's commits, and without slot preimages (alike: disk3
  needs none), and at least 40 of the 48 pipelined blocks finalized from their kept roots (48 in every
  seed run), with TL_D3_R3=0. With TL_D3_R3=1 (given roots), inline and at 1 and 4 workers, every line alike
  too, at least 40 of the 48 pipelined blocks finalized from layers kept with r3's roots (48 in every seed run),
  every finalization from staging closed again in r3 and checked against its sealed root, live writes, moves
  and rebuilt wipes seen; restarts every 3 finalizations (over the pages, the layers streamed), eviction and
  kills likewise (the reopen replays the WAL with v2's roots), the nonce workload too, and a canary (the 10th
  finalization from staging handed a root off by a bit) caught; merges every block and every 32
  (TL_D3_MERGE_K) with restarts every 3 finalizations alike, and a restart that streams no layer
  (TL_D3_R3_PCAN=4) caught; with every merge checking r3's bucket records (TL_V2_RECHECK=1) at both
  intervals, and a record's leaf count off by one (TL_D3_R3_PCAN=5) caught (exit 119). The workload's writes
  touch few bucketed tries (2-4 records a run); tests/store/v2g.sh exercises records in bulk. Mutants that skip the revert or abort capture,
  the rebuild of an undone wipe, or the drop's repositioning each fail it (the roots differ). A run without
  the knob roots through r3 (the default).
- tests/store/v2g.sh (GROUP=store): store/drivers/v2g_dst.tl, datadir v2 under given roots against a model
  rooted from scratch by store/mpt_mem.tl: blocks finalized from staging or kept (`v2_keep_given`, up to 3 deep,
  finalized whole or popped), reads of accounts (their storage roots too) and slots through the layers equal
  to the model's after every block, forked merges with the summaries' export and import, drops without a close
  and reopens (the WAL replayed with v2's roots: the reopened root and block the last finalized ones), a clean
  close, reopen and one block rooted by v2 over the merged summaries; roots from the model (a changed owner's
  storage root left out of a keep must make it refuse) and from r3 over the pages-only provider (inline;
  1, 2, 4 forked workers on generation-only epochs with pops, reopens and restarts streaming the layers);
  a canary (a finalization handed a root off by a bit) caught. With forked r3 workers each block's bucket
  records are handed as the node hands them and every merge checks them (v2g_selfcheck: 33,727 handed and
  19,684 checked in seed 1's run), restarting r3 after a depth change; a record's count off by one (canary
  1000) caught (exit 119). BENCH 1 times the block path (section 4).
- tests/store/v3_r3p.sh (GROUP=store): r3 over the provider against v2_root_pending on random datadirs
  (buckets 2, 4, 16, 512), inline and 1, 2, 4 forked workers on pinned views while v2 merges and frees
  pages, with restarts; canaries (a NODE hash off by a bit; workers without a reader epoch) caught.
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

**The clean-ring token** (`d3h_tok`, `d3h_tokchk`). The tables answer a seen slot they do not name as
absent (`d3h_answer1`'s noted slots; the split mempool process's `d3rs_try`) only on (P): every live seen
entry belongs to a hash some ring slot holds. A state that holds (P) passes it to every descendant (the
precompile's insert writes ring[ptr] and seen[h] together, and seen[old] goes to zero only when its slot is
evicted: xe/xe_x3.tl's argument at `x3_gclean`), but a genesis or datadir need not. The builder checks it
after its tables, off L, at one view (`sd2r_hold` keeps the reader's view across the check's two scans; a
failed read moves it and the try runs again, at most 4 times): it reads every ring index, then scans the
precompile's slots with every ring slot, the seen slot of every hash the ring holds and the pointer named,
collecting every other key with its value in that view (store/v2.tl `v2q_un`), and mints the token when no
such key is live. Its words are the builder's header 48 (the token) and 56 (the live keys outside), adopted
sticky (an owner's rebuild keeps it; its descendants hold (P) too), and the readers' word 32. Without the
token those slots go to the store (counted: the nonce line's "token T N", the reader's "untok"). Over disk3
xe takes it as x3's clean-genesis token (xe/xe_nst_d3.tl `xn_gnm`, minted late by xe/xe_x3r.tl when the
first epoch tried before the builder finished). Its buffers (a 400 MB table and 192 MB of values, shared
and unreserved) are mapped at `d3h_init` and punched after the check, at a build's start, at an adoption
and at an off. TL_D3H_TOKCAN=1 (tests) mints the token without the check. A chain whose precompile holds
2D nonces (slot 0's mapping, which shares the owner) gets no token from the check: their keys cannot be told from an
orphan seen entry's by their hashes.

**The genesis token** (`d3h_gtok`, `d3h_gen_anchor`). The invariant: the precompile writes a seen entry only in
check_and_mark, which writes ring[ptr] := h and seen[h] together and zeroes seen[old] only when it evicts old
from the slot it overwrites; 2D nonces (S_nonces, slot 0's mapping) are a separate key family that never writes a
seen or ring slot. So after genesis every seen entry is paired with a ring entry, and (P) holds in every state
that descends from a genesis holding no storage under the precompile, 2D nonces or not. The validator tells the
backend the block-0 hash it anchored to (node/val_glue.tl `vg_anchor0` -> `state_gen_anchored`: the hash its
chain commits to, not a file) with the state root that block commits to, and the token is minted when that hash is pinned clean (the pins are node/import.tl's imp_gh_*, which gclean.py checks) and the state the node runs on at the anchor has that root, so a state-bloat dump laid over the alloc or a datadir past genesis gets none; for those, recording the genesis at datadir import is left to do: presto's (0x49d7ec70...)
and moderato's (0xba49153e...), whose genesis files in tests/store/vectors hold no such storage
(tests/node/state_disk3/gclean.py checks the pins against them). Any other genesis gets no genesis token.
The absent answers stay limited to keys derived as seen keys: a noted slot is keccak(h . 1) computed by its noter
from a replay hash (`hd_seen_note`, admission, x3's candidates), so an S_nonces key is never noted and always
goes to the store. Measured: 2D nonces were 195 of 7,216 transactions in moderato's last 2,000 blocks and 140 of
1,332 on mainnet's (2026-12-01), which is why the builder's check alone never mints on those chains. Tests: a
dump with a 2D nonce read in every nonce op under the token goes to the store, alike with full; the canary that
notes it as a seen slot is caught (75); TL_D3H_GCAN=1 (the test builds' canary) skips the pin, never the root check. Tests: the genesis token alone over a 2D-nonce dump the builder's check refuses (answers the store's, alike with full); no genesis token when block 0's root is not the state's; the GCAN canary over the orphan dump caught (75); and, in the xe_d3 group, xe over disk3 after a restart taking the builder's token through xn_gnm with the ring covered (x3r_cov=1, x3r_gc=1). tests/node/state_disk3/run.sh part b: the token held on a clean ring
and minted while blocks run; a dump with a live seen entry no ring slot holds (nonce_dump.py's orphan)
gets none, every answer the store's and the run alike, with the split reader too; the canary caught.

**The feeder: ring[ptr] and seen[ring[ptr]] resident before the block reads them** (`d3hf_*`). Answering
them as misses cost the validator, per transaction, two misses of the table, four keccaks (each slot's
hashed key to probe v2q, ring[ptr]'s raw slot to recognise it, seen[old]'s raw slot), three v2q probes
and two fills. Now the builder, once its tables are adopted (`d3h_poll` adopts on its status word, not
its exit), stays on as the feeder: through a mapping of its own (a header and two 12 MiB buffers of
192-byte tuples) the node asks it, between blocks (`d3hf_step` in `d3_idle`, after any eviction), for
the ring indices from the pointer as the position sees it on, three times the last block's advance plus
1,024 (at most 65,536); for each index i it writes (i + 1, ring[i]'s raw slot and keccak, the h the
table held, seen[h]'s raw slot and keccak). At the next `d3_idle` the node takes that buffer: for every
index from the pointer on, ring[i]'s entry with the table's value and, when the table still holds that h,
seen[h]'s entry with the seen table's value, each only when the record table has no entry (then the
table's value is the finalized one, the miss answer's rule), filled with its hashed key cached
(`v3t_sfill_h`: staging and r3 hash nothing). One writer per word: the node writes the request words,
the feeder the tuples and its done word, and the node reads a buffer only after done and before its next
request, which takes the other buffer. The feeder's racy read of h only skips a seen entry (it is
compared with the table's at insertion). `d3h_ring_at` answers "not ring[p]" without a keccak when the
window the last adoption made resident covers the pointer (`d3hf_covers`; past the window it predicts the next
index after the last one answered, else the window's end), and a miss answered here hands its computed
hashed key to the fill (`d3h_hk_of`). A reader that knows a ring slot's index offers it (`hd_ringh` = index + 1,
`hd_ringk` its raw slot): the fast lane's mark (node/handler_ft.tl) and xe's ring fill (xe/xe_nst_d3.tl
`xn_ring_rd`), both T12+ only, so their indices are the T11 ring's; the index is taken as offered
(the callers hash the slot from it) and TL_D3H_CHECK hashes it again (75, "ring hint differs"); the log
line's "hinted" counts those answers. tests/node/state_disk3/wrap.sh ringidx reads ring slots ahead of the
pointer with their index offered, as xe's fill does: more than a lap of a 64-slot pre-T11 ring a block,
and across the T11 ring's wrap at 3,000,000 (`nonce_dump.py` START), alike with full mode, the canary (the
next index offered) caught. TL_D3H_CHECK=1 recomputes every tuple's hashes
and reads every value it inserts from the store (75 on a difference); TL_D3H_FEED=0 turns it off, 9 is
its canary (every 7th index's hashed key off by a bit: the check mode stops); `d3hf_step` adopts a
finished builder itself, and TL_D3H_WAIT=1 (tests, benches) adopts it at open; the log line adds "fed
ring/seen/refused/bufs". tests/node/state_disk3/run.sh: nonce seeds with the feeder off (answers given),
on at 1 MiB with r3 and on at 32 MiB (entries inserted), alike, and the canary caught. Hand smoke (tests/node/state_disk3/nonce_bench.sh: a 100k-hash
ring, 40 blocks of 2,000 marks, N=3 interleaved, populate on in both): execution 15.9-17.2 -> 11.2-12.5 µs
per mark; ring and seen misses answered on the hot path 80,000 -> 6,000 (the first blocks, before the
first window), 79,024 of each inserted between blocks.

**TL_D3HF_KEEP=1** (off by default): an adoption sets the referenced bit of each window entry it finds or
inserts (`v3t_sref`), and the window counts as resident across evictions and syncs until the slot hand
has moved half the slab's high-water mark since (CLOCK drops an entry only a lap after its bit was set;
`v3t_stat` 12 and 13), so an adoption after an eviction probes only what is new. A wrong guess only sends
a miss to the store. Neutral at 10 GiB, where nothing is evicted (bench box, N=3: `d3hf_step` 0.37 us/tx
on L either way, 94% of each adoption's indices already skipped); not yet measured at 75 GiB.

**Adoptions skip what the last one left resident, and warm the rest** (d3probe, 2026-11-28). A window is
three times the last block's advance plus 1,024 indices, so each index was adopted about three times, and
every adoption probed both its slots again (a hit: two dependent misses; the feeder's inserts were 4.2% of
the serial thread at ~30k tx/s, docs/engine/disk3_profile.md). An adoption now records the run it covered
(`d3hf_rcs`, `d3hf_rcn`) with a mark of the table changes that could undo it (`d3hf_rmark`: evictions,
the tables' syncs, wipe scans); the next adoption starts past that run when the mark is unchanged and the
pointer is inside it (probing those indices again would insert nothing: their entries are resident, and
without a sync the seen table names what it named), and the window it reports covered (`d3hf_covers`)
still starts at the pointer. The rest is probed in groups of 16 whose home cells, then entries, are
loaded first (`d3hf_warm` over store/v3_rt.tl's `v3t_shome` / `v3t_swent`), so a group's index misses
overlap. The log line adds "kept N" (indices skipped). nonce_bench.sh (100k ring, 40 blocks of 2,000):
111,888 indices skipped over 38 adoptions, the same 79,024 ring and seen entries inserted; commit and
between-blocks time per block within noise on this Hand (its table is cache-resident). On the box the
skip only holds while the table stays under its budget: an eviction between two adoptions makes the next
one probe its whole window again (warmed).

**A new hash's seen slot** (2026-11-27): every expiring-nonce transaction reads seen[R] of its new
replay hash R, always zero, which the tables do not name, so it went to the store (~9 us a read on the
bench box: selection's read, and the mark's where selection's fill is not there). The handler notes each seen slot key it hashes
(node/handler.tl `hd_seen_note`: selection's `pr_seen` through `hd_seen_map`, the fast lane's
`hd_ftn_seen_slot`, batched hashes included) in a direct-mapped table of 65,536 32-byte entries (one
store a key in every build); after a seen-table miss `d3h_noted` takes a slot equal to its entry as some
seen[h] and answers it zero (path 2, the log line's `new` count): the table names every nonzero seen
slot, the invariant the ring slot's absent seen answer already rests on. The generic mark (HD_FT=0,
node/pc_lg_nonce.tl) notes nothing and reads the store as before. The state driver notes its fresh
hashes the same way; tests/node/state_disk3/run.sh needs new-hash answers in the nonce runs (every one
checked against the store) and catches the canary TL_D3H_CHECK=2 (every unnamed slot taken as noted).

**In the split mempool process** (node/state_disk3_rds.tl, 2026-11-27): admission (node/adm_fast.tl
`af_admit`, and the handler's mark on pl_exec's slow path) reads seen[R] of every expiring-nonce
transaction there too, a forked reader with no record-table entry for it, so each went through the v2
reader slot (`22% of that process's CPU on the bench box). It now answers a noted seen slot (the caller
notes it, `hd_seen_note`, never inferred from the slot) from the owner's tables in the shared mapping:
the owner publishes in d3h's header page a generation (odd around every seen-table, value and
free-list change, from each sync's start until after the eviction that follows it, and while not held:
builds, offs, the ring come round; never repeated, republished after `d3h_zero`), held, S (the table's epoch when the tables last became still) and P (the ring
pointer they hold). After a record-table miss at its pinned epoch E, the reader takes the tables'
answer (named: the value; else zero) only when the generation it read before the probe is even,
unchanged after it and held, and S <= E; S > E re-pins the view (newer, as for a stamp above E). The
argument (the file's top): the tables are C as of S; a write of x in (S, E] would still be resident
(evictions run inside a sync's odd window), so the miss means none, and the value at E is C's.
TL_D3R_SEEN=0 off, 2 (or TL_D3H_CHECK=1) checks every answer against the store at the same view (75),
3 (or TL_D3H_CHECK=2) and 4 the canaries (generation and held ignored; the epoch bound ignored). The log line "state_disk3: rd seen
answered/named, fell back gen/epoch/unheld, checked/unchecked" prints at the first answer and every
65,536th. tests/node/state_disk3/run.sh: a forked reader (src-tl/tests/d3rs_front.tl) reads while the
owner commits, syncs and evicts at 1 MiB, every answer equal to the store's, an oracle for views
older than the tables (a hash marked after the view, its seen slot evicted, reads 0), both canaries
caught.

## 10. The pipelined store (W3, TL_PIPE=1 with TL_D3_R3=1)

node/state_disk3_pipe.tl (`d3p_`) is node/pipe.tl's store interface on disk3, in every disk3 build (off
unless TL_PIPE=1 at the store's open); a PIPE_PROPOSE=1 disk3 validator links node/pipe.tl over it
(scripts/node-devnet/build-validator.sh). A pending block is an overlay slot whose writes r3 has already
streamed (section 4), so deferring its root costs one close:

- `pp_st_defer(N)`, with N open where build mode would root it (before `ovl_seal`): r3 closed at the
  open block without waiting (`d3s_post`: the sync, `r3_close`), the close's number kept. Refused (1,
  nothing changed: the caller roots at once) with the pipeline or r3 off (v2's roots are made on this thread
  anyway), a deferral already pending, no block open or another number, or a root already known (the block
  wrote nothing since). `ovl_seal(d')` then seals the slot with no root; N + 1 begins after `ovl_open(d')`
  with parent root 0 and reads through the slot (versions, so nothing else is needed); its writes stream
  into r3 behind N's close (r3 closes in order and keeps the last 64 roots, readable in any order).
- `pp_st_attach(N, out)`: `r3_root` of the close (`d3s_take`; it waits only while the workers still
  root it): the slot's sealed root, and the slot kept as v2's next unfinalized layer with r3's storage roots
  (`d3s_keep`, as a seal with its root keeps it) so its finalization is `v2_finalize_kept`, no root. N + 1
  is open on the slot by then, and staging reads visible values: the keep runs with the open block's
  versions hidden (store/v3_rt.tl `v3t_veil`, the open slot's path mark off), so it stages the slot's own
  writes; with no block open (no next block: an empty pool) it is positioned at the slot for the keep and
  back, path marks only; with a block open elsewhere no keep is made (the slot finalizes from staging, two
  closes: section 4).
  `pp_st_ready` is the non-blocking poll (store/r3.tl `r3_ready`); `pp_st_drop` forgets the deferral
  (the close's root is never read), and `pp_st_rename(d', d)` rewrites the slot's digest only.
- Settling, slower and never wrong: a root of a position the deferred slot is on (`d3_close`: a stray
  `state_root`, a parent check), its finalization (`d3_commit1`), an r3 restart (which forgets roots) and
  a close 32 past it (`d3s_post`) take its root first; the attach then returns the root taken. A drop or
  an abort of the slot, or its fork's drop at another commit, forgets it. A write into the deferred block
  after its close (none in the pipeline) marks it stale: the attach refuses (9) rather than give the
  close's root for a different state.
- Counters (`d3p_stat`) and the node's line after each attach: "PD <block> <deferred> <refused> <attached>
  <kept at the attach> <settled early> <dropped> <collections that waited> <us waited> <finalized from a
  kept layer> <r3 restarts> <us in the keeps> <us in the store's commits>" (the last two: the thread's time
  staging attached slots into v2, d3p_keep, and in ovl_commit, so a run attributes the attach's wait_us and
  the F line's fin_us).
- Tests: tests/node/state_disk3/run.sh's pipelined runs (PIPE_ONLY=1 for them alone: the driver's pipeline
  phase with roots out of turn over and at the pending block, against full mode's fake, inline and at 1 and 4
  workers, with r3 restarts every finalization, merges every block, a 1 MiB budget, TL_D3_R3=0, kills;
  canaries TL_D3P_CANARY=1, the keep staged with the open block shown, and 2, a root off by a bit) and
  tests/node/pipe_devnet with VAL_STATE=disk3 VAL_ENV="TL_PIPE=1 TL_D3_R3=1".

### 10.1 One deferred-root path (TL_PIPE against TL_XE_DEFER), and more than one validator

Two deferred roots were built, both off by default: this section's TL_PIPE (node/pipe.tl over the
pp_st_* interface, on main) and xe's TL_XE_DEFER (src-tl/xe/xe_dfr.tl over node/pipe_st_r3.tl, on the
branch wip/xe-defer, not landed).

| | TL_PIPE (node/pipe.tl) | TL_XE_DEFER (xe_dfr.tl) |
|---|---|---|
| What is deferred | block N's state root: posted where build mode roots it (pp_st_defer), taken at the next call (pp_st_attach) | the same, through sr3_post / sr3_take (pipe_st_r3.tl's pp_st_*) |
| Where the wait goes | under N + 1's selection and execution on N's provisional post-state; what is left is pp_attach's wait (PP wait_us) | the same; what is left is the XP line's dfr_wait_us |
| Stores | disk3 over r3 (d3p_, above), full's test fake | the in-memory state with r3 only; over disk3 it stays sequential (xn_dfr_ok 0) |
| Provisional digest | d' (zero state root); the candidate slot and overlay renamed to d at the real seal (pp_st_rename) | the same, plus xe's kept receipts, finalization keep and x3 cache tag |
| BLOCKHASH / EIP-2935 | N's ring cell empty while N + 1 runs on d'; a read of N's hash (tp_bh_guard) executes N + 1 again on d; N + 1's history slot rewritten d' -> d | the same (xdf_again, the xn slot rewrite) |
| Parent hash | N + 1's parent check skipped on d' (imp_b_preal holds the real parent) | the same (imp_b_xdr bit 2) |
| Drops, reorgs | a pending block on another parent, or one that no longer fits the call's extra data, is dropped (pp_st_drop, overlay, candidate) and the call builds at once | the same; the dropped block's refs go back to xe's queue |
| Restarts | provisional blocks are never sent, journaled or finalized: a kill loses the pending block only, and the pipeline defers again after a restart (tests/node/pipe) | the same |
| How peers verify | unchanged: every block sent is sealed with its real root and is the sequential path's byte for byte | unchanged |
| More than one validator | none on main: with vd_n > 1 every view goes to vt_node_propose (TL_PIPE_NET below was built and measured, not landed) | none: lone validator only; its glue sends vd_n > 1 to vt_node_propose, which since dc2b0850 (TL_XE_MULTI on) is no longer xe's multi-validator path |
| Typestate, refinement | BlockPipe tokens (docs/TYPESTATE.md), @refines on the deferred steps, @budget per stage | none |
| Tests | tests/node/pipe (byte-identical chains, BH=1/2, decoys, refusals, restarts), state_disk3's PIPE_ONLY runs, pipe_devnet, tlnet pipe_spec | tests/node/xe_dfr (offline builder, byte-identical chains) |

**The pick: TL_PIPE.** It is the one on main, the one that runs over disk3 (the engine's cold tier), and
the one with typestate, refinement and devnet tests. xe_dfr.tl is a second copy of pp_propose's sequence
written against xe's builder; its store half (node/pipe_st_r3.tl) is already the pp_st_* interface, so xe
should reach the deferred root by sending its seal through node/pipe.tl's steps over that interface, not
by landing its own copy.

Since dc2b0850 a STATE_FILES=xe validator of several proposes through xe's pipeline (TL_XE_MULTI, on by
default) and verifies peer blocks through the x3 kernel (TL_XE_VERIFY, on by default with TL_XE=3). That path seals every block with
its real root inline (no sr3_post on main), and wip/xe-defer, written before it, hands any vd_n > 1 view
to vt_node_propose, so it needs a rebase that keeps the deferral off there. With peers xe meets the same
limit as TL_PIPE_NET below: the leader sends only blocks sealed with their real root, so the overlap left
is in the next leader's verification, and on one thread it costs the vote.

**Measured, lone validator at 150k offered** (2026-11-30): an m4-metal-large bench box (EPYC 9254, FRA,
server sv_ogXka9rlX0JdB, governor performance, 48 busy loops 3,572 MHz), main 807f595c (TL_PIPE unchanged
since ced475a6), bloat10gf, CPUS=0-7 MEM_CAP=24G COLD=1, TXGEN_CPUS=8-23 TXGEN_PIPES=4 LOAD_ACCOUNTS=1250
--max-pending 0, scripts/storage/run.sh load, rotated, N=3: STATE_FILES=disk3 (d3) against the same tree
with PIPE_PROPOSE=1 (d3pp, TL_PIPE=1).

| 150k offered, N=3 | d3 | d3pp (TL_PIPE=1) |
|---|---|---|
| Included tx/s, cold | 46,560, 46,729, 47,628 (46,972) | 40,738, 41,658, 41,307 (41,234): **-12.2%** |
| Included tx/s, warm | 48,794, 47,610, 48,650 (48,351) | 41,365, 42,283, 41,774 (41,807): **-13.5%** |
| txgen offered (RPC answered), cold | 50.6-51.1k | 42.9-43.5k |
| Block interval (P lines, mean) / p50 | 308-310 / 278-280 ms | 315-318 / 316-321 ms |
| Cadence wait (pace_ms, mean) | 248-260 ms | 238-251 ms |
| Root on the leader's path, per block | root_us 20.1-21.0 ms | root_us 14.5-14.6 ms, of it the attach's wait (PP wait_us) 17.1-17.2 ms |
| Node CPU, both phases | 828-833 s | 776-781 s |

The pipeline takes ~6 ms a block off the root (20.6 -> 14.6 ms), but the attach still waits ~17 ms, most
of it the keep into the stager (d3s_keep, above), and the node answers fewer sends (offered 43k against
51k), so it includes 12-13% less: the same direction as 3676ce55's -4% at 150k, larger now that plain
disk3 runs ~47k. TL_PIPE stays off by default.

**More than one validator (TL_PIPE_NET, branch wip/w3-pipe-net, not landed).** Votes are on the digest, so
a leader still sends only blocks sealed with their real root; the overlap left is the next block's
execution with this block's root, on the validator that builds the next view's block. TL_PIPE_NET=1 did
that: such a validator verified a peer's block N with its state root posted, not compared (node/import.tl
imp_v_post), sealed N under its own digest, selected and executed N + 1 on it (pp_exec PP_REAL: N's hash
is known, so no BLOCKHASH re-execution and no history slot to rewrite), then took N's root, compared it with
the header and only then gave its verdict, so its vote; the next view's proposal on N took N + 1's root
and sealed it with that view's context. tests/node/tlnet/pipe_spec.sh NET=1 passed on full and disk3
(finalized, digests agree, every transfer, every proposal verified, blocks built in verifications and
proposed, no root unequal), and a canary build (every compared root unequal) refused every such block
(PN ok=0, X code 27).

On AWS (4 validators, us-east-1, bloat 10 GiB, tip20 at 50k with --max-pending 0, both orders; arms:
fd4ce594 = pipelined bundles with TL_PIPE=1, f4344bbf = the same with TL_PIPE_NET=1; runs 46436808394 A
first, 46436835811 B first; scripts/netbench/breakdown.py):

| | A (TL_PIPE=1) | B (TL_PIPE_NET=1) |
|---|---|---|
| Included tx/s, A first / B first | 32,576 / 32,190 | 28,320 / 28,314 (**-13.1% / -12.0%**) |
| Interval p50 / mean (ms) | 376 / 400, 398 / 417 | 516 / 475, 426 / 444 |
| Parent arrival to the next build (pa_ms, mean) | 384, 409 | 471, 442 |
| Proposer's roots (P line, mean) | 11.6, 12.0 ms | 6.0, 6.0 ms |
| Verifications with N + 1 built ahead (per validator) | - | 48-59, ~2/3 of them proposed, 0 unequal |
| In those: N + 1's selection and execution before the vote (p50) / N's root wait after it (p50) | - | 244-287 ms / 2.5-3.3 ms |

It removes what it was built to remove (N's root wait falls to ~3 ms, the proposer's roots halve), and
loses 12-13%: the vote for N waits for N + 1's whole build (~280 ms at the build deadline) to save ~12 ms
of root, and the consensus thread is busy that long. On disk3 the build runs on the validator's thread
(the one-writer table), so the next block cannot run beside the compare and the vote; the overlap needs
the build off that thread (section 12's forked build child) or the root off it, not a reordering on it.

## 10.2 Disk budget

[disk_budget.md](disk_budget.md) measures the bench box's NVMe ceilings and
turns them into what the store may ask of the device at 100k tx/s:

- device reads: <= ~4.75 per tx at the natural mix, <= 20.6 per tx with the
  device saturated;
- bytes written: <= ~11.7 KB per tx;
- CPU per device read: <= ~2.1 us to fit all IO in one core, <= ~1 us for a
  node bound by the device rather than its cores.

Measured today at 100 GiB with load.sh WORKLOAD=disk: 23.6 reads per tx,
310 KB read per tx (13.1 KB per read, most likely readahead on buffered
`pread` with md read_ahead_kb 2,048), 34.2 KB written per tx, and 7.2 us of
CPU per buffered `pread` that misses the page cache.

Split by process (same run, page cache dropped): the execution thread's
synchronous reads are ~2.8 of the 23.6 reads per tx (12% of read bytes) and
already fit the ~4.75 budget. The stager and its merge children take ~19 reads
per tx (about 80% of read bytes) and almost all writes (29.8 of 30.8 MB/s).
The excess is the stager and merge path, and that is what the pieces below
target.

Direction: read with O_DIRECT into the store's own cache instead of buffered
`pread`, and count the merge's cost in bytes written, not pages touched. Where
the pieces stand:

- a packed whole-run rewrite of the nonce precompile's owner (TL_V2_NRUN) is on
  by default (1); its rows are in section 11 ("The Nonce owner's run") and
  [REAL_STATE.md](../REAL_STATE.md). At the landed head 90a9cfd (quiet box, N=3, valid
  under the memory rule): disk3 at 75 GiB went 52,191 -> 64,242 warm tx/s
  (+23%), cold +2.2%; xe over disk3 at 75 GiB went 41,932 -> 78,769 warm (+88%),
  cold +13.7%. Rust has not yet replayed these 75 GiB chains; the 10 GiB stock
  replays (373 and 417 blocks) are all_ok. A later N=3 A/B at 0e55682b4
  (section 11, Rust-replayed: all 12 chains all_ok) found NRUN=1 flat on disk3
  and +10% on xe over disk3, with NRUN=0 itself measuring higher at that head,
  so the 90a9cfd gains are not the current ones.
  At 100 GiB with WORKLOAD=disk and
  LOAD_DROP=1 it has no effect: the ~44 KB per tx of device writes there come
  from the stager and its merges generally, not from this owner;
- batched merge reads (TL_V2_MRB) were tried and parked: the read ring missed
  ~40% and the plan phase is not batched. The stager's merge warmer
  (TL_D3X_WARM) stays;
- page join, so the merge writes fewer, fuller pages (TL_V2_JOIN), readers
  loading only the chunks a merge rewrote (TL_V2_RDCH) and a POSIX_FADV_RANDOM
  hint on state.v2 (TL_V2_FADV) are on main, each default off. First box rows (100 GiB, 150k tx/s offered, N=3, valid under the memory
  rule, not yet replayed by Rust): all three together took warm 46,058 -> 57,464
  tx/s and cut device reads by more than half.

Measured at main a5853e7 on the bench box (bloat75gf, 150k tx/s offered, 90 s
phases, N=5 interleaved, medians, TL_D3_MERGE_K=32): 56,198 cold and 57,464 warm
tx/s. Each merge writes ~800-950 MB; writes come to 2.15 KB per tx cold and
2.39 KB per tx warm, inside the ~11.7 KB budget. Merge children read 0.16 KB per
tx cold and 2.0 KB per tx warm from the device, and spend 10.6 us (cold) and
12.7 us (warm) of CPU per tx.

## 11. The stager (TL_D3_STX=1 with TL_D3_R3=1, W1 d3v2)

**On by default in v2 bundles** (scripts/harness/tempo sets TL_D3_STX=1 when unset; the binary's default
stays 0). Bench box A/B at 989bd41c (m4-metal-large FRA, EPYC 9254 at 4.16 GHz, performance governor, bloat10gf,
cold, MEM_CAP=24G, 60 s phases, TXGEN_PIPES=4, N=3 interleaved): TL_D3_STX=0 21,280 / 21,238 / 21,247 cold and
21,035 / 20,578 / 21,147 warm tx/s, cgroup peak 24.5-24.7 GB; TL_D3_STX=1 22,397 / 22,576 / 22,738 cold and
23,288 / 23,100 / 23,873 warm, cgroup peak 25.77 GB (the cap; the cgroup counts page cache; no OOM). Medians
+6.3% cold, +10.7% warm. Not yet measured at 75 or 100 GiB, where r3's base-generation pins (no epoch restarts
under the stager) may matter.

node/state_disk3_stx.tl (`d3x_`). With TL_D3_STX=1 at the store's open, r3 on with forked workers
(TL_D3_R3_W >= 1; inline r3 runs none), the node forks a process that owns datadir v2 from then on, so
the validator's thread does none of v2's staging, layers, union, WAL, bucket records or merges (the
Hand profile below: those were 11% of the serial thread's CPU in a build bench, 18 of its 49 us/tx on
the box, docs/engine/disk3_profile.md). Off by default until a box A/B.

- **Handing.** A sealed slot disk3 keeps (section 4's conditions: r3's last close at it, no destroy) is
  built at its keep into an entry of a shared byte ring (1 GiB NORESERVE, 1024 entries): the slot's own
  writes as `d3_stage_path` would stage them (account deletes and puts, a new code by its place in the
  shared code cache, slots with both hashed keys), r3's storage roots and bucket records of that close,
  its block and root. Its commit publishes the entry (`d3x_publish`; kept slots are a chain from the
  head, so their entries follow the published ones in commit order, and a pop cuts the ring's end,
  `d3x_cut`). A slot finalized from staging (`d3s_fin`: its two closes and the root check stay on the
  validator) is built and published at its commit. No v2 layer is kept: kept slots exist only as built
  entries.
- **The stager** takes entries in order: `v2_abort`, the staging calls, the side table's write horizon
  (`v3p_note_staged`; store/v3_pf.tl's horizon arrays are shared memory now), `v2g_buckets`, then
  started := the entry's epoch, `v2_finalize_given`, the store's root and block, done := the epoch,
  taken += 1 (futex wakes both ways). It owns v2's shared regions (`v2l_set_owner`), forks the merges
  and adopts them, and syncs the WAL itself (the syncer belongs to the node's process). It dies with
  the node (pdeath); a store call that fails sets its code, and the node exits with it (or with the
  stager's exit status, e.g. 119 from a merge's record check; 76 when neither is known).
- **The validator's reads.** It is a forked reader of v2 (node/state_disk2_rd.tl's `sd2r_*` over a
  reader slot reserved before the fork) at a view V that lags the table: a miss (`d3_acct`, `d3_slot`,
  codes) reads through it, and store/v3_rt.tl's eviction never drops an entry stamped after V
  (`v3t_evict_lim`), so a key the table does not hold last changed at or before V. The view moves on
  after each of the stager's adoptions and every 64 commits (`d3x_tick` in `d3_idle`, or again when
  the table stays over its budget; an adoption after the idle at the next block's begin, `d3x_pre` in
  `d3_begin`, before its execution and read-ahead, so no miss pays for it: the stager adopts after
  the idle almost always, since it finalizes what the commit published first; in the driver merging
  every block 0 of ~40 adoptions were seen at the idle, ~48 per 92 commits at the begin and 1-3 by a
  read, against ~40 by a read before), and to the committed head (`d3x_sync`: every entry taken first)
  before reads that must see the head itself: a committed destroy (its account's slots the table never
  read change in the store), `bk_state_has_storage`'s stored-storage checks and r3's rebuild of an
  undone wipe. The head's root and block are the last handed (`d3_head_root`, `sf_store_block`).
- **The split mempool process** pins table epoch E, waits until the stager's done >= E before it takes
  a view, and a miss holds when the stager's started is still E after the read (`d3x_miss_ok` in place
  of `v3t_rd_miss_ok`: the view is then exactly E's). With **TL_D3R_LAG=1** (on in v2 bundles since the
  box A/B: scripts/harness/tempo; bloat75gf cold 25,061 -> 29,317 tx/s, N=2, medians; the binary's default stays 0) it waits for nobody: it pins the table's newest epoch E, moves its view on only to what the
  stager finalized (done d before the move, started u after it), and a miss holds by
  `v3t_rd_lag_ok` (store/v3_rt.tl "forked readers whose store view lags the table"): every key a
  committed block changes is resident at the commit and eviction drops only entries stamped below its
  limit (the validator's view + 1, published at header word 32), so a miss read from a view holding every
  block up to d is E's value when limit - 1 <= d, u <= E, the index's move sequence (header 16, odd while
  a fill moves index cells; eviction's, before the cuckoo index) was even and unchanged around the probe
  and the read, and for a slot no wipe
  committed past d (header 24). Otherwise it pins newer and moves the view on, waiting for the stager
  only when the limit or a wipe passed every finalized block (`d3r_lag_view(need)`). has_storage's
  stored storage root still reads at E exactly (`d3r_exact`). Why: on the bench box at 75 GiB
  (docs/engine/disk3_profile.md "10 vs 75 GiB") the mempool process spent 10-23% of its time in
  `d3x_pin_wait` and its RPC stalled 0.9-1.8 s at each of the stager's merge adoptions (every ~10 s),
  4.7-6.6 s of intake lost per 60 s phase against 1.9-3.4 s at 10 GiB. Tests: tests/store/v3_rt.sh's
  lagging reader (READER=2: a ring store finalized behind the table, the owner's eviction limit at a view
  behind it) and directed reads (READER=3: the reader and the owner pass one turn at tests-only park
  points, store/v3_rt.tl `v3t_pt`, so each race happens on every run, with the reader's exact counts
  asserted): a probe parked after its key's home header while a fill moves the key to its other bucket
  (canary 8, the move sequence ignored), a lagging miss below the limit (canary 7) or behind a
  committed wipe (canary 9) parked before its store read while the stager finalizes, and a probe while
  the fill is parked inside its move (canary 14, the odd sequence's wait ignored), each caught at
  every seed; tests/node/state_disk3/run.sh's stager runs with the split mempool process and
  TL_D3R_LAG=1.
- **r3 makes no epoch restarts** while the stager runs: they would fork workers that read this
  process's summaries, which no longer follow the store. After an adoption that loaded a trie at a new
  depth no bucket records are handed (v2 rebuilds those buckets). Without restarts the workers' resident
  tries grow with every key the run touches: under the cold-heavy load (every transaction pays a
  never-touched holder) on the bench box (7d5eed04, bloat10gf, MEM_CAP=24G), each of the 4 workers'
  private memory grew 1.2 -> 4.5 GB in ~100 s, and the memory cgroup killed the node at ~243 blocks.
  Since 32bd412c, r3 restarts past TL_D3_R3_MIB per worker, with the workers forked by the stager
  (docs/engine/r3_bound.md).
- **The ring's pages given back** (`d3x_reclaim`, between blocks): every entry the stager took is dead,
  so once TL_D3X_PUNCH bytes (default 64 MiB; 0 off) below the oldest entry not taken have passed,
  their shared pages are removed (MADV_REMOVE), and 64 MiB ahead of the head are kept present (or twice
  the last entry's size when that is more, at most a quarter of the ring; each pass fills at most 16
  MiB or that much; the first window at the open, before anything forks), so the block path's entry
  writes fault no page (it replaces d3x_ahead, 59c86558, which populated only the first lap). Not while
  a build child is armed (it may copy entries that committed and were taken since its arm). Before,
  the 2 GiB ring was resident whole after its first lap (shared memory counts against the memory
  cgroup); the ring is 1 GiB now, resident only for the entries not taken yet and the window, and the
  "stx" line counts the bytes given back (punched=).
- **The merge's pages read ahead** (`d3xw_*`, TL_D3X_WARM, default 1; 0 off). When a finalize forks a
  merge the stager forks a warmer: it routes every slot of the layers the merge takes to its FS index
  position (as v2_rewrite routes), marks them in a bitmap and reads them in index order, the order the
  merge rewrites them, in io_uring batches of 256, at most 65,536 pages (256 MiB) ahead of the merge's own
  read syscalls (/proc/<merge>/io syscr) and skipping pages the merge passed. It reads into its own buffer,
  writes no shared word and holds no reader slot; it stops after the batch that sees an adoption. Mode 2
  reads every page at once in layer order (a direct-mapped filter against repeats). Why: in the 75 GiB warm
  phase under MEM_CAP=24G the cgroup's anon (~15 GB) and shared memory (~9 GB) leave 0.3-2 GB of page
  cache, so each merge re-reads the ~175k pages (~700 MB) its predecessor wrote, one synchronous 4 KiB
  pread at a time. The block path does not read them (the validator's main thread: 0 major faults, ~20 B/tx
  read), but a slow merge makes v2m_after hold the stager (its layer bounds), entries wait in the ring and the
  block path's seal waits for it (seal 1.5 -> 7.5 us/tx, single stalls of ~16 s). Mode 2 read each page ~4
  times (the filter misses) and evicted the first before the merge reached them: its merges still took ~22 s,
  57% in D state. Box A/B (m4-metal-large, EPYC 9254 at 4.15 GHz, performance governor, bloat75gf, disk3,
  MEM_CAP=24G, CPUS=0-7, 150k offered, TXGEN_PIPES=4, TXGEN_CPUS=8-23, 90 s phases, N=3 interleaved, main at
  3ba84243): off 44,453 / 45,790 / 44,420 cold and 43,663 / 43,708 / 42,974 warm tx/s; on 44,517 / 45,045 /
  44,618 cold and 44,655 / 44,776 / 44,562 warm. Medians: cold +0.4%, warm +2.3% (every on run above every off
  run). The warm phase's merges: median 6.4-6.5 s, 38-41% of samples in D state, off; 3.1 s, 6-10%, on. Device
  reads 1,041-1,184 B/tx warm off, 701-1,503 on. xe over disk3 at the same settings is OOM-killed in the warm
  phase on main with or without it (exit 137); the bisect points at 3847246d (admission's fast path from T14:
  ~16% more admitted, a1b957b5 survives with 49.2k cold / 46.5k warm). Tests: tests/node/state_disk3/run.sh
  runs the stager with merges every block at TL_D3X_WARM=1, 2 and 0, alike, each warmer printing its line
  "state_disk3: merge read-ahead pages P batches B ms T skip S naps N".
- **Merge counters and cadence.** With TL_D3X_LOG=1 each forked merge's adoption prints an "X mstat" line
  (store/v2_merge.tl): for the nonce precompile's storage (nonce_) and for every owner (all_), the slots
  staged (sl), pages read from the device (pr), page cache hits (ph), pages written (pw), bytes written
  (wb), time (ns) and buckets given and rebuilt (bg/br), plus the owners rewritten (ow); m_ fields count
  the whole merge child. At 150k tx/s offered on bloat75gf, TL_D3_MERGE_K does not set the cadence: the
  layer-byte trigger (layer bytes above half the 1 GiB budget, v2l_bytes > budget/2) forks a merge every
  ~13-14 layers whether K is 32 or 96. The line ends with joins= and joinx=: the pages the page join absorbed
  (TL_V2_JOIN, below; 0 with it off) and of them across an index chunk edge.
- **No readahead on the datadir file** (TL_V2_FADV=1, default 0 until a box A/B; docs/DISK_NODE.md 9.3):
  POSIX_FADV_RANDOM on state.v2's descriptor after each open, before anything forks, so the merge's reads,
  the warmer's and the readers' bring only the 4 KiB pages they ask for instead of the
  device's readahead window (read_ahead_kb on an md array can be 2 MiB). The stager's children inherit it
  with the descriptor. scripts/engine/mio_ab.sh's RA_KB=n arm word sets the devices' readahead instead.
  Box A/B (2026-12-01, docs/REAL_STATE.md: one m4-metal-large, bloat75gf, 150k offered, MEM_CAP=24G, N=3
  interleaved, valid under the memory rule, no Rust replay): device reads 269 -> 122 B/tx cold and 1,931 -> 682
  warm, major faults ~10x fewer, the stager's warm finalize time -43%; tx/s within the runs' spread (57,700 /
  61,671 against off's 58,321 / 58,775); warm seal rose 3.54 -> 7.85 us/tx. Default off until that is profiled.
  At 100 GiB (UNVERIFIED, before TL_V2_NRUN=1) all three switches on lifted warm tx/s 46,058 -> 57,464
  (+25%) and cut the stager's longest warm entry 11.0 -> 0.55 s; FADV alone 49,700 (docs/REAL_STATE.md).
  On main with TL_V2_NRUN=1 that gain is gone (off 57,955 warm, all three 57,309); reads still -65%.
- **The page join** (TL_V2_JOIN=1, default 0; store/v2.tl `v2_rewrite`, docs/DISK_NODE.md 7): a page the merge
  encodes again under half full takes in the owner's next page when the union fits one page. Box A/B (2026-12-01,
  the same rows): warm seal 3.54 -> 1.69 us/tx, FS pages written per slot written 0.140 -> 0.127 cold and 0.164 ->
  0.123 warm, warm device reads 1,931 -> 981 B/tx and writes 3,535 -> 3,094, the datadir after the phases 78.7-79.0
  GB instead of 80.7-81.5 (from the 48.25 GB import), merge CPU +9-14%; tx/s within the spread (57,997 / 59,840).
  Default off until N>=6 over the layout pads.
- **Readers keep unchanged index chunks** (TL_V2_RDCH=1, default 0; below, under the shared index): measured only
  only on the Hand (38-62% fewer chunk pages read per view advance); default off. With it on, a delta adoption
  also seals the chunks it rewrote (v2m_dx_ix), so a reader that keeps a node or bank buffer holds its page's bytes.
- **The ring resident** (TL_D3X_RING=N MiB, 64..1024, default the record budget's MiB / 16 within 512..1024:
  640 at 10 GiB; 0: given back as above). One block's entries and the kept chain must fit in it
  (`d3x_room` exits 95 when they cannot), so a node whose blocks carry many more transactions than the
  box's ~30k sets it higher or a larger budget. The ring
  wraps at N MiB of its mapping, populated whole at the open before anything forks and never given back,
  so `d3x_reclaim` does nothing and entry writes fault no page; N MiB of shared memory stay resident. Bench
  box (xe over disk3, 150k offered, bloat10gf, N=3 interleaved, this lane's knobs against none):
  `d3x_build` 1.01 -> 0.20 us/tx on L, `d3x_reclaim` 0.24 -> 0.
- **The seal never waits for the ring** (TL_D3X_SEALNB=1, W14; default 0, until a box A/B). Why: under xe
  over disk3 at 75 GiB a kept slot's entry is built in the seal (`ovl_seal` -> `d3s_keep` -> `d3x_build`),
  and while a merge holds the stager past v2m_after's bounds (store/v2_merge.tl) the ring fills and
  `d3x_room` sleeps until the merge ends: seals of 1-8 s, with stx waits= and L's build_us growing only while
  merges ran. With the knob: (1) xe's selection is capped (`d3x_selcap`, through xe/xe_nst_d3.tl
  `xn_selcap`, one hook in xe_pipe.tl `xe_sel_take`; the XP line's stop=4 when it binds) at the least of two
  budgets of bytes, in transactions at the bytes a transaction's entry may take (the bound in (2) of the last
  blocks of 256 or more; no cap before one), and no cap while that is 32,768 or more. Occupancy: once the
  entries not taken stayed above a quarter of the ring at each of the last 4 blocks (the stager's take rate
  below the validator's put rate, as the D1 control showed after its first long merge: waits 0 -> 34,990 with
  the ring at 390-443 MiB), a budget a block starts at 3/4 of the last block's bound and falls by 1/8 each block
  that holds, to no less than a 64th of the ring (never a stop); each block that finds the ring at or below a
  quarter raises it by 1/4, and past half the ring or twice the last big block's bound it is off. So occupancy settles near a quarter of the ring,
  the rest headroom for a merge's stall. Room: half of what the entries not taken leave below 7/8 of the ring
  (d3x_rsv's two windows out), so the next block's bound fits and (2) does not fire while the estimate holds
  (0 at 7/8: empty blocks, which consensus still makes). (2) A kept slot whose entry might not fit now
  (`d3x_snb_fits`: each account write 312 bytes, each slot write 168, the header, storage roots and bucket
  records, two windows; or a full entry table) is not kept at its seal (log: "state_disk3: the seal keeps no
  entry: used <bytes>, bound <bytes> of <ring bytes>"): its commit roots it again and builds its entry from
  staging (`d3s_fin`, the path every refused keep takes, its root checked against the sealed one, exit 73),
  and may wait there. Entries are built and published in chain order as before and a block's entry is the
  same bytes; nothing is deferred past its commit, which is not possible: a slot's writes collapse into the
  table at its commit, so its entry must exist by then. A refusal's children sealed before its commit are
  not kept either (the kept chain's rule), so after one, blocks root at their commit until one is sealed
  after its parent's commit; (1) keeps (2) from firing while its estimate holds. Counters (always on): a
  wait for the ring or the entry table over 50 ms prints "state_disk3: L waited <us> us for the stager ring:
  used <MiB> MiB of <MiB> MiB, taken <T> put <P>[, at seal|, at commit]"; xe's XP line has sealw_us= (this
  block's seal's waits), bpcap= (its selection's cap, - for none), put_b= (bytes L put in the ring since
  the last block), ring_mib= (the entries not taken), tk_n= tk_us= (entries the stager took since, its mean us
  an entry) and bpb_mib= (the occupancy budget, 0 off); the stx line ends with lwait_us= lwaits= sealw_us=
  snbref= bpn= bpmin1= bpon=, and the stager's merge stalls (store/v2_merge.tl v2m_after) are the stx2 line's
  stalls= stall_ms= stall_max_ms= st_lay= st_byt= st_wal= (`d3x_report2`). Tests knobs: TL_D3X_STALL=ms
  (from its 16th entry the stager sleeps that long once twice that passed since its last such sleep, as a
  merge's stall holds it), TL_D3X_RINGKB=N (a resident ring of N KiB, 256..65536, so a devnet's blocks fill
  it) and TL_D3X_SEALNB=2 (=1, and every third keep refused at its seal).
  Local repro (tests/node/pipe_devnet VAL_STATE=xe_d3 STEPS='1 2' PER=150 CHUNK=6000 VAL_K=2000,
  VAL_ENV TL_XE=3 TL_D3_STX=1 TL_D3X_RINGKB=3072 TL_D3X_STALL=10000, a 5-core Hand, N=1): off, one seal of
  7,265,850 us (sealw_us=7,260,707, "L waited 7260707 us ... used 3 MiB of 3 MiB, taken 17 put 22, at seal",
  stx waits=6374) and the next seals 5-13 ms; =1, no "L waited" line, sealw_us=0 on every XP line, the
  longest seal 16.3 ms, the cap falling 5,023 -> 2,538 -> 165 -> 0 while the stager was held and back to
  ~9,000 after, no keep refused (snbref=0); both arms every one of the 151,000 transfers on the chain and
  REF's replay all_ok.
  tests/node/state_disk3/run.sh's stager section runs =1 under TL_D3X_STALL and =2 with merges every block:
  alike, with keeps refused and handed at their commit under =2.
- **The shared index** (TL_V2_SHX, default 1; store/v2.tl `v2sx_*`): a view advance to a new generation
  reloaded both page indexes on the validator's thread (`v2_rd_load`: every chunk page read, checked and
  copied, ~30 ms a generation at 10 GiB). The stager loads the same chunks at its adoption and copies its
  directory and chunk buffers into one of three banks of shared memory mapped before its fork
  (`d3x_sx_pub` after `v2_finalize_given` and `d3x_r3_settle`); a reader moving to that generation
  points `v2x_dir` and `v2x_cb` at the bank (`v2sx_install`) after checking every directory record (both
  keys, page id, checksum) against the meta chain it parsed itself, and a generation with no bank loads
  as before. A bank is rewritten only when its generation is below every pinned reader slot's but r3's
  workers' (`d3x_sx_min`; those the stager forks read through its own index, those forked at the open
  predate the banks): a reader pins a generation before it installs its bank, a forked child inherits
  its parent's pointers with a slot pinned at that generation or older, pins only grow, and a bank is
  written whole before its state word names it, so no process reads a bank being rewritten. An advance
  an adoption asks for (`d3x_pre`, `d3x_tick`, `sd2r_begin`) waits up to 250 ms for the stager to have
  handled the newest generation (`v2sx_view_ready`), so it takes the bank. Memory: three banks of the
  index's size (~80 MB each at 10 GiB). Bench box (xe over disk3, 150k offered, bloat10gf, the same
  binary with TL_V2_SHX=0 and 1, N=1 and N=2): `d3x_pre` 0.68 -> 0.53 and 0.46 us/tx on L, the indexes'
  share of `v2_rd_load` 1.07 s -> 0.61-0.64 s a minute, with 12 of ~31 generations taken from a bank:
  the split mempool process (TL_D3R_LAG=1) keeps its slot's pin generations behind the validator's, so
  every bank is soon at or above it and the stager skips the rest (sxskip). Beside the index a view
  advance pays the meta chain's parse (~28 ms at 10 GiB) and the layers' union and pins (~35 ms): see
  the memory line's ldm_us and view_us.
  **TL_D3R_SXOWN=1** (default 0, until a box A/B): the slot the node reserves for the split mempool
  process at the open is pinned at the open's generation until that process makes its first state call,
  and later at whatever generation it last moved to, so an idle mempool process holds every bank. With
  the knob (`d3_sxown`, read at the reservation, before the stager and the mempool process fork, so
  both see it) that process installs no bank (`v2sx_refuse`: each generation it moves to loads into its
  own directory and buffers, as before the banks), an index it inherited from the node that is a bank's
  is loaded again in `d3r_start` before any read (nothing in it read the store before), and the stager
  leaves its slot out of the bank rule (`d3x_sx_min`). Its miss path checks it holds no bank
  (`d3r_miss_ok`, exit 98). Tests (tests/node/state_disk3/run.sh sx_runs, SX_ONLY=1): with the mempool
  process idle (no split prefetch) the banks were published for 3 of ~62 adoptions (skip=59); with the
  knob 62 were published, none skipped, 56 installed by the validator, runs alike; busy alike too; canary
  TL_V2SX_CAN=3 (the mempool process installs banks all the same) caught by the miss check.
- **The Nonce owner's run** (TL_V2_NRUN, default 1 since the box A/B below; store/v2.tl `v2nr_`, its counters' sums
  and X mstat fields store/v2_nrun.tl). The Nonce precompile's storage is one FS run that every merge dirties whole
  (ring replaces, seen inserts and deletes over hashed keys), so today's per-page rewrite reads and writes
  each of its pages every merge and never coalesces neighbours. With TL_V2_NRUN=1 the store's open names
  the precompile's hashed owner (state_disk3.tl, beside `v2w_config`), and a commit or merge that has
  staged slots for it and does not wipe it rewrites the run in one pass (`v2_rewrite_run`): its
  pages streamed in index order (`v2_pget`), each decoded and merged with the sorted staged slots,
  the records cut into full pages at strict fences, every old position replaced in order with the new
  pages under the position being consumed (the wiped path's op pattern spread across positions), so no
  more than a page of records is held (V2_MRCAP never binds). When the batch holds fewer staged slots than the
  run has pages, a page no staged slot reaches is kept as it is, so a merge that touches a few pages of
  a big run rewrites only those; with a slot a page or more (a busy owner) every page is cut again, which
  also packs the split pages an import or the old path left. Pages, the index, the WAL, the superblock,
  the roots and every reader stay as they were; only how the same sorted records are cut into pages
  changes. With TL_D3X_LOG=1 each adopted merge's X mstat line (below) ends with nr_ fields, and an
  in-line merge, which has no adoption, prints that line with k=0, the counters' words 0 and its nr_
  fields: the run's rewrites, old positions, source pages read from the device and from the page cache, pages and records
  written, fill (the bytes the pages use, header and directory included, in permille of their 4,096 bytes), the
  rewrite's ms, the owner's rewrites on the old path (wiped, a new run), the FS rewrite's and the whole merge's ms,
  the in-line merges so far, pages kept and runs rewritten whole. A broken encoder invariant in the run rewrite
  halts with the old encoder's codes (106, 107); a page that fails TL_V2_NRUN_CHECK is corruption (94).

  | Switch | Default | What |
  |---|---|---|
  | TL_V2_NRUN | 1 | 1 (any value >= 1): the Nonce owner's run rewritten whole and packed; 0 the per-page rewrite |
  | TL_V2_NRUN_CHECK | 0 | 1: every page the run rewrite writes decoded back and compared with its records (a difference is corruption, exit 94) |
  | TL_V2NR_CAN | 0 | tests: 4 one old position's Replace dropped |

  Box A/B on main 90a9cfd, where TL_V2_NRUN=1 became the default (2026-12-01; m4-metal-large, EPYC 9254,
  clock gate 4,060 MHz on cores 0-7, nothing else on the box; bloat75gf, stage100 load at 150k offered,
  CPUS=0-7 MEM_CAP=24G COLD=1, 90 s phases, TL_D3X_LOG=1; interleaved 0 1 1 0 0 1, N=3 an arm; every
  row valid under the INVALID(mem) rule, anon+shmem 75-81% of memory.max; medians, cold / warm):

  | | disk3 NRUN=0 | disk3 NRUN=1 | xe over disk3 NRUN=0 | xe over disk3 NRUN=1 |
  |---|---|---|---|---|
  | tx/s | 56,772 / 52,191 | **58,004 / 64,242** | 69,346 / 41,932 | **78,816 / 78,769** |
  | warm block p99 ms | 924 | 863 | 5,611 | 1,143 |
  | longest merge s | 16.9 | 11.6 | 17.7 | 12.4 |
  | merge writer device writes KB/tx | 2.09 / 2.33 | 1.54 / 1.44 | 2.15 / 2.31 | 1.52 / 1.43 |
  | merge children device reads KB/tx | 0.16 / 2.06 | 0.11 / 0.80 | 0.20 / 3.20 | 0.07 / 0.84 |
  | merge CPU us/tx | 10.1 / 12.3 | 8.9 / 8.8 | 10.4 / 13.0 | 8.9 / 8.6 |
  | node cgroup CPU us/tx | 81.1 / 81.5 | 79.5 / 76.4 | 71.4 / 76.9 | 69.0 / 68.1 |
  | Nonce owner pages written a merge | 131k / 153k | 78k / 78k | 139k / 151k | 78k / 76k |

  disk3 +2.2% cold and +23% warm, xe over disk3 +13.7% cold and +88% warm (ranges apart in both warm
  columns). At NRUN=0 the Nonce owner is 87-89% of a merge's FS pages written and preads (X mstat); at
  NRUN=1 every busy merge rewrites it whole (nr_whole = merges) at 993 permille of 4,096 bytes. An
  earlier N=5 A/B of the pre-landing code (bloat75gf, same load) agreed: disk3 55,678 / 54,728 ->
  57,896 / 61,806. Rust tempo 1.19.0 replayed every block of a disk3 NRUN=1 chain (bloat10gf, 373
  blocks), an xe-over-disk3 NRUN=1 chain (417 blocks) and a disk3 NRUN=0 control (366 blocks), all_ok;
  the 75 GiB chains were not replayed (docs/REAL_STATE.md). At 100 GiB in the disk budget's mode
  (WORKLOAD=disk LOAD_DROP=1, bloat100gfs, ~750 tx/s) a merge carries too few Nonce writes for the
  whole-run path (nr_whole 0, ~20k Nonce pages a merge in both arms) and the arms are alike. Keeping
  the run resident in shared buffers as well (an NRUN=2 prototype, no preads) took warm merge reads to
  0.40 KB/tx but cost more merge CPU and was no faster than NRUN=1, so it is not here.

  These deltas are 90a9cfd's. At 0e55682b4 (2026-12-02, N=3, Rust-replayed, all 12 chains all_ok; docs/REAL_STATE.md) the
  NRUN=0 control measured 61,841 warm on disk3 and 78,178 on xe over disk3, and NRUN=1 measured 61,882 (flat) and
  86,004 (+10%), with merge writer bytes -33% on disk3.

  Tests: tests/store/v2_dst.sh, v2g.sh and v2_kill.sh run their drivers at TL_V2_NRUN=1 (the run owner:
  the driver's owner with the most slots), canary 4 caught by the index checks or the state comparison;
  v2_dst.sh's TL_V2_DST_K8 runs (slot hashes in groups that share their first 8 bytes, at NRUN 0 and 1)
  reach both encoders' strict-fence cut (bugrev/v2_fence_cut, bugrev/v2nr_fence_cut); tests/store/v2_dx.sh
  runs its 60,000-slot delta-adoption arms at NRUN 0 and 1 (TL_V2_NRUN_CHECK=1; packed, nr_runs > 0);
  tests/node/state_disk3/run.sh `nrun_runs` (NRUN_ONLY=1) runs the nonce workload in-line and under the
  stager, destroys too, at 0 and 1 with merges every block and every 32, TL_V2_RECHECK=1 and
  TL_D3H_CHECK=1: every G/E/R/C line as full mode's and the precompile's db state alike across the arms,
  and arm 1 killed and reopened.
  **TL_V2_RDCH=1** (default 0, until a box A/B; store/v2.tl `v2rc_*`, docs/DISK_NODE.md 9.6): a view advance
  that loads (no bank, a refused bank, TL_D3R_SXOWN=1's mempool process, TL_V2_SHX=0) reads again only the
  chunks whose directory record (both keys, page id, checksum) the new generation changed and keeps the
  reader's own buffers for the rest; one moving off a bank copies the bank's unchanged chunks and checks the
  bank's state word after the copy (a full load, rdch_fail, when the stager rewrote it meanwhile). The bank
  install itself is unchanged (every directory record checked, then the pointers switched). The L line then
  ends "rdch_ld= rdch_keep= rdch_copy= rdch_read= rdch_full= rdch_fail= rdch_chunks= rdch_us=" (the
  validator's own advances; v2rc_stat). What it can save is the chunks no merge touched: P pages a merge
  rewrites at random touch about C(1 - e^(-P/C)) of C chunks, so the saving is large only when a merge's
  rewritten pages are few against the index's chunks (hot keys, frequent merges) and small otherwise
  (est.). Tests (sx_runs): rdch (with banks), rdch-own (TL_D3R_SXOWN=1), rdch-off (TL_V2_SHX=0) and
  rdch-chk (TL_V2_RDCH=2: every kept chunk compared with its page) alike, rdch_ld >= 1 and rdch_fail = 0
  (the node's delta adoption seals the chunk buffers it rewrote with RDCH on, so a bank's or a forked
  reader's buffers equal their pages: docs/DISK_NODE.md 9.6);
  rdch-can (TL_V2_RDCH=7: each load keeps one changed slot-index chunk as it was, no banks) caught.
- **Memory line**: every TL_D3_MEM idle passes between blocks (default 64; 0 none) "state_disk3 mem:
  r3 MiB s max m table MiB t budget MiB b ring MiB r freed MiB f pinned p skipped k": r3's workers'
  trie nodes in use (r3_wstat 7, 128 bytes a unit) summed and the largest worker's, the record table's
  entries and its budget, the stager ring's bytes not taken yet, and given back so far, the entries the
  latest eviction pass walked past pinned (v3t_stat 12 and 13) and the idle passes skipped (14). Then "state_disk3 L: commits= pre_us=
  build_us= reclaim_us= c1_us= hf_us= x_us= commit_us= views= view_us= sxi= sxf= sxb= ld0_us= ldm_us= ldi_us=
  sxpub= sxskip= hfb= hfk= hfr= minflt= majflt= pop_mib=": the validator's us so far in `d3x_pre`, `d3x_build`, `d3x_reclaim`,
  `d3s_commit1`, `d3hf_step` and `d3_commit_to` (its idle included), its view advances and their us,
  the shared index's installs, loads without a bank and banks refused, `v2_rd_load`'s us in its reset,
  meta chain and indexes, the banks published and generations skipped, and the feeder's buffers adopted,
  indices skipped as resident and entries inserted, and the validator process's minor and major page
  faults so far (/proc/<pid>/stat fields 10 and 12, `d3x_pfld`) and the record table's MiB populated
  (`v3t_populate`): divided by a load's included
  transactions, each stage's us/tx on L, and over commits= its faults a block.
- **Timings** (A0 of docs/EXEC_ENGINE.md idea 6; no behaviour change but the one below). The stager watches
  each merge child it forks (`d3x_mwatch`, each turn of its loop and before each entry: /proc/<pid>/stat for its
  state and CPU, /proc/<pid>/io for write_bytes, counted as the child dirties pages, final once it is a zombie) and
  adopts a child it saw end before the next entry, timed (`d3x_adopt_pre`; `v2m_after` would adopt it at the end
  of that entry's finalization, so the order of entries and adoptions is the same). A child that ends during a
  finalization is still adopted there (counted as adin, untimed). With **TL_D3X_LOG=1** (default 0) the stager
  prints one line per entry, "X n=<block> q=<entry> lag=<entries waiting> fin_us=<the entry's staging and
  finalization, adoption included> gap_us=<since the last finalization> ad_us=<its timed adoption, 0 none>
  w=<unix ms> wal=<its v2 WAL record's padded bytes> wsl=<the record's slots> wns=<of them the Nonce precompile's>", one per merge child it reaps, "X merge n=<store block> k=<layers> dur_ms=<fork to exit as seen>
  wb=<bytes written> cpu_ms=<user + system> exact=<1: read as a zombie> w=", one per restart it settles, "X settle
  q=<entry> wait_ms=<a merge in flight waited for; stream: the fork to the validator's hold> merge_ms=<the in-line
  merge> k=<layers> mode=<0 merge, 1 stream> w=", and the mempool process one per pin that waited 10 ms or more,
  "X pinwait ev=<epoch> ms= w=" (every wait's ms summed on its "rd" line as pinwait_ms=). Each line is one write;
  the P lines' root_us gives each restart block's root. The same switch makes every forked merge count per owner
  (store/v2.tl `v2oc_*`, into a shared page the store maps before the merge's first fork) and its adoption print
  one more line from store/v2_merge.tl (`v2oc_say`), "X mstat g=<generation> k=<layers> nonce_sl= nonce_pr=
  nonce_ph= nonce_pw= nonce_wb= nonce_ns= nonce_bg= nonce_br= all_ow= all_sl= all_pr= all_ph= all_pw= all_wb=
  all_ns= all_bg= all_br= m_pr= m_ph= m_pw= m_wb= m_ns=": nonce_ the Nonce precompile's storage, all_ every owner,
  over the merge's FS rewrite (staged slots, FS pages read from the device and hit in the page cache, pages
  written and their bytes, ns; ow owners rewritten) and its storage tries' dirty buckets (bg given a bucket record,
  br rebuilt), m_ the whole child (root, FA, TT, index and meta pages too); with TL_V2_NRUN the Nonce owner's
  run's nr_ fields follow on the same line (above).
- **TL_D3X_SETTLE=stream** (A1; default merge). A restart under the stager forks the new workers over the pages as
  they are, at generation G, instead of merging every layer first (`d3x_r3_settle`, 5.3-8.4 s in box runs): the
  stager publishes G (D3X_R3G), forks, answers P = q, and takes no entry and adopts nothing until the validator
  holds its store (D3X_R3HELD). The validator moves its view to the stager's newest (`d3x_advance`: every entry
  before P, generation G; exit 74 with error 124 when the view is not that store), holds it (its reader slot pins
  the layers and the pages), streams the finalized layers above the pages into r3 (`d3x_r3_layers`, store/v3_r3p.tl
  `v3p_catchup`, as a restart without the stager does, section 4), then the entries from P (`d3s_xcatch`). A merge in
  flight goes on beside the restart: it writes only pages no superblock names, and the workers' slots pin G. Tests:
  the stager restart section at 1 and 2 workers and with a merge forked every block, alike to full mode; canaries
  1 and 2 in both modes and 4 (the newest layer not streamed) caught.
  Box A/B (docs/REAL_STATE.md, "Stager timings and the streamed settle", N=1 per cell): **it fails, and merge stays
  the default.** The settle drops from 2.8-7.7 s to 0.05-0.39 s, but the restart block's root does not: cold-heavy
  at 10 GiB 8,406 tx/s against merge's 9,605, restart roots 4.3-11.3 s against 4.0-9.5 s, block p99 7.1 s against
  0.57 s. At 75 GiB with TL_D3_R3_MIB=512 it collapses (cold 442 tx/s against 2,186): the catch-up puts up to K
  finalized layers (k = 14-49 at the restarts) into the new workers' pools, which then pass the budget at once, so
  r3 restarts every block. A restart's root is the workers' catch-up and rewarm, not the merge; under 1 s needs r3
  bounded without restarts (docs/engine/r3_bound.md), not a faster settle.
- Counters: the line "stx built= kpub= fpub= cut= drains= advances= waits= bytes= stms= rec= taken=
  xrest= xcat= unreaped= punched= padv= views= viewus= radv= radvus= adopts= adms= admax= adin= merges= mergems=
  mergemax= mergemb= mergecpu= settles= settlems= settlemax= gapmax= xdefer= lwait_us=
  lwaits= sealw_us= snbref= bpn= bpmin1= bpon=" after r3's (`d3s_report`; the last seven: "The seal never waits
  for the ring" above), then "stx2 app_ms= fin_ms= aft_ms= stalls= stall_ms= stall_max_ms= st_lay= st_byt= st_wal="
  (`d3x_report2`: the stager's apply time by phase and v2's merge stalls by the bound that held):
  padv the views moved at a block's begin (`d3x_pre`), views and viewus every view advance and the us
  in them (`sd2r_advance`), radv and radvus those a read made (`sd2r_begin`). The node prints the same line, prefixed "state_disk3 ", after each
  "state_disk3 mem" line (every 64 blocks; `d3_memline`).
- **Forks of the validator** (W1, read off the code and tests/node/tlnet/verify_net.sh). At startup only:
  r3's workers (store/r3.tl `r3_fork_workers`), the stager (`d3x_open`), the nonce feeder (node/state_disk3_hot.tl),
  the split mempool process (node/spv.tl), sender recovery workers (node/voter.tl `vt_vs_start`), receipt
  classifiers (node/propose.tl `rcw_fork`), RPC front workers (node/rpc_workers.tl), the metrics process
  (node/val_harness.tl `vh_go`) and the sender (net/peers.tl, TL_NSEND=1). While it runs, only without the stager:
  the merger (store/v2_merge.tl `v2m_fork` under `v2m_after`, from `v2_finalize_kept` and `v2_finalize`: every 32
  finalized layers, `v2w_kk`, or past the layer budget or a quarter of the ring), r3's restarts past TL_D3_R3_MIB and,
  with TL_D3_R3=0, v2's root workers. With the stager (every v2 bundle, scripts/harness/tempo) those are the
  stager's own forks (`v2m_fork`, its warmer `d3xw_after`, `d3x_r3_fork`), and the validator forks nothing after
  startup. Never on a running node: TL_PAR's workers and vpx (`if_par_veto`), the speculative child (disk3 builds
  inline), the build child and verifier workers (sections 12 and 14: only their test drivers arm them); xe's forked
  reader (D3_XE=1) forks at the open. No MADV_DONTFORK around the merger: it reads the validator's v2 state copy on
  write, the store's private mappings (v2's level arrays, V2_LVB, the largest) held ~42 of the validator's ~57 MB
  dirty in verify_net's run and the program image's BSS, which every child needs, ~13 MB, against 1.5 MB in the
  node's own large mappings (its "node: pool" lines), so leaving those out would spare at most ~400 faults a merge
  (~12 a block). verify_net.sh now runs disk3 as the harness does (TL_D3_STX=1, TL_D3R_LAG=1).
- Tests (tests/node/state_disk3/run.sh, the stager section): every G, E, R and C line alike at 1 and 4
  workers with the store's root after every commit the head's (the driver's check, after the stager
  took every block), most blocks from their keep, 48 of 48 pipelined; inline r3 runs none; merges every
  block and every 32 with every merge checking the records (TL_V2_RECHECK=1); a 1 MiB budget; the split
  mempool process (TL_SPLITVAL=1 TL_V3_PF_SPLIT=1 at TL_V3_PF_BLK 1 and 0); the pipelined phase; the
  nonce workload with TL_D3H_CHECK=1, destroys of the precompile too; kills and reopens; canaries (a root
  off by a bit, a record off by one with exit 119, the attach's keep with the open block shown) caught.

## 12. The forked build child (W1 d3child, node/state_disk3_kid.tl)

The next leader's build of block N+1 runs in a forked child on top of P (a sealed, verified block not
committed yet, possibly several pending slots above the committed head), as pr_fx_child does on full state,
and leaves its block's write set for the validator to load. W3 owns the glue (pr_fork, the take); this is
the store's side. The child reads as a forked reader (section 3.1) whose private overlay holds, as a base
layer below its journal, the writes of the path from the committed head to P.

**The API for W3** (all on disk3 builds; full mode keeps its own ovl_dump/ovl_load):

| Where | Call | Semantics |
|---|---|---|
| validator, before the fork | `d3c_arm(d32: u64) -> D3cArmed` | P's digest (0 or the head's: the committed head). The validator must stand at P (`ovl_open(P)` or right after sealing P) with no block open, or an empty one. Returns the child's token (its v2 reader slot id + 1), or 0: refused, build in this process (a child still armed, P not where it stands, a path longer than the table's slots, an export that does not fit, no free reader slot). Cost: the export of path slots the stager's ring does not hold (none when every pending slot was kept with the stager on). |
| child, right after the fork | `d3c_claim(a: D3cArmed) -> u64` | Claims the reader slot (`d3r_start`, `v3t_rdhold_set`) and preloads the base; returns 0 or exits (81 the ring moved under the copy, 83 not armed or a malformed op, 84 the base does not fit the overlay). Then: `state_begin_block(N + 1, 0)` (the parent root is not checked in reader mode), execute, `ovl_seal(d)` (it records the digest; the block stays the overlay it dumps), `ovl_dump(d or 0, out, cap)`. Never `ovl_open`/`ovl_home`/`ovl_drop`/`ovl_commit`/`bk_state_commit` (93); `state_root` answers IF_UNAVAILABLE (the validator roots: its r3). A has_storage it cannot answer exactly exits 82. |
| validator, after the fork | `d3c_park(a: D3cArmed, pid: u64)` / `d3c_unarm(a)` | The child's pid parked (fork ok) or the slot given back (fork failed). |
| validator, once the child reads no more | `d3c_reaped()` | Reaped, or it published its write set (it reads nothing after): the slot unpinned and free for the next arm. |
| validator, the take | `ovl_open(P)`, `state_begin_block(N + 1, root(P))`, `ovl_load(p, n) -> IF_OK/IF_INVALID`, then root (r3 close) and `ovl_seal` | Applies the write set to the open block through the table's write calls (journaled, streamed into r3, kept by the seal). IF_INVALID: a bad record, no block open, another process, or a child a commit off its path tainted (`d3c_ws_ok() == 0`): drop the block and build in this process. |

**The claim's view.** The child's claim (`d3r_start`) takes a view of the store; it loads the v2
index again (`v2_rd_load`, a whole generation's chunks) when the store's generation is not the one
whose parsed index it inherited. `d3c_arm` first moves the validator's own view on after any
adoption since (`d3x_pre`, as at a block's begin), so the child inherits the current index; an
adoption that lands after the fork (while the claim waits for the stager to finalize the pinned epoch)
still makes the child load it. The driver's "kid" line counts it: claim_us (the claims' view, us) and
reloads (claims that loaded another index): 1-8 of ~70 claims before, 0 after, in the driver merging
every block.

`d3c_child()` is the parked pid, `d3c_stat(i)` the counters. The token is session D3cKid (made only by
`d3c_arm`, which refuses while one is armed; ended once per process: the child's claim, the validator's park or
unarm; a parked one comes out only to be released, by `d3c_reaped`), so a second claim from one arm is 123 and a
claim of an unchecked arm 127; only the session's steps write `d3c_tok` (122).

**The base.** For each slot of the path, oldest first: a kept slot at its bottom with the stager on hands
its ring entry (section 11: built at its keep, staging ops with raw keys, in shared memory mapped before
any fork), whose ops the child reads straight from the ring through a 192-byte scratch (no copy: the ring's
pages are shared, a copy's would fault in); the rest (no stager, a slot not kept: a destroy, a root not from
r3's close at it, another fork's chain) are exported by the validator at the arm into a private buffer the
child inherits: every account they wrote once (a delete first when the position's newest wipe of it is
theirs, then its value at P when it exists), then every slot they wrote once at its value at P. Kept slots
are a chain from the head, so the ring part is a prefix of the path and the export its suffix; applied in
that order with write positions that only grow, a delete (a wipe in the overlay, `d3r_base_del`) zeroes
every slot of the account the base does not hold after it. In the random workload's runs about 25% of path
slots came from the ring with the stager on (31 of 104 in seed 1; the rest are the random parents' forks).
After applying the ring ops the child checks two words the validator publishes before it writes the ring:
the lowest position a cut moved the head back to since the arm (`d3x_kid_arm` resets it; a cut of another
fork's kept slots above the child's entries does not stop it) and the ring's write end (`D3X_HMAX`,
before every `d3x_app`, and up to 64 KiB ahead of the slot ops `d3x_build` writes in place, `d3x_rsv`, once
that much room was checked). Bytes [s, e) of its entries were not rewritten when no cut went below e and the write
end is within a ring's size of s; else exit 81, and the validator builds in its own process. A malformed or
oversized op in a ring entry checks the ring first (81 when it moved).

**The reader's overlay with a base** (node/state_disk3_rd.tl): base records carry written word 1, the
block's writes 3 (bit 1: ovl_dump's records); the overlay is read with a base held even outside a block
(`d3r_ov`); a block's end undoes its journal and drops only the records it made (`d3r_to_base`: no base
record's probe chain runs through a cell made after the base). The index is sized for the base
(`d3r_base_begin(nops)`, section 14): a base leaves the block 32,768 accounts and 131,072 slots, and fits
up to 229,376 accounts and 917,504 slots (84 past it; before, it had half of 65,536 / 262,144).

**The write set** (`d3r_dump`): node/state_full.tl's records (kind 1 account 144 B, kind 2 slot 96 B, kind 3 code
48 B + the code padded) plus kind 4 (8 kind | 24 address) for an account the block destroyed, first; kind 3
for a code the block set that the shared cache does not hold, before its account; then each slot the block
wrote that reads its value (one written before the block's own destroy of its account reads zero, which
the kind 4 gives). Full mode's ovl_load refuses kind 4, so a disk3 write set never loads there. `ovl_load`
applies kind 4 and kind 1 with exists 0 as a destroy (of an account that exists), kind 1 as `d3s_aput`, kind 2
as an sstore (nothing when it holds the value), kind 3 into the shared cache after checking its hash.

**Soundness.** The child pins a committed epoch at its claim and at its block's begin, and a newer one when
a value it reads is newer. Nothing but P and the slots below it commits while it is armed: `d3_commit1(x)`
calls `d3c_commit(x)` first, which lets the path's slots commit oldest first (slot and digest as the arm
recorded them) and otherwise kills the parked child (SIGKILL, before the commit writes anything) and taints
it (`ovl_load` refuses until the next arm), so W3 need not remember. Every epoch the child can pin is then a
prefix of the path, whose writes the base shadows with the same values (a committed wipe zeroes committed
values of slots the base does not hold; the base's wipe zeroes them too). Eviction and the stager's lagging
view only change where a committed value comes from (the forked-reader rules of sections 3.1 and 11), never
which committed values exist up to the pin. Codes the path set are in the shared code cache before the
fork. has_storage (EIP-7610): the reader answers from the overlay (base and block), the visible wipe and the
stored storage root; over slots the overlay zeroed with stored storage left, or a zero (unknown) stored root
from a given finalization, it would need the store's slots listed, so the child exits 82 there (`d3c_inexact`;
0 of ~140 children in the gate's seeds, 1 in seed 4's dropped-wipe canary run). A block whose write set
would carry an account left absent without a destroy (no write call makes one) dumps nothing.

**Tests** (tests/node/state_disk3/run.sh `kid_runs`, KID_ONLY=1; src-tl/tests/d3c_front.tl drives
drivers/node_state_disk.tl's random phase, whose `d_kid` full mode answers 0): TL_D3C_T=1 builds half the
blocks opened 1-3 pending slots above the head in a child and loads them (68 and 75 per seed at 300 steps),
alike with full mode under v2's roots, r3 inline, the stager at 1 worker and at 2 with a 1 MiB budget;
TL_D3C_T=2 forks watchers that read all 17k keys the workload can touch, three rounds each, while the
validator goes on (its path's commits, evictions, drops; 14-19 alike per run, 4-7 killed by a commit off
their path); any child exit but 0, 81, 82 fails, so no child reached the table's writes (92) or r3's stream
(100). Canaries: no base (TL_D3C_CAN=1, 3 of 3 seeds and their watchers read bad), the base's wipes dropped
(2, seed 1), the ring moved (3: every child with ring entries stops 81, alike), a table write (4, 92), r3's
stream (5, 100).

**Smoke** (this Hand, shared and noisy: ratios only; TL_D3C_BENCH=10000: chains of 1-3 blocks of 10,000
writes each from the head, N=3 interleaved rounds). With the stager (every slot a ring entry): the arm 4-23
us (no export), the child's base 2.8-7.0 ms for 1 slot (9.6k ops), 4.1-9.2 ms for 2, 5.7-12.3 ms for 3
(28.9k ops): about 0.2-0.3 us per op past a fixed ~2.5 ms, the first-touch faults of the overlay's
index (4 MiB of slot cells; the private pages are new in the child). Without the stager (export): the arm
1.2-3.1 ms per 10k-op slot on the validator (the export walks the slots' version lists), the child's base
2.6-3.1 ms for 1 slot, 4.4-5.7 for 2, 6.1-7.4 for 3. The index first: an index sized to the base (or huge
pages for it) would take most of the fixed part.

Next (W3's glue): call `d3c_arm` where pr_fork forks (after sealing P), `d3c_claim` in its child before the
first state call, `d3c_park` after the fork and `d3c_reaped` in pr_fx_reaped / pr_fx_end (or once the child
posted), and `ovl_load` in the take; lift if_par_veto for that fork only (sb_store_load sets it for every
fork).

**W3's glue (node/state_disk3_fx.tl).** node/propose.tl's pr_fork forks this child on disk3 (it built
on the validator's thread before: tests/node/tlnet/pipe_spec.sh showed spec forks 0 on disk3). The
backend hooks `ovl_kid_*` (stubs in node/state_full.tl and node/state_store.tl, and in
node/state_disk3_fxs.tl for the disk3 builds without propose.tl; the validator builds link
node/state_disk3_fx.tl in its place):

- pr_fx_spawn's fork: `ovl_kid_pre(P)` before it (`ovl_open(P)`, `d3c_arm(P)`, the token parked through the
  fork with pid 0), `ovl_kid_claim` in the child (`d3c_unpark`, `d3c_claim`), `ovl_kid_post(pid)` in the validator
  (`d3c_unpark`, `d3c_park` with the pid), so the fork and its child block stay pr_fx_spawn's. A refused arm returns no child: pr_fork builds in this process as
  before. Off by default: without `TL_D3_FX=1` every arm is refused (the A/B switch: the same binary builds on the thread).
- The child (`ovl_kid_child`, from pr_fx_child): pr_begin's selection, positioned by `ovl_kid_at` (from
  pr_reapply: the parent record only, no overlay move), executed with the state root deferred
  (node/import.tl `imp_b_defer`, as node/pipe.tl pp_xbuild: transactions root, receipts root and bloom
  here, BLOCKHASH(P) the real hash), the block's bytes with a zero state root, its receipts (`vt_rx_put`)
  and its write set (`ovl_dump(0, ...)`) into pr_fx's mapping, then its state word and exit. A struck
  transaction or nothing selected fails it (the proposal builds in this process).
- The take (`ovl_kid_take`, from pr_fx_take after the child's state word): `ovl_open(P)`,
  `state_begin_block`, `ovl_load`, `state_root` (r3), the root written into the header's 32 bytes (the RLP
  lengths are unchanged), the real digest, `vt_node_keep`, `ovl_seal`, VALID. The child's own digest
  never leaves it; the block proposed is rooted by r3 over P and the child's writes.
- `ovl_kid_gone` (pr_fx_reap: the child published or was killed and reaped) is `d3c_reaped`. A child that
  stopped without its state word (81, 82, a halt) is waited for until the build deadline, then counted lost.

**Measured, lone validator at 150k offered (2026-11-30, branch wip/disk3-spec-fork2, not landed).** An
m4-metal-large bench box (EPYC 9254, FRA, server sv_MDEOaP4KyawgB, governor performance, 48 busy loops
3,417 MHz: the three boxes offered that day all read 3,410-3,425), bloat10gf, CPUS=0-7 MEM_CAP=24G COLD=1,
TXGEN_CPUS=8-23 TXGEN_PIPES=4 LOAD_ACCOUNTS=1250 --max-pending 0, scripts/storage/run.sh load, one
binary, rotated, N=3. A lone RPC-fed validator builds nothing speculatively (val_glue vg_spec_fed), so
TL_SPEC_LONE=1 turns that on for the measurement: d3 is plain disk3 (no speculative build), fx is
TL_SPEC_LONE=1 TL_D3_FX=1 (every block built by the forked child), sp is TL_SPEC_LONE=1 TL_D3_FX=0 (the
speculative block built on the validator's thread between messages, pr_sp_build).

| 150k offered, N=3 | d3 | fx (forked child) | sp (speculative, on the thread) |
|---|---|---|---|
| Included tx/s, cold | 52,118, 53,988, 52,043 (52,716) | 26,084, 25,361, 25,438 (25,628): **-51.4%** | 49,169, 49,200, 49,004 (49,124): -6.8% |
| Included tx/s, warm | 49,076, 51,110, 54,008 (51,398) | 24,067, 26,433, 26,226 (25,575): **-50.2%** | 51,049, 51,456, 51,178 (51,228): -0.3% |
| Execute, us/tx (P x=, blocks of 500+) | 10.03-10.09 (16.1-16.4k txs a block) | 16.44-17.09 in the child (11.4-11.7k): 1.64-1.69x | 9.59-9.66 (pre=2) |
| Build, us/tx (P b=) | 12.7-13.1 | 22.0-23.3 | 11.6-11.7 |
| Fork / take, per block | - | 11.5-12.5 ms / 103-107 ms (~9 us/tx: ovl_load, r3's root, seal) | - |
| Proposal wait (wait_us) / interval | 211-215 / 323-327 ms | 369-375 / 459-465 ms | 2.1 / 323-327 ms |

The child is 1.6-1.7x slower per transaction than the inline build, and its take puts ~9 us/tx back on the
validator's path after it, so the fork halves the lone validator's rate: TL_D3_FX stays off by default.
Building the next block on the thread between messages (sp) ties.

Where the child's time goes (perf on CPUs 0-7, 40 s of the cold phase, 1999 Hz, symbols from the
bundle's syms; CPU per included transaction): the child 28.9 us/tx against the inline validator thread's
13.4 (its whole thread). Kernel 6.95 against 0.26 (pages zeroed on first touch, the exit's page-table
teardown, copy-on-write copies, store preads); v2 store lookups (v2l_, v2x_, v2lu_, v2q_) 3.51 against
0.67; the forked reader's base lookups (d3r_afind, d3r_sfind) 1.28 and view/cache 0.75, neither on the
validator; table reads at the epoch (v3t_rd_*) 1.59 against 0.84; the handler 5.82 against 4.95; the
JIT (roots and hashing, now the child's) 3.20 against 1.58. Its counters (the stats line's kids
txs/reads/store/cache/minflt/claim_ms): 26.5 reads a transaction, 0.57 of them from the store and 0.58
from the epoch cache, 2.25 minor faults a transaction (20.5k a child), claim 0.15 ms and base preload
8.3 ms a child. The validator, meanwhile, spends 8.4 us/tx in the kernel (the fork's page-table copy,
copy-on-write after it, and the take's 0.2 ms polls).

**The persistent build worker (TL_D3_PW=1, W3; node/state_disk3_fx.tl d3b_*).** The same speculative build in
one long-lived process instead of a fork per block. It is section 14's persistent verifier worker (W1's
`d3w_*`) used to build: `d3w_reserve(1)` and `d3w_arm0(0)` before its fork, `d3w_claim0` after it, and per
block a hand (`d3w_hand(P)`: the stager's ring entries of the path's kept slots, the rest exported into the
shared export ring), `d3w_begin` (the newest epoch pinned, the hand's base applied, a block opened on it) and
`d3w_end` (1 when no commit left the hand's path). Processes, regions and who writes what:

| | the validator (L) | the worker (W) |
|---|---|---|
| fork | once, at the first speculative build (pr_fork: `ovl_pw_need`, then pr_fx_spawn: `ovl_kid_pre` arms its reader slot, the child claims it in `ovl_kid_claim`, pr_fx_child runs `ovl_kid_child` -> `d3b_loop`; again after a death, at most 8 times) | pr_fx_child's setup, then every page of pr_fx's mapping mapped once (`nd_prefault`, docs/ENGINE.md 10.10) |
| per block, the job | `ovl_pw_post`: pr_begin's selection on P (the pool is L's), the block's bytes with zero roots (pr_block, as pr_build makes them) and the senders' hints into pr_fx at PR_FX_HDR, the hand, P's parent record, the beneficiary and the build deadline into header words 3072.., then the job's generation (`D3B_SEQ`, written last) and a futex wake | asleep on `D3B_SEQ` (futex, 100 ms) |
| the build | goes on (votes, finalizes P: P's commit is on the hand's path) | `d3w_begin`, the block decoded from the mapping, its transactions root (`imp_list_root`), `imp_execute` in build mode with the state root deferred (`imp_b_defer`, BLOCKHASH(P) the real digest, every other BLOCKHASH a state read: `if_bh_reset`), receipts root and bloom (`imp_rq_roots`), receipts (`vt_rx_put`) and write set (`ovl_dump`) into the mapping, `d3w_end`; then its result words and `D3B_DONE` = the generation (written last) and a futex wake |
| the take | pr_fx_take (or node_idle's early take): waits on `D3B_DONE` (futex); `d3w_hand_ok`; the selection kept at the post, P's record and beneficiary as at the post (pr_fee_own again: refused if it changed), the header remade with W's roots and gas (pr_block) and its body compared with the bytes W executed (a pool entry rewritten since: refused); a deadline cut: the posted block made again and compared whole, the executed prefix rooted here (pr_root); then the child's take (`ovl_load`, r3's root, the real digest, keep, seal) | idle |

Every word has one writer: L writes the job words and `D3B_SEQ`, W the result words and `D3B_DONE`; a post
while W still runs an abandoned job builds in L instead (no double buffer). The worker never writes the table
or r3's rings (d3w's rules: 92, 100); a skipped transaction fails the job (the proposal builds in L). Its
counters are the stats line's `disk3 build worker` (ovl_pw_stat 0..31: posted, refused busy/other, taken,
takes failed, jobs failed, cuts, skips, forks, then sums of post, queue, execution, base, decode+roots+dump,
handoff and take us, the worker's and the validator's minor faults, transactions, reads, store reads,
epoch-cache answers, job us, jobs dropped (taken or not) and base ops; then the take's split, sums of its
`ovl_load`, `state_root` and seal/keep us; then TL_D3_PWCH's chunks taken, takes whose write set came in chunks,
jobs whose chunks went void and takes the chunks' check refused).

**The write set in chunks (TL_D3_PWCH=1 with TL_D3_PW=1, off by default; W's side of D3sFeed,
docs/engine/disk3_states.md machine 38).** The worker streams its write set into the mapping while it
executes, so L can load each chunk into r3 before the job ends and the take hashes only the last one. At a
transaction boundary (node/import.tl's build loop calls `ovl_pw_tick` in a build with its root deferred) once
TL_D3_PWCH_N records (default 2,048) were written since the last chunk (exec's batched writes, `tp_bat`,
written back first), and at the job's end (the deadline cut's executed prefix included), W appends the
records written since the last chunk (node/state_disk3_rd.tl `d3r_cx_dump`: destroys, codes, accounts, slots,
d3r_dump's kinds) to the write-set area at PR_FX_HDR + PR_FX_RAW, then stores `D3B_WN` (records so far),
`D3B_WH` (the running hash `d3b_mix`: node/state_disk3_r3.tl's d3sf_mix over the area from its start, from
D3SF_H0) and `D3B_WEND` (bytes so far) last, and wakes `D3B_WEND`'s futex. `d3r_jpush` (every write of a block) stamps a
record with the chunk and lists it the first time, so a chunk walks only its own records, not d3r_dump's
every entry. The chunks loaded in order leave the table as the one write set does (a key's last chunk holds
its last value; a destroy comes before the creation and the slots written after it; a slot written before
its account's latest destroy is in no later chunk). The last chunk ends the write set (h + 24 = D3B_WEND),
the receipts follow, then `D3B_DONE`. L zeroes D3B_WEND, D3B_WN, D3B_WH and D3B_WCN and sets D3B_WGEN at the
post, before D3B_SEQ; only W moves D3B_WEND, forward within a job. A chunk that would pass the area less
16 MiB (the receipts' room) ends the chunks: D3B_WEND becomes 2^64 - 1 (what was published is void) and the
whole write set is dumped from the area's start as without the knob. With TL_D3SF=1, L feeds the chunks into
r3 as they come (section 12.1) and the take loads through d3sf_load; without it the take loads the chunks as one
write set after checking D3B_WGEN, D3B_WEND = h + 24 and D3B_WH. The records are kinds 7, 5 and 6 (4, 1 and 2
with keccak(addr) and keccak(slot) appended, computed in W, so L hashes no key); TL_D3_PWCH_HK=0 gives 4, 1
and 2. Header words: D3B_WEND 3784, D3B_WN 3792, D3B_WH 3800, D3B_WGEN 3808, D3B_WCN 3816.

**Measured, lone validator at 150k offered (2026-11-30, wip/w3-pw a524b33).** An m4-metal-large bench box
(EPYC 9254, FRA2, server sv_w8MVaoAwwN23g, governor performance, 48 busy loops 3,366-3,374 MHz; FRA had no
stock, the first FRA2 box read 3,100), bloat10gf, CPUS=0-7 COLD=1 (MEM_CAP not applied: the job was not root),
TXGEN_CPUS=8-23 TXGEN_PIPES=4 LOAD_ACCOUNTS=1250 --max-pending 0, one binary, rotated, N=3. d3 is plain disk3
(`TL_D3_FX=0`), pw `TL_SPEC_LONE=1 TL_D3_PW=1`.

| 150k offered, N=3 | d3 (inline build) | pw (persistent worker) |
|---|---|---|
| Included tx/s, cold | 50,889, 52,067, 51,197 (51,384) | 35,159, 37,199, 38,358 (36,905): -28.2% |
| Included tx/s, warm | 53,305, 53,229, 54,106 (53,547) | 40,113, 40,691, 40,060 (40,288): -24.8% |
| Execute, us/tx (P x=, blocks of 500+) | 10.60-10.74 (15.5-15.6k txs a block) | 10.84-11.31 in the worker (14.8-15.2k): **1.01-1.07x** (the fork's child: 1.64-1.69x) |
| Build, us/tx (P b=) | 12.89-13.05 | 14.87-15.29 (L's selection plus W's job) |
| Proposal wait / interval | 203-205 / 304 ms | 244-247 / 345-349 ms |

Per taken block (the counters; ~13k transactions a taken block, cut ones included): post on L 21.0-21.5 ms
(of it the selection, which the inline build pays too: s= 1.38 us/tx), queue (post to pickup) 0.01-0.02 ms,
W's base 12.8-13.3 ms (82-84k ops: the path's writes exported, not ring entries), W's execution 153-159 ms,
W's decode + roots + dump 22.5-23.5 ms, W's job 191-196 ms, handoff (W done to L's take) 0.85-1.3 ms, L's
take 54-56 ms (4.1-4.3 us/tx; the fork's: 103-107 ms). Minor faults: W 378-384 a block (0.03 a transaction,
against the fork's child 2.25 a transaction, 20.5k a child), L's post and take 102-272 a block. W's reads:
25.5 a transaction, 0.07-0.19 of them from the store (the child: 0.57), 0.07-0.23 epoch-cache answers. A
deadline cut ended 18% of the jobs (93-100 of ~525), taken all the same; 17% of the speculative builds were
not posted (refused: nothing selected or no hand) and built on L.

The final head (541a77d, the fork through pr_fx_spawn) again, two runs each: d3 50,727 and 52,235 cold, 53,900
and 54,025 warm, x= 10.68 and 10.50; pw 37,209 and 37,888 cold, 41,054 and 40,296 warm, x= 10.84 and 10.91
(1.02-1.04x), take 56.4-56.9 ms, W's base 13.7-14.0 ms, W's faults 383-386 a block. Over each process's whole
run (/proc minflt every 5 s) the validator took ~3,500 minor faults a second inline and ~3,250 beside the
worker, the worker ~840.

Where the time goes (perf on CPUs 0-7, 40 s from 75 s into those two runs, 1999 Hz, symbols from the bundle's
syms; CPU per included transaction at each run's cold rate): the worker 13.72 us/tx against the inline
validator thread's 14.74 (its whole thread: selection and roots included) and the fork's child's 28.9. Kernel
0.22 (the child 6.95, the inline thread 0.34); v2 store lookups 0.58 (the child 3.51, the inline thread
0.69); the reader's base lookups 1.20 and view/cache 0.58 (the child 1.28 and 0.75); table reads 1.43 (the
inline thread 1.08); the handler 5.73 (5.34); the JIT 1.06. The validator beside it: 9.35 us/tx, 1.03 of it
in the kernel (the fork's validator spent 8.4 there), table reads 1.77 and other table calls 0.72 (the
take's ovl_load), selection 1.16.

So the worker executes at the inline rate, but a lone validator has nothing to overlap with its build: the
next block's build starts only after this one's take, so post + job + take (~270 ms) replaces the inline
build (~200 ms) on the chain's critical path and the rate drops 25-28%. It pays only where L has other
work while W builds (more validators: verification, votes), and once the take is nearly free. TL_D3_PW stays
off by default. What would make the take nearly free and the base free is the store's (W1), below.

**What the worker needs from the store (W1).**

- A reader view of the pending slots instead of the base: the version records are already shared
  (store/v3_rt.tl:504-505, `v3t_avslab`/`v3t_svslab` mapped with `v3t_shm` in `v3t_init`), but each slot's
  version lists are L's private arrays (store/v3_rt.tl:211-217, `v3t_ov_ah`/`v3t_ov_sh`...), and readers read
  committed values only. With the lists in the shared header and a per-slot generation, W would read P's
  versions in place: no export on L (`d3w_hand`, node/state_disk3_par.tl:414) and no base on W (`d3w_base`,
  node/state_disk3_par.tl:832: 12.8-13.3 ms and 82-84k ops a block here).
- Adopting W's write set by reference: `ovl_load` (node/state_disk3_kid.tl:807) replays every record
  through the table's write calls; W could allocate its versions from a range of the shared version slabs
  it alone writes (one writer per range), so L links them into an overlay slot (each entry's version head,
  one write per key) instead of rewriting them.
- Feeding r3 while W executes: r3's stream has one producer, L (node/state_disk3_r3.tl:426, exit 100 for any
  other); a per-producer input ring (or L forwarding W's write-set chunks as W publishes them) would leave
  only the last chunk's hashing at the take, so the root is ready when W is done.
- Warm reads across blocks: W's misses never fill the table and its epoch cache is keyed by the pinned
  epoch (node/state_disk3_rd.tl:1011, `d3r_cae` entries valid at `d3r_ev + 1` only), so a key W read in the
  last block is a store read again. Either L fills W's misses (W returns key, value and the epoch it read
  at; `v3t_afill`/`v3t_sfill`, store/v3_rt.tl:1137 and 1483, when the store's epoch is unchanged), or the
  cache keeps a miss across epochs while no commit wrote the key (its table stamp) or wiped its account.

### 12.1 Feeding r3 while a build worker executes (W2, D3sFeed, TL_D3SF=1; node/state_disk3_r3.tl d3sf_*)

The persistent build worker (W3, TL_D3_PW) builds the next block in another process (W) while the validator (L) goes on; its take loads W's write set and roots it with r3, all on L's path. r3's
rings keep one producer, L. W publishes its write set in chunks while it executes: whole records cut at
transaction boundaries, in ovl_load's format, with kinds 5, 6 and 7 carrying their hashed keys (an account 176
bytes: kind 1's fields, then its hk at 144; a slot 160: kind 2's, then the account's hk at 96 and the slot's at
128; a destroy 64: kind 4's, then the hk at 32), destroys, codes, accounts and slots in that order within a
chunk. W writes D3B_WEND (the bytes published) after the chunk's bytes; it has one writer and only moves forward
within a job. L calls d3sf_feed (the area, its capacity, D3B_WEND as read, the job's base slot, its generation) at
its wait points. While r3 is at the base (d3s_top and d3_top are the base, with no block open, no close and no
restart since the arm), it forwards the new records through r3_acct, r3_slot and r3_delacct, in order, and keeps
a running hash of their bytes. At the take the block opens on the base and d3sf_load replaces ovl_load: it
forwards the tail, moves r3's position to the open slot without streaming anything, then runs ovl_load. That gives
the table the same records in the same order, and while it adopts, the table's writes stream nothing
(d3s_live). ovl_load hashes the bytes it replays. A different length or hash ends the adopt: every fed key and
every key of the slot goes to r3 again at its visible value.

A live feed waits in d3sf_tok (session D3sFeed: arm, start, forward as a use, park and unpark, then adopt, undo or
forget). Anything that would move r3 away from the base ends it first by an undo, which sends the fed keys again
at their visible values through d3s_flush_cap's capture, destroyed accounts rebuilt first. The causes are:

- a move of the table's position (the end of d3s_sync);
- a close (the start of d3s_post);
- the glue's d3sf_void, for a job given up, refused, tainted or killed, or cut below its base.

A restart (d3s_stop, d3s_xrestart) forgets it: the new workers start from the table. A commit of the base itself
keeps it, because the base becomes the head and r3 does not move (d3sf_committed).

Tested in tests/node/state_disk3/run.sh (FEED_ONLY=1) over src-tl/tests/d3c_front.tl's build child, with
TL_D3SF_T set to:

- 1: the child's write set is fed in three slices at record boundaries before its block opens, and the load
  adopts it with the tail;
- 2: the write set is fed, then voided;
- 3: the write set is fed, then a close at the base ends it. In 2 and 3, r3's root at the base is the same before
  and after (exit 79 otherwise);
- 4: as 1, with the write set in kinds 5, 6 and 7.
- 5: the write set is fed with no root required at the base, then the base is rooted twice; the first close ends
  the feed before r3_close, so the two roots are equal (exit 79 otherwise).

Every R and C line matches full mode at r3 inline, at 2 workers, and at 2 workers with the stager. There are four
canaries:

- TL_D3SF_CAN=1: a fed value off by a bit is found by the load's hash, every key is sent again, and the run
  matches;
- TL_D3SF_CAN=2: the same with the check skipped is caught;
- TL_D3SF_CAN=3: an undo that sends nothing again is caught.
- TL_D3SF_CAN=4: a close that ends the feed after r3_close (its root holds fed records) is caught.

The glue's calls are W's chunker's (node/state_disk3_fx.tl, TL_D3_PWCH=1 with TL_D3SF=1): d3sf_feed at the
voter's hooks (val_glue vg_dl_run) and at ovl_pw_wait's 1 ms slices, d3sf_load in the take, d3sf_void when a job
is refused, its worker dies or the next job is posted.

### 12.2 The worker selects (TL_D3_PWSEL, W3; node/state_disk3_pwr.tl, node/state_disk3_pws.tl) and the pipeline's worker provider (node/pipe_d3q.tl)

Off by default; both need TL_D3_PW=1.

- **The pool copy** (node/state_disk3_pwr.tl). W is forked from L, so its mempool (mp_*) and selection tables (pr_*) start as L's.
  At each post L compares every pool slot with what it last shipped and writes the difference into its own shared region:
  DEL records (a slot and hash key W holds that L dropped or replaced), ADD records (slot, ring position, arrival, length, hash,
  the sender L's cache holds, the raw bytes), OK records (an entry L classified since it was shipped, with its sender), then
  L's ring head, tail, live count and a checksum of its live set. A RESET record first makes W drop everything (resync after
  a diff that did not fit, a post refused after its diff, or W's checksum not L's).
  W applies the records with mp_drop and mp_add at the entry's own position, puts the senders into its own sender cache, and
  fails the job (D3Q_WWHY 8) when its checksum differs from L's.
- **The selection in W** (node/state_disk3_pws.tl d3q_wsel_run, on the base d3w_begin opened at P). P's record, the consensus
  context, the extra data, the caps and deadlines (vt_build_ms, vt_sel_ms, pr_xns, pr_zns, pr_mns, pr_t0, pr_nanc) and L's
  recovery-worker positions come in as job words. W installs L's classifications (below), then classifies the entries an
  inline selection would that it holds no classification of: every entry L had classified, and the others up to D3Q_CQ, the
  first arrival whose recovery worker is still busy at the post. It then runs
  pr_fee_own and pr_sel_run with pr_dlon List (node/propose.tl pr_sdrop and pr_sreject: drops and refusals listed, nothing
  dropped in place), and writes pr_block and pr_hints where d3b_build reads them.
  The result holds the selected slots with their hash keys and lengths and the drop list.
- **L's classifications** (d3q_cdiff, d3q_capply; TL_D3_PWCLS=0 turns them off). pr_classify's per-entry results are a
  function of the entry's bytes and the fork alone. After the pool's diff L ships a record of each entry it holds classified
  whose classification W lacks (d3q_chf, d3q_chk: the fork and hash key shipped, cleared wherever the diff ships the slot
  again): sender, access key, gas limit, max fees, nonce and its check, replay hash or nonce key, validity window, fee check,
  token, payer and max fee, the access key check and its limits, and with a recovery worker's take the seen slot pair
  (pr_xs) and the payer's balance slot (node/pr_lane.tl prl_tab). It also ships a checksum over every entry it holds
  classified (d3q_cmix). W installs each record whose slot still holds that hash key, without decoding or recovering, and
  fails the job (8: a resync) when its own checksum over the entries L had classified differs.
- **The warm-up** (d3r_tmiss, d3q_wnote, d3q_mtake, d3q_mdrain; TL_D3_PWWARM=0 turns it off). W's committed reads go through
  its forked reader: L's record table, else W's epoch cache, else the store, and only L fills the table. A key only W reads
  (a payer's user token at the fee manager, which L reads only when it selects itself) missed in every job, from the store
  whenever the epoch moved. W notes each committed read the table did not hold (node/state_disk3_rd.tl, at most D3R_TMN a
  job), and L fills them at its idle step through its own miss path (node/state_disk3.tl d3_slot, d3_acct: the committed
  value, as L's own read would put it there), at most D3Q_MQK keys and about 2 ms a call. No value changes, only where W
  finds it.
- **The take** (d3q_tsel, d3q_took). Every selected slot must still hold the same hash key and length in L's pool, else the
  take is refused and L builds inline. Then the header is remade and the body compared, as before. W's drops are applied only
  where the hash key still matches.
- **Shadow** (TL_D3_PWSEL=2). L also selects at the post (its own pr_select) and the take compares the two lists:
  PQS mismatch=, with PQM lines for the first difference.
- **The provider** (node/pipe.tl pp_prov D3w, node/pipe_d3q.tl; node/pipe_d3q_none.tl's stubs elsewhere). pp_init picks it
  with TL_PIPE=1 TL_D3_PW=1. d3q_pp_begin, in pp_xbegin's place, posts each pipelined block as a job (L's selection, or W's
  with TL_D3_PWSEL). When the parent is the pending block's provisional digest, the parent's hash is withheld (D3Q_PROV:
  imp_b_preal 0), so a transaction that reads it fails the job as PpErr.Bh and pp_step executes it again on the real parent.
  d3q_pp_build, in pp_xbuild's place, waits for the job and takes it with the block left open on the parent, W's write set
  loaded (d3q_ttail), its roots, gas and receipts W's. pp_post then defers its state root as for an inline block.
  The worker is forked from node_idle (d3q_idle), never on the block path. A job that was not posted builds as provider 0
  does, in the same call. Each taken job prints a PQ line: post_us, job_us, wait_us, take_us, apply_us, wsel_us; with
  TL_D3_PWSEL also a PQW line, W's split of the job (node/state_disk3_pwr.tl D3Q_WQ's words), and PQF for a failed one.

**Measured on the Hand (shared 5 vCPUs, not a bench box), 2026-12-01.** tests/node/pipe_devnet with PER=60 CHUNK=3000,
STEPS="1 2", one binary run three times. All three chains were verified by REF, every root checked. txs and PP call_us are
means over the pipelined calls whose next block held over 1,000 transactions; post, wait and take are means over every
job's PQ line:

| VAL_ENV (with TL_PIPE=1 TL_D3_R3=1) | txs | L: post or selection | L: waits for W | L: take | PP call_us |
|---|---|---|---|---|---|
| inline (no TL_D3_PW) | 3,219 | sel 6.0 ms | - | - (exe 51.7 ms inline) | 61.6 ms |
| TL_D3_PW=1 (L selects) | 3,388 | 7.75 ms | 49.8 ms | 3.05 ms | 69.0 ms |
| TL_D3_PW=1 TL_D3_PWSEL=1 | 2,996 | 1.88 ms | 69.8 ms (W: apply 2.7, selection 20.0) | 3.3 ms | 90.1 ms |

The selection leaves L: L's post falls from 7.75 to 1.88 ms. W's selection, though, costs ~7 us/tx against L's ~2 us/tx, so
the serial post + job + take grows from 54.6 to 75.0 ms a job. W classifies every arrival itself (decode, sender from its cache
or recovered), and its merge's nonce, balance and seen reads go through its base, colder than L's table. Next steps: ship L's
classification records instead of the raw entries' state, keep W's reads warm across jobs, and take the job after the pending
block's attach and real seal (pp_step d) rather than inside pp_exec.

**W's selection after L's classifications and the warm-up, measured on the Hand, 2026-12-01.** The same harness and settings,
one binary per row (the before row the 7eaee7903 build). Means over the taken jobs of over 1,000 transactions but the first
(the PQ and PQW lines). W's split per transaction: its classification (pr_classify of what it holds no classification of),
the install of L's records with the checksum, the merge (pr_sel_run, its fee, nonce, seen and key checks timed one in 16),
pr_block and the hints; committed reads are those past W's base layer, by where they were answered.

| W (TL_PIPE=1 TL_D3_R3=1 TL_D3_PW=1 TL_D3_PWSEL=1) | W selection | classify | install | merge (of it fee checks) | committed reads: cache, store | L: post, wait, take |
|---|---|---|---|---|---|---|
| before | 5.66 us/tx | - | - | - | - | 2.24, 68.7, 2.53 ms |
| L's records, no warm-up (TL_D3_PWWARM=0) | 2.94 us/tx | 0.10 | 0.30 | 2.74 (2.03) | 2.05: 1.70, 0.32 | 2.64, 61.0, 4.10 ms |
| L's records and the warm-up (default) | 1.63 us/tx | 0.10 | 0.11 | 1.45 (1.03) | 2.05: 0.19, 0.035 | 2.49, 53.3, 2.51 ms |
| shadow (TL_D3_PWSEL=2: L also selects, so its reads fill the table) | 1.42 us/tx | 0.07 | 0.31 | 1.26 (0.88) | 2.08: 0, 0 | 7.87, 53.3, 3.39 ms |

W now selects at about L's own cost (inline: 5.8 ms for 3,050 transactions, 1.9 us/tx). After two jobs the warm-up leaves
about 50 store reads a job (the new expiring nonces' seen slots). A second run of the default row measured 2.21 us/tx: one job
found 3,000 arrivals L had not classified at the post, which W classifies itself at about 10 us each. TL_D3_PW=1 alone: post
6.72 ms, wait 53.7, take 2.99, PP call 72.5 ms; inline: selection 5.8 ms, execution 50.8, PP call 60.3 ms; the default row
68.9 ms. Some posts select nothing (PQF lines: live = the pending block's entries, all stale at its state), when a block's
job is posted before the next chunk arrives.

### 12.3 The worker's job ready at the propose (TL_D3_PWE, W3; node/pipe_d3q.tl, node/state_disk3_pws.tl d3q_e*)

Off by default; needs TL_PIPE=1 TL_D3_PW=1 (with or without TL_D3_PWSEL). The provider in 12.2 posted each pipelined block
at pp_step's step c and waited for it in the same call, so the worker only moved work off L: L's call still waited the whole
job (PQ wait_us ~45-70 ms on the Hand). With TL_D3_PWE=1 the job runs between calls:

- **Armed at the call's end** (d3q_pp_arm, from node/pipe_glue.tl after the PP line): on the pending block's provisional
  digest (the block step c would execute next), or, with none pending, on the returned block itself (the next call's step b,
  pp_fresh, on a real parent). Its timestamp is pp_next_ts's at the post; its context is this call's. A call with extra data
  arms nothing. The job is due when the next call is (node/val_glue.tl vg_pace_wait on the returned block).
- **Posted from the idle step** (d3q_eidle, from d3q_idle) once the next call is due within the lead: 5/4 of the last taken
  job's post-to-done time (or 7/8 of the last lead, whichever is larger) plus 5 ms. When the next call is due at once (the
  pending block stopped at a cap) it is posted in d3q_pp_arm, the proposal's measures put back for node_propose's P line. A
  post that selects nothing is tried again every 5 ms. The idle step's early take (ovl_kid_early) leaves a pipeline job alone.
- **Taken by the next call** (d3q_pp_begin): when it is live, its parent is that call's step c (or b) parent and the call has
  no extra data, the call skips its post and goes straight to the take; otherwise the job is dropped and the call posts as
  before. The PQ line's wait_us is now the take's own wait; early=1 marks such a job, age_us its age at the take.

The speculative path for several validators already posts at the parent's verdict (vg_spec_want, then vg_spec_run from the
idle step) and takes the job at node_propose, or earlier at the idle step once it finished (ovl_kid_early). With
TL_D3_PWSEL=1 a job whose selection came back empty (no entry ready at the verdict: the parent's own transactions are
still live and stale at its state) is now posted again 10 ms later from the idle step (vg_spec_again; the stats line's spec
again), and every failed worker job prints a PWF line with the worker's reason.

**Measured on the Hand (shared 5 vCPUs, not a bench box), 2026-12-01, c170a7f24.** tests/node/pipe_devnet PER=60 CHUNK=3000
STEPS="1 2", one binary; every chain verified by REF (all_ok). Means (p50) over the jobs of over 1,000 transactions; PP call
over the calls whose next block held over 1,000; interval between consecutive finalized heights:

| VAL_ENV (with TL_PIPE=1 TL_D3_R3=1) | L: post | L: wait at the take | L: take | PP call | W selection | interval |
|---|---|---|---|---|---|---|
| inline | - | - | - | 67.6 (65.8) ms | - | 368 ms |
| TL_D3_PW=1 | 6.9 ms | 53.8 (52.0) ms | 2.5 ms | 66.2 (64.4) ms | - | 367 ms |
| TL_D3_PW=1 TL_D3_PWE=1 | 7.2 ms (between calls) | 6.3 (0.001) ms | 2.8 ms | 8.2 (5.6) ms | - | 280 ms |
| TL_D3_PW=1 TL_D3_PWSEL=1 | 2.3 ms | 59.3 (55.2) ms | 3.4 ms | 72.5 (60.5) ms | 2.23 us/tx | 369 ms |
| TL_D3_PW=1 TL_D3_PWSEL=1 TL_D3_PWE=1 | 2.2 ms (between calls) | 9.9 (0.001) ms | 3.9 ms | 4.8 (5.1) ms | 2.82 us/tx | 274 ms |

With TL_D3_PWE 25 of 27 and 21 of 26 jobs were posted early and taken by the next call; the jobs that still waited were
posted late (their chunk arrived after the post was due) or ran over their lead. W selection here is the mean over every
job, the first ones included (12.2's table leaves the first out). The shadow runs (TL_D3_PWSEL=2, with and without
TL_D3_PWE, and with VAL_K=0) kept mismatch=0 ckbad=0.

tests/node/tlnet/pipe_spec.sh, VAL_STATE=disk3, 5 validators (slots 0 and 1 of the localnet never run, so their views time
out and the proposals after them have no speculative block: the pre=0 column), NONCES=6000 CHUNK=100 FEED_MS=200, proposals
of 100 transactions or more, node_propose's wait_us p50 (count):

| VAL_ENV (with TL_PIPE=1) | taken at the propose (pre=1) | loaded at the idle step (pre=2) | none (pre=0) | interval p50 |
|---|---|---|---|---|
| inline | - | 2.0 ms (9) | 53.6 ms (11) | 405 ms |
| TL_D3_PW=1 | 4.2 ms (4) | 2.5 ms (7) | 50.2 ms (11) | 392 ms |
| TL_D3_PW=1 TL_D3_PWSEL=1 | 13.6 ms (5) | 2.9 ms (5) | 48.3 ms (12) | 400 ms |

On the Hand the worker's speculative block is ready at the propose about as often as the inline one; the AWS loss in the
TL_D3_PW A/B (docs/engine/netbench_stages.md: node_propose waited 257-286 ms with the worker) does not reproduce here, where
blocks hold ~1,400 transactions against ~16,700 there.

**Measured on a bench box, 2026-12-01, 1fa0597eb: TL_D3_PWE does not carry over.** An m4-metal-large bench box (EPYC 9254,
performance governor, 48 busy loops 3,362-3,375 MHz), lone validator, bloat10gf, 150k offered, CPUS=0-7 COLD=1 (MEM_CAP not
applied: the job was not root), TXGEN_CPUS=8-23 TXGEN_PIPES=4 LOAD_ACCOUNTS=1250 --max-pending 0, 90 s cold and warm phases.
One STATE_FILES=disk3 PIPE_PROPOSE=1 bundle (0.1.0-tempolang+1fa0597eba6e); the arms are env wrappers, rotated, N=2 (a third
round did not fit the box). Blocks of 1,000+ transactions; P wait is node_propose's wait_us; PQ means over the taken jobs:

| Arm (env) | Included tx/s, cold | warm | interval | P wait | PP call | jobs taken (early) / blocks | PQ post, wait, take | W exec, W selection |
|---|---|---|---|---|---|---|---|---|
| d3 (TL_PIPE=0) | 56,214, 57,678 (56,946) | 61,069, 61,174 (61,121) | 397 ms | 318 ms | - | - | - | - (L x= 10.1 us/tx) |
| pipe (TL_PIPE=1 TL_D3_R3=1) | 44,117, 44,698 (44,408) | 48,732, 48,501 (48,617) | 365 ms | 297 ms | 290 ms | - (16.9k txs a block) | - | - (L x= 12.4 us/tx) |
| pwe (+ TL_D3_PW=1 TL_D3_PWE=1) | 37,630, 37,994 (37,812) | 42,782, 42,653 (42,718) | 539 ms | 523 ms | 472 ms | 57 (46), 48 (40) / ~311 | 30, 168 (p50 154-162), 35 ms | 19.4-19.5 us/tx, - |
| pwsele (+ TL_D3_PWSEL=1) | 36,274, 35,578 (35,926) | 39,498, 39,808 (39,653) | 545 ms | 538 ms | 520 ms | 48 (37), 48 (36) / ~302 | 7.4, 201 (p50 199-200), 85 ms | 20.4-21.1 us/tx, 7.0-7.3 us/tx |

Against pipe, pwe is -14.9% cold and -12.1% warm, pwsele -19.1% and -18.4% (pwsele below pwe by 5.0% and 7.2%, ranges apart);
pipe itself is -22.0% and -20.5% against d3 at this load. The Hand's picture (call 5-8 ms, wait p50 1 us) does not hold:
about 85% of the PWE blocks (262 of 310 in a pwe run, 253 of 301 in a pwsele run) end their pipelined call with PP why=7
(3 + PpErr.Exec: the worker job's build rewound with another import code) after 516-552 ms of call (exe 198-227 ms), print no PQ
line and are then built inline by node_propose (P b= 310-325 ms), so each such block pays the call and an inline build. pwe
prints no PQF or PWF line, so the failure is at the take, not in the worker; pwsele also has 130 PWF w=9 (empty selection)
a run. The jobs that are taken still wait 150-200 ms: W executes at 19-21 us/tx against L's 10 us/tx and a job takes 198-238
ms, past the lead. W's selection costs 7.0-7.3 us/tx here (classify 3.4-3.6, merge 3.5-3.6), against 1.6-2.8 on the Hand
(12.2, above). Rust tempo's replay (scripts/engine/xe_box.sh verify, VERIFY_TL=0) of one chain per arm ran 30 min at ~14 s a block and
was stopped unfinished (the d3 chain at block 126 of 654), so these chains are not verified.

**The take fixed, on a bench box, 2026-12-02, 437560b98: pwe still loses to pipe.** 437560b98 takes a deadline-cut worker job
posted before its call on its body (00d96f4b2), prints a PQX line for a job not taken (fe353bca9), and adds TL_D3_PWPIN (off,
not set here). The same box type and settings as the row above: an m4-metal-large bench box (EPYC 9254, performance governor, 48
busy loops 3,350-3,375 MHz), lone validator, bloat10gf, 150k offered, CPUS=0-7 COLD=1 (MEM_CAP not applied), TXGEN_CPUS=8-23
TXGEN_PIPES=4 LOAD_ACCOUNTS=1250 --max-pending 0, 90 s cold and warm phases. One STATE_FILES=disk3 PIPE_PROPOSE=1 bundle
(0.1.0-tempolang+437560b9898b); the arms are env wrappers, rotated, N=3 per arm. Blocks of 1,000+ transactions; P wait is
node_propose's wait_us; PQ means (p50) over the taken jobs; why=7 counts PP lines with why=7 over those blocks:

| Arm (env) | Included tx/s, cold | warm | interval | P wait | PP call | jobs taken (early) / blocks | PQ post, wait, take | W exec, W selection | why=7 |
|---|---|---|---|---|---|---|---|---|---|
| d3 (TL_PIPE=0) | 57,658, 57,046, 56,428 (57,044) | 59,596, 62,110, 62,397 (61,368) | 401 ms | 318 ms | - | - (24.4k txs a block) | - | - (L x= 9.9-10.0 us/tx) | - |
| pipe (TL_PIPE=1 TL_D3_R3=1) | 43,513, 44,961, 43,776 (44,084) | 47,578, 49,222, 48,926 (48,576) | 367 ms | 298 ms | 291 ms | - (16.9k txs a block) | - | - (L x= 12.4 us/tx) | 0, 0, 0 |
| pwe (+ TL_D3_PW=1 TL_D3_PWE=1) | 27,959, 28,424, 27,846 (28,076) | 41,356, 41,761, 41,931 (41,682) | 321 ms | 262 ms | 222 ms | 600 (599)/600, 604 (603)/604, 603 (602)/603 (10.8k txs a block) | 34.7, 178 (p50 182-191), 35 ms | 16.5-16.8 us/tx, - | 0, 0, 0 |
| pwsele (+ TL_D3_PWSEL=1) | 21,762, 20,880, 20,600 (21,081) | 24,870, 24,487, 24,253 (24,537) | 405 ms | 363 ms | 350 ms | 459 (456)/460, 449 (448)/450, 444 (443)/444 (9.5k txs a block) | 8.6, 231 (p50 243-251), 110 ms | 16.3-17.6 us/tx, 7.2-7.3 us/tx | 1, 1, 1 |

The fix does what it set out to do: why=7 went from 262 of 310 blocks at 1fa0597eb to 0 in every pwe run, pwe printed no PQX
line, and every job was posted early and taken (eposted = etaken). It still loses: against pipe, pwe is -36.3% cold and -14.2%
warm, pwsele -52.2% and -49.5% (ranges apart in every pair; pipe is -22.7% and -20.8% against d3). The interval falls (367 to
321 ms), but a block holds 10.8k transactions against pipe's 16.9k. The job is posted ~44 ms before its call (PQ age_us), runs
222 ms with W at 16.5-16.8 us/tx (L executes at 12.4 us/tx in pipe), so the call still waits 178 ms at the take, and the block
carries what the job selected at its post. Cold is worse: over each pwe run's first 95 s of blocks the blocks average
9.5-9.7k transactions and the jobs 245-248 ms (wait 204-207 ms), against 11.8-11.9k and 200-204 ms after (pipe: 16.0-16.3k,
then 17.5-17.7k). pwsele adds W's selection (7.2-7.3 us/tx), a 110 ms take and 117-119 empty-selection failures a run (PQX
st=3 why=9, PWF w=9). Shadow counters stayed at refused=0 resync=0 mismatch=0 ckbad=0 in every pwe and pwsele run. Rust
tempo's replay (scripts/engine/xe_box.sh verify, VERIFY_TL=0, RR_CHUNK=25: each block's header, tx root, senders, gas,
receipts root and bloom checked, the state root at every 25th block) accepted one chain per arm in full, every block to the
run's last finalized one with its hash: d3 650 of 650, pipe 672 of 672, pwe 732 of 732, pwsele 583 of 583, all_ok. The other
two rounds' chains are not verified. TL_D3_PWPIN was not measured.

**Refuted, parked (2026-12-02).** TL_D3_PWE's throughput search is parked: until W executes a transaction as fast as L, a full
block from W cannot beat pipe. Where W's 16.5 us/tx against L's 12.4 comes from, measured at 218e5ab83 on a 5-vCPU EPYC 9255 dev
VM (one L3), pipe_devnet lone, PER=150 (150,994 transfers), the same transactions executed by L (pipe) and by W (pwe): inside
imp_execute L spends 43.6-45.4k cycles a transaction and W 43.0-43.8k (perf -g, N=2 per arm); IPC 1.92 against 1.99, cache misses
166 against 162 and dTLB misses 14.2 against 12.4 a transaction over the shared execution functions (N=3). W's forked reader
(d3r_sfind, d3r_afind, v3t_rd_*, d3r_sstore) costs ~5.0k cycles a transaction where L reads the record table directly. Both lose
about the same to preemption while executing: W 1.5 us/tx, L 1.7 us/tx (context-switch events). So the per-transaction cost does
not differ off the box. The box differs in two ways: W reads the store 1.03 times a transaction there (0.05 here; 16.5 reads and
1.05 epoch-cache hits a transaction against 4.2 and 0.03), and the node's ~12 busy threads share CPUS=0-7. Neither is measured
on L's side yet.

## 13. The xe seam: disk3 as xe's cold tier

The in-memory execution engine xe keeps the tip of every key it touches in its own arenas, so disk3 makes no
versions for its blocks. store/v3_rt.tl carries what that needs from the record table:

- **The xe mark** (word 0 bit 4, `V3T_XO`; the change count moved to bits 5-27). `v3t_xo_mark_a` /
  `v3t_xo_mark_s` mark a resident entry when xe loads the key; from xe's first write until it hands the key back
  the entry's committed value is stale. Marking a slot makes its account's stored-storage mark unknown (1 -> 0),
  since xe may write that account's storage. The hand-back (`v3t_xo_rel_a`, `v3t_xo_rel_s`, once the stager
  finalized the key's last write) writes the final committed value, clears the mark and stamps the table's epoch.
- **Eviction** never drops a marked entry (`v3t_evict_s1`, `v3t_evict_a1`).
- **Forked readers** take a marked entry as a miss (`v3t_rd_a`, `v3t_rd_s`), answered by the store at the
  pinned epoch exactly: after such a probe (`v3t_rd_xo`, cleared by `v3t_rd_xo_clear` before each probe a
  lagging view may answer) `v3t_rd_lag_need` asks a lagging reader for the view at its epoch itself, because the
  lag rule's premise (a key not resident last changed below eviction's limit) does not hold for xe's keys.
- **Commits** without overlay slots: `v3t_xe_commit` moves and publishes the table's epoch; `v3t_xe_wipe`, before
  it, zeroes a destroyed account's resident slot entries and publishes the wipe with that commit.
- **The nonce ring's tables are off** (section 9; `d3h_open` takes off 13 when `d3_xe_on`): xe holds the ring
  and seen slots it writes, their entries xe-owned, so `d3h_sync` would copy stale committed values into the
  tables, and a forked reader's seen answer (node/state_disk3_rds.tl) follows a probe that missed an xe-owned
  entry, so it would skip the miss rule above. xe answers those slots from its arenas.

Tests: tests/store/v3_rt.sh's xe runs and canaries 11-13 (section 8).

**The seam** (node/state_disk3_xe.tl, linked with D3_XE=1; node/state_disk3_xestub.tl otherwise): xe's leader L
calls it as the record table's owner, r3's producer and the stager's publisher; the contract (ownership,
hand-over, write-set format, commit and watermark, fork switches) is [state_iface.md](state_iface.md). Keys:
`d3_fill_ahead` / `xc_fill` make an entry resident and mark it, `d3_release` / `d3_release_acct` hand it back,
`d3_read` reads a committed value without inserting. r3: `d3_r3_range` streams finished slices, `xc_block` the
rest of a range, `xc_undo` a range's old values (rebuilding the accounts it destroyed), `d3_xe_close` and
`d3_xe_root` close and root. Blocks: `d3_block_ws` registers a range in O(1), `d3_commit` hands it to the
stager (which stages it from xe's ring and key table, `d3e_stx_stage`, and stops, 95 with its message, at a
kid xe freed in a block before the one it stages: xe may give such a kid to another key once the watermark
reaches the block it was freed in, `xk_reusable`), and zeroes the resident slots of the accounts its range
destroyed (`d3e_wipes`: it reads ring entries only inside that range and keeps only the destroy notes past it,
since every block still pending starts there; more notes than its 65,536 between two commits stop the commit,
77), `d3_xe_drop` forgets one,
`d3_xe_committed` is the watermark. Tests: tests/node/state_disk3/xe.sh (drivers/node_state_xe.tl against
STATE_FILES=full: every root and commit alike at 1 and 4 r3 workers and with a 1 MiB budget; canaries
TL_D3E_CAN=1, a slot staged under the next kid's keys, and 2, xc_undo leaving r3's streamed mark at its
range's start so that a sibling re-applied after a switch streams nothing: the seam's first version did
that, and this test found it; 4, an undo of a rejected block's range that streams none of its old values; and 6, from
tests/d3xe_seam.tl, a committed block's kid freed in the block before it, which the stager's check must stop by
name).
**Rejected blocks**: L may close and root a block, then refuse it (its root mismatched, or a transaction was
invalid) and undo its range with `xc_undo` without ever calling `d3_block_ws`. The undo rebuilds the
accounts the range destroyed at its parent, which for a range no pending block holds is where r3 stood
before it (`d3e_r3pos`: set by `d3_block_ws`, by `xc_block` re-applying a pending block's range, and by
an undo); xe.sh rejects one new block in six before the block taken on that parent (J lines, alike with full
mode), and the seam's first version, which rebuilt such accounts at the committed head, failed it
(bugrev/xe_reject_undo_tip).
**Fills fed by a forked reader** (`d3_fv_*`): L posts the kids it will fill (`d3_fv_post`: a request ring in
shared memory mapped by `d3_fv_open` before the fork, L the one writer of it and its head; the reader sleeps on
the head's futex). A forked process holding a reader slot L reserved (`d3_fv_reader(slot)`, then `d3_fv_loop` or
`d3_fv_serve(max)`) reads each key from xe's key table and its committed value through the reader protocol
(`d3r_cacct` / `d3r_cslot`: xe-owned entries and misses from the store at the pinned epoch exactly), and writes an
answer (kid, the key as read, the value, the epoch it holds at; a slot's owner account too) into the answer ring,
the one writer of it and its head. `d3_fv_take` (L; `d3_fill_ahead` calls it first) skips an answer whose kid
names another key now or whose key is resident, and inserts the rest as committed entries when the epoch rule
holds: the lag rule of section 3.1 at L (`v3t_rd_lag_need`): every key a commit changes is resident while it
changes (xe holds what it writes, and an xe-owned entry is never evicted), so a key not resident last changed
below eviction's limit, and an answer at ev holds when ev >= the limit - 1 (the table's epoch without a limit)
and, for a slot, no wipe committed after ev. The fill then probes, hits and marks as before; keys without a usable
answer take the old paths (admission's batch, the miss path). L reads no device for them: it copies the answer,
probes and inserts. Hand smoke (5 shared vCPUs, warm page cache, the driver's 520 keys made non-resident, 9
rounds, `node_state_xe 1 1 store 0 9`): L's time per filled key 1,750-1,790 ns by the miss path against 500-1,000
with the reader's answers (take 360-840 of it, the probe and mark 145-295), and 850-1,540 by admission's batch
(TL_V3_PF=1) against 590-1,240; on a device the old paths' reads cost the device's latency on L, the reader's
none. **A slot miss under an account xe holds** reads the store (`d3_scold`): an xe-owned account entry keeps the
committed fields from before xe's first write, so its absent or empty-storage mark says nothing about the
slots xe since wrote; the evict-all runs below found it (bugrev/xe_slot_owner_xo). Tests: xe.sh's evict-all
runs (TL_D3E_EVALL=1: `d3_xe_idle` evicts every entry eviction may drop, so the seam's fills and the reader's
answers meet evicted keys; TL_D3E_FVCHK=1: every answer inserted is compared with the store at the committed
head) alike with full mode, answers inserted and answers the rule refused (the driver posts every account key
every 30 steps and then takes no answer for 20 steps), and canary 5 (answers inserted without the rule) caught.

**Budgets** (tl0c's `@insns`, docs/ARCHITECTURE.md "Static instruction budgets"): today's static bounds on the seam's per-key and per-entry paths in the largest build that links it (the D3_XE=1 validator), each only ratcheting down: `xc_fill` 1,461, `d3e_fill1` (one key of `d3_fill_ahead`) 1,795, `d3_release` 752, `d3_release_acct` 982, `d3e_r3_one` (one entry of `d3_r3_range`, `xc_block`, `xc_undo`) 2,585, `d3_block_ws` 725 (the parent's lookup and one put in the pending blocks' digest index, node/state_disk3_dix.tl: an open-addressed table keyed by the digest's first word, a seeded home, at most 3 cells from it, a 4-key stash; was 189,602, a scan of the 1,040 pending slots; tests src-tl/tests/d3e_dix.tl and its canaries). The record-table calls they make are priced by `@cost` wrappers in the seam (`d3e_rt_*`); the r3 publishes are computed (r3's ring-full wait, `r3_slot_wait`, is an `@event`): the index probes at 300 (265 instructions a hit, 274 a miss, section 2), the rest marked est.; the xe mark and the hand-backs are computed (v3t_spin, the DST-only delay, is an `@event`) The range functions loop over n entries and stay unbounded until budgets can be linear in n. `d3e_owner` checks xe's owner handle and the record table's (a load each) instead of `d3_owner`'s getpid, so a fill or a hand-back makes no system call; the calls that take the table's or r3's token before they touch either check xe's handle alone (`d3e_owner_x`). A group without ACC has commitment zero (xe_state_iface.md "Kinds"), so the seam keeps no commitment map. A block's slices stream contiguously from its start (`d3_r3_range`; `xc_block` checks the start), and an undone range with more than 4,096 destroys stops (77) instead of rebuilding only part of them.

## 14. Verifier workers (W1 d3w, node/state_disk3_par.tl)

N processes forked from the validator L read the state at a block's parent P (a sealed block, possibly
several pending slots above the committed head) while L verifies the block: TL_PAR's per-block workers
(node/import.tl imp_px_start) and the persistent verify workers (node/vpx.tl). Each is section 12's
build child with a slot index: a forked reader (section 3.1) whose private overlay holds, as a base below
its journal, the writes of the path from the head to P. They return records to L (exec_par_run's), which
replays them into its own open block ([state_iface.md](state_iface.md) 8.2); they never write the table
(`V3Own`: 92) nor publish to r3 (`R3Prod`: 100). W8 owns the glue (import.tl, vpx.tl, behind
TL_D3_PAR=1); this is the store's side.

**The API** (disk3 builds; STATE_FILES=full links none of it, so the glue needs stubs there that answer 0):

| Where | Call | Semantics |
|---|---|---|
| L, at the store's open, before any worker forks | `d3w_reserve(n) -> u64` | Up to n (at most 32) v2 reader slots for workers, leaving 8 of `V2E_SLOTS` = 64 free (the build child, the mempool process, r3's workers and the stager hold or reserve theirs), pinning nothing; maps the shared hand table (132 KiB) and export ring (128 MiB, NORESERVE) and the reader's private overlay (untouched). Returns the count (0: none, import alone). Once. |
| L | `d3w_ok() -> u64` | 1 in the disk3 validator that reserved workers. The glue's veto checks become `if_par_veto == 1 && d3w_ok() == 0` (d3_begin sets if_par_veto every block; every other fork still halts at its first state read, 92). |
| L, standing at P, before the fork | `d3w_hand(P_d32) -> D3wHand` | P's digest (0 or the head's: the committed head). A block open on P, empty or not, or none: its writes go into the export too. A descriptor in the shared hand table: the stager's ring entries of the kept slots at the path's bottom (no copy) and the rest of the path exported into the shared export ring at its values at L's position. Pins nothing. 0: refused (no workers reserved, P not where L stands, a path over 64 slots, an export over 64 MiB): import alone. `sealed D3wHand`: only this file makes one. |
| L, per worker | `d3w_arm(h, k) -> D3wArmed` / `d3w_arm0(k)` | Worker k (0..reserved) armed for hand h (`d3w_arm0`: a persistent worker, no hand): its slot pinned at the store's newest view (the index the child inherits) until the child takes its own. 0: refused (k armed or parked, h not live, no slot). |
| worker, right after its fork | `d3w_claim(a, h) -> u64` / `d3w_claim0(a)` | The reader slot claimed (`d3r_start`, `v3t_rdhold_set`: its own children read nothing, 92); with h, the base applied and a block opened on it: the worker's `bk_state_*` run through the reader path into its private journal at once (state_begin_block is a no-op then; abort goes back to the base). Exits 81 (the base moved under its reads, or a commit left the hand's path), 83 (not armed, a malformed op), 84 (the base does not fit). `d3w_claim0`: no base, no v2 view pinned until its first `d3w_begin`. |
| L, after the fork | `d3w_park(a, pid)` / `d3w_unarm(a)` | Parked with its pid (the kill rule's), or the slot given back when the fork failed. |
| L, once the worker is gone | `d3w_reaped(k)` | Reaped: its slot unpinned and free for the next arm. `d3w_pid(k)` the parked pid. |
| persistent worker, per block | `d3w_hand_of(id) -> D3wHand`, `d3w_begin(h) -> D3wBlk`, `d3w_end(b) -> u64` | The id the glue posted (its mailbox) taken as a hand (0: not published, or no longer held). `d3w_begin` pins the newest view and applies h's base with the same checks, opening a block: 0 when the base moved, the hand left its path or the base does not fit (the worker drops its share; 83 still exits). `d3w_end` once the block's records are written: the overlay (journal and base) dropped and the v2 view unpinned; 1 when the hand held to the end, else 0: its records are void. Commits and cuts reach persistent workers only through the next hand's base and pin (no `ovl_mirror`). |
| L | `d3w_hand_ok(h) -> u64` | 0 once a commit left h's path (its parked workers were killed first): drop its workers' records. |

`d3w_stat(i)`: 0 hands, 1 refused, 2 slots handed as ring entries, 3 slots exported, 4 export ops, 5
bytes, 6 ns, 7 hands marked, 8 workers killed, 9 arms, 10 arms refused; in a worker 11 its last base's
ns, 12 ops, 13 ring bytes, 14 bases applied, 15 bases refused.

**Typestate.** `session D3wKid`: a worker's token (its index + 1) is made only by `d3w_arm` / `d3w_arm0`
and ends once in each process: the worker's claim, L's park or unarm; a parked one comes out
(`d3w_unpark`) only to be released (`d3w_release`, under `d3w_reaped`). Only those steps write
`d3w_tok` (122), a second claim of one token is 123 (bugrev/d3w_claim_twice), a claim of an unchecked
arm 127. `session D3wBlk`: a persistent worker's block is begun once and ended once (124 for a begin
never ended).

**The hand.** A descriptor (2 KiB, 64 of them in a ring) holds the hand's id, a mark word, its own cut
word, the ring segments (absolute position, bytes, ops of each kept slot's entry: section 11) and the
export (position, bytes, ops). L publishes the hands started before it writes a descriptor and the hands
published after, the export ring's write bound (the export's start + 64 MiB) before an export, and sets
the cut word to "none" before it reads the entries. A worker copies the descriptor, applies the ring
segments oldest first and then the export (node/state_disk3_kid.tl `d3c_ring_apply`, reading each op
through a 192-byte scratch: the rings' pages are shared), and only after its last read checks: the hands
started below its id + 64 and its descriptor's id and mark unchanged, no cut below the end of its
segments and the stager's write end within a ring of their start (`d3x_ring_ok`'s rule, with the hand's
own cut word: `D3X_CUTLO` is reset at each build child's arm, so N live hands each keep their own, lowered
by `d3w_cut` from `d3x_cut` before the head moves back), and the export's write bound within the export
ring of its start. Any failure is 81 (per-block worker) or a refused begin (persistent): what a moved
ring put in the overlay is the worker's own memory.

**The kill rule** generalizes `d3c_commit`: `d3_commit1(x)` calls `d3w_commit(x)` before it writes. Each
of the last 64 hands whose path's next slot is x (slot and digest as the hand recorded them) moves on;
any other is marked in its descriptor (published before the commit writes anything) and every worker
parked on it is killed (SIGKILL). An epoch a worker pins while the mark is clear is a prefix of its path,
whose writes the base shadows; a worker that reads the mark clear after its last read read nothing of the
commit that set it. Persistent workers are parked with no hand and are not killed: `d3w_end` reads the
mark. A path fully committed marks the hand at the next commit (conservative: its workers should be done
by then). xe's commits without overlay slots (section 13) do not pass `d3_commit1`: verifier workers and
xe's seam are not meant to run together.

**The base's size** (the reader's overlay, node/state_disk3_rd.tl). The overlay's records go up to 262,144
accounts and 1,048,576 slots (private, NORESERVE: touched only as far as used), and its index is sized
per base (`d3r_base_begin(nops)`: the smallest power of two at least twice the base's ops plus the
block's room, 32,768 accounts and 131,072 slots, between the old index's 131,072 / 524,288 cells and
524,288 / 2,097,152): the mempool process and a small base keep the old index (and its first-touch
faults), a base of whole blocks gets up to 4 and 16 MiB of cells. Past 229,376 base accounts or 917,504
base slots the base does not fit (84). This applies to the build child's base too (section 12: it had at
most half of the old overlay).

**has_storage** (EIP-7610): a worker that cannot answer exactly (slots its base or its journal zeroed
with stored storage left, or an unknown stored root) exits 82, as the build child does (`d3c_inexact`).
The glue runs that transaction on L (or the block in-process), and respawns a persistent worker that
exited so.

**What L's replay needs.** Worker reads never insert, so they do not warm the table: L's replay check
(node/handler_par_tail.tl `exec_par_trust`, each record's reads against L's own state) probes every key a
worker read, and misses there are store reads on L's thread. The block-begin prefetch
(node/state_disk3_pftx.tl `d3pf_block`, TL_V3_PF) must keep reading the block's keys ahead on L.

**Tests** (tests/node/state_disk3/run.sh `par_runs`, PAR_ONLY=1; src-tl/tests/d3w_front.tl through
d3c_front.tl's `d_kid`): on random-phase blocks 1-3 pending slots above the head, N = 2-4 workers read
every key the workload can touch (their share and every 7th) and compare each with L's value at that
position. TL_D3W_T=1: L waits, and worker 0 executes the block and its write set is loaded (64 of 64
hands in seed 1 at 300 steps, every G, E, R and C line alike with full mode); 2: watchers read in three
rounds (each re-pins) while L goes on (path commits, evictions, drops; kills by a commit off the path),
half the hands carrying writes of the open block (written under a checkpoint, exported, reverted after the
forks); 3: three persistent workers forked once, a hand per job, L waiting half the time. Each with v2's
roots, the stager at 1 worker and at 2 with a 1 MiB budget. Canaries: no base (TL_D3W_CAN=1) and the
base's wipes dropped (2) read bad (seed 1, mode 1: 155 and 24 of 185 workers), the ring moved (3: L
publishes a cut to 0 in the hand's word) stops workers with ring entries (81) or refuses their begin, a
table write (4) stops with 92 and r3's stream (5) with 100; bugrev/d3w_claim_twice (123).

## 15. Forked readers at the owner's speed (W1, TL_D3_KFOLD, TL_D3_KPF, TL_D3_SHADOW)

A forked child that executes a block (the build child of section 12, the streamed verify's child, a verifier
worker of section 14) reads as a forked reader (section 3.1), so three things the validator has it did not:
its misses never warmed the table (each child read the same cold keys again, and what it read was lost when it
exited), its block began with no read ahead, and adopting its write set (`ovl_load`) read every written key
from the store again before r3 rooted it. Three changes, all in the store's files:

- **The fill log and the fold** (node/state_disk3_kid.tl, TL_D3_KFOLD, default 1). Every committed value the armed
  child reads from outside the table (the store, admission's side table, its block-begin batch) is appended to a
  shared log (16 MiB NORESERVE, mapped at the store's open; header written by the validator at the arm, records and
  their end by the child, the end raised after the record's bytes and nothing appended once the child dumped its write
  set, since the validator may arm the next child before it exits), and the validator folds it into the table as fills
  (`d3c_fold`: records wholly below the end it read; keys it does not hold; a slot whose account it does not hold is
  skipped): while it waits for the child, and at `ovl_load` before the
  write set, so adoption reads none of the child's keys from the store (the write-only load: a written key the
  child read is resident before its write applies). Why a folded value is the committed value now: the child reads
  the committed state only for keys its base does not hold, and while armed nothing but the path's slots commits
  (each of whose keys the base holds), so the key had that value at every epoch from the child's pin to the fold.
  After the child is reaped the validator keeps checking commits against the path until the next arm
  (`d3c_flive`) and folds nothing once one left it (`d3c_taint`, which also refuses the write set). Counters
  `d3c_fstat`.
- **The child's block-begin read ahead** (node/state_disk3_pfb.tl `d3pf_rd_txs`, TL_D3_KPF, default 1). At its
  block's begin a forked child derives the block's keys as the validator's prefetch does (the nonce ring and seen
  keys aside), drops the ones its overlay (base or block) answers or the table holds at its pinned epoch, reads the
  rest in one store/v3_pf.tl batch at its own view (its own io_uring ring, pages kept out of v2's page cache, which
  is the validator's, copied on write here) and puts the answers into its epoch's cache under admission's batch
  rule (`d3r_batch_fill`), each logged for the fold.
- **Admission's side table at a child's miss** (node/state_disk3_rd.tl `d3r_side_a` / `d3r_side_s`, only when the
  side table is up: TL_V3_PF). The entry is the store's value as of every layer whose keys were noted when it was
  read (store/v3_pf.tl's rule); that is the committed value at the child's pinned epoch ev once every commit the key
  can have changed at was noted: no stager (the validator notes a block's keys before its commit moves the epoch),
  the stager's done epoch (read before the entry) at least ev, or with a lagging view the probe's miss rule
  (eviction's sequence unchanged since the probe, so the key last changed at or before `v3t_rd_lag_need`, at most
  done). TL_D3R_CCHK=1 checks every such answer against the store.

**The measurement** (node/state_disk3_sh.tl, TL_D3_SHADOW=k, off by default; linked only in a build with D3_SHADOW=1, since its per-block fork has no bound in the validator's process tree, and node/state_disk3_sh_none.tl's no-ops otherwise). Every k-th block of at least 64
transactions that node/import.tl runs, right after the validator opened it, the validator arms the build child on the
block's parent, forks and waits (folding the child's log as it grows); the child claims, opens its reader's block
and returns into the same block's execution (the build's deadline cut off on that block, in the child and the
validator), and at its first root, seal or deferral writes its time and reader counters into a shared page and exits.
Then the validator executes the block itself. Lines (stdout): `state_disk3: sh C blk tx us claim_us faults reads
misses cache_hits side read_ahead logged status fork_us base_us base_ops ring_bytes path_slots ring_slots run_ns
claimed_ns open_ns waits lag` (the child), `sh A blk tx us faults fills store_reads` (the validator on the same block
after it, with the fold) and `sh L ...` (the validator on a block with no child). The child runs alone, on the table
the validator had at the block's begin. Faults are 0 in the shipped build (counting them takes a getrusage(2) call,
one more trusted function); the runs below counted them with one.

**Bench box** (m4-metal-large FRA2, EPYC 9254, performance governor, max 4.15 GHz; bloat10gf, MEM_CAP=24G, COLD=1,
TXGEN_PIPES=4, CPUS=0-7, 60 s cold phase; TL_D3_SHADOW=2, so half the blocks run twice and tx/s is not comparable).
us per transaction, whole-run sums over the blocks (C: the child, L: the validator alone, A: the validator after the
child's fold), N=3 runs each:

| run | child C | validator L | validator after the fold A | child misses/tx | child faults/tx |
|---|---|---|---|---|---|
| WORKLOAD=cold, TL_D3_KPF=0 TL_D3_KFOLD=0 (before) | 135.1 / 134.8 / 133.9 | 81.0 / 81.3 / 80.8 | 36.2 / 36.0 / 35.8 | 2.04 | 11.9 |
| WORKLOAD=cold, read ahead and fold on (after) | 81.9 / 82.2 / 82.4 | 78.8 / 79.5 / 79.5 | 17.9 / 18.1 / 18.0 | 0.001 | 11.1 |
| WORKLOAD=cold, after, shmem THP (`shmem_enabled=advise`), N=1 | 55.2 | 78.3 | 17.2 | 0.001 | 5.3 |
| hot (tip20, the default), after, N=3 | 39.1 / 39.7 / 38.8 | 18.2 / 18.1 / 18.3 | 13.8 / 14.0 / 13.8 | 0.000 | 4.3 |
| hot, after, shmem THP, N=1 | 25.3 | 17.2 | 13.0 | 0.011 | 1.4 |

So on the cold-heavy load the child's cold reads were the gap (2.04 store reads a transaction, each alone, against
the validator's 1.0): with its block read ahead in one batch it runs at the validator's speed (1.67x -> 1.04x; with
shmem THP 0.70x), and the fold halves the validator's own pass over the same block (36 -> 18 us/tx: the adoption's
reads are resident). On the hot load the table holds every key (0 misses) and what is left is the child's first touch
of shared pages: the record table is MAP_SHARED anonymous memory, whose page tables fork(2) does not copy, so a child
takes a fault (fault-around of 16 pages, ~3.8 us on this box) at its first read of every index and entry page.
store/v3_rt.tl asks MADV_HUGEPAGE for the table, which the kernel honours for shared memory only when
/sys/kernel/mm/transparent_hugepage/shmem_enabled is advise (never on the box): then a fault maps 2 MiB, and the hot
child goes 39 -> 25 us/tx. A C microbench on the box (8 GiB shared mapping, 400k random reads in a child right after
fork): 1,191 ns a read (124,813 faults) default, 35 ns with shmem THP (4,096 faults), 635 ns with fault_around_bytes
at 2 MiB, 19 ns after a MADV_POPULATE_READ of the whole region, which itself took 768 ms. The default load is
unchanged (my bundle against main's 441d577d, hot, cold phase, N=3 interleaved: 24,485 / 24,265 / 24,254 -> 23,765 /
24,130 / 24,084 tx/s, medians 24,265 -> 24,084, -0.7%, inside the runs' spread) and shmem THP alone lifts it
(24,941 / 25,012, N=2, +3.6% on the median).

**The child's claim** is the next cost: from before the fork to its block open, 95-130 ms a block on the cold load and
60-560 ms on the hot one (growing with the run), of which the fork is 13.5-14 ms on the validator's thread, the
child's base 0-1.4 ms (one path slot, a ring entry) and its block's open 10 us: the rest is `d3c_claim`'s
`d3r_start` -> `sd2r_start` -> `v2e_advance`, which loads the page index of the store's newest generation
(`v2_rd_load`) whenever it is not the one the validator's own (lagging) view had loaded, so every child reloads the
index. A child taking the generation the validator holds (its index inherited by the fork), or children that live
across blocks (section 14's persistent workers: their page tables, index and epoch cache stay), remove it.

**W7's additions**: the streamed verify's child (node/vt_sx.tl, a D3cKid of kind 2; W7's, not on main yet, so until it
lands nothing calls `d3pf_rd_grow`) reads ahead each batch of transactions its parts place (`d3pf_rd_grow`, from node/import.tl
`imp_sx_grow` through the glue, `d3pf_rd_txs` over a range: its block opens with none, so the block-begin read ahead finds
nothing); a child logs every seen-set answer it
takes (node/state_disk3_rds.tl, a committed value at its pinned epoch like a store read) for the fold, since the seen
slot of each expiring nonce is the one key per transaction the table never holds; and the validator folds a running
child's log at idle (`d3_idle`, 4,096 records a call). **AWS** (4 validators, bloat10g, tip20 with 1,000 accounts,
`--max-pending 0`; streamed verify arms on this branch, an `sxd=` diagnostic on each adopted block's vx line; runs
46293255636 / 46293272058 for an equivalent prior-value write set, 46295394610 / 46295410494 for this one, both
orders): the adoption (`ovl_load` and the root on the validator's thread) took 132-182 ms a block of 11-15k
transactions, of which `ovl_load` 112-169 ms, one store read per transaction (the new seen slot) and the root only
9-17 ms; with the fold of the seen answers 45-65 ms (`ovl_load` 31-47, no store read). The child itself: 22-27 us/tx
of CPU against the validator's 9.5-10.9 us/tx on the blocks it executed, with 0.07-0.23 store reads a transaction
(the hot load's keys are resident) and 2.5-3.0 minor faults a transaction (1.5-1.8 with shmem THP); its claim and
dump 45-300 ms of CPU a block; it finishes 94-403 ms after the stream's final part. tx/s: noise for the fold (-0.4%,
+1.5%: few blocks adopt, and the validator waits on the child first), +6.4% / +7.1% for shmem THP set by the harness
(46295426048 / 46295442945: the harness's setup steps run as root and can write
`/sys/kernel/mm/transparent_hugepage/shmem_enabled`).

**The claim keeps the validator's view** (TL_D3R_KEEP, default 1; node/state_disk2_rd.tl `sd2r_keep`): with the
stager and the lag rule, a build child takes the reader view the validator had at the fork (its parsed index, layers
and union come with the fork; `v2e_hold` pins the slot `v2e_reserve` reserved), so the claim loads no index and a miss
is one union search; a miss the lag rule refuses moves it on (`sd2r_unhold`, then the scan view), and a slot with no
pin keeps the newest view as before. TL_D3R_WHY=1 counts the store keys by whether the table's index holds them, on
the shadow's child line. One m4-metal-large (EPYC 9254, server sv_mJyo0vj9e0Dkw, gate 4,059-4,061 MHz), bloat10gf
cold, 150k offered, TL_D3_SHADOW=2, one binary with TL_D3R_KEEP=0 / 1 interleaved, N=3: the child 17.13 / 17.66 /
18.06 -> 16.56 / 15.82 / 15.95 us/tx (mean 17.62 -> 16.11, -8.5%, every kept run below every unkept one), its claim
0.99-1.13 -> 0.70-0.78 us/tx; the validator unchanged (the A line 7.67-7.76 -> 7.60-7.77 us/tx, L 8.89-9.34 ->
9.07-9.23).

What is left: the claim above; r3 fed during the child's execution (the child streams its writes into a ring the
validator applies to its open block on P while the child runs, so the close roots only the tail, as TL_XE=3 streams
its hot segment: ba4fcf3a); a fill log per verifier worker (section 14's workers log nothing yet: the region is the
build child's); shmem THP on the hosts (`shmem_enabled=advise`).


## 16. Found-slot handles and read records (W1, store/v3_rt.tl v3t_h*, TL_D3R_RREC)

A block's write-back (exec/tempo.tl tp_bat_flush: every account, then every slot the block changed, once, at the
block's end) found every key again that its reads had just found. In the validator exec already hands back the
table entry its read found (node/iface.tl if_shint, kept per exec entry for one block); a forked child (the build
child, the streamed verify's child) had no such thing, so its d3r_sstore probed the overlay twice, read the account
twice (exists, then st_touch) and read the committed value again through the table, the epoch's cache or the store,
all cold at the block's end (W7's AWS split: +3.4 us/tx for the child's write-back).

**The handle** (store/v3_rt.tl; the API W5's serial write-back shares): a u64 of 40 bits, what exec keeps per
slot entry (TP_SH_IDX): bits 0-27 the location, 28-37 a stamp, 38-39 the kind; 0 is no handle.

| Call | Semantics |
|---|---|
| `v3t_hs(e) -> u64`, `v3t_ha(e) -> u64` | A handle of slot entry e (account entry e) the caller found (a probe or a fill), stamped with the table's stamp now: eviction's pass count (header word 64, v3t_hpass) halved, its low 10 bits. 0 while a pass runs (the count odd). @insns 66. |
| `v3t_hs_at(h) -> u64`, `v3t_ha_at(h) -> u64` | The entry h names when it is of that kind and no eviction pass ran since it was made, else 0 (find the key again). Only an eviction pass frees an entry (which a later fill gives another key), and each pass moves the count by 2, so the entry still holds the key it held then. A fill's cuckoo move and the overflow's backward shift move index cells (the move sequence, word 16), never an entry: a handle holds across them. No key compare, no probe: one load of the header. @insns 79. |
| `v3t_hs_key(h, addr, slot) -> u64` | v3t_hs_at and the entry a live one of (addr, slot) (v3t_shint_ok): for a caller that did not keep the key beside the handle, or keeps a handle across more than 1,024 passes (the stamp's bits). The validator's d3_slot_hinted uses it. |
| `v3t_hmake(kind, loc, stamp)`, `v3t_hok(h, kind, stamp)`, `v3t_hent(h)`, `v3t_hstamp()` | The packing for a caller's own records (V3T_HK_R, stamped with the caller's generation): make, check, the location; the table's stamp (V3T_NONE during a pass). @insns 28 / 27 / 12 / 47. |

Rules: a handle is only where to look, never a value; the owner never evicts inside a block (v3t_evict), so a
handle made and used in one block of the owner always holds; a forked reader never writes the table, so its
handles name only its own records (below). No node code computes a table location: it keeps what v3t_hs made.
For W5 (d3s_sput in the validator, r3's stream batched per transaction): take the entry from v3t_hs_at(h) and write
there (v3t_sput), else d3_slot; the stream record needs the entry's cached hashed key, which v3t_shs(e) reads.

**Read records** (node/state_disk3_rd.tl, a claimed child inside its block; TL_D3R_RREC=0 off). A read of a key the
child's overlay does not hold makes its record there, unwritten, holding the committed value it read (written word
bit 2; an account's stored-storage mark in bits 8-15), and a slot read leaves that record's handle (V3T_HK_R,
stamped with the overlay's generation d3r_hg, one more whenever block records are dropped) in if_shint. exec keeps
it and hands it back at the write-back, so d3r_sstore writes that record with no probe and no committed read: the
handle is taken when its record is a live record of the same key (its index at most d3r_sn, the key compared),
else the key is found as before. d3r_sstore reads the account once (exists and st_touch) and d3r_set_account
writes the record d3r_aget found or made. A cached committed value holds for the child's block: the child reads
committed values only of keys its base does not hold, and while it is armed nothing but its path's slots commits
(each of whose keys the base holds), so such a key has one committed value at every epoch the child can pin
(section 12, Soundness). Reads make records only while the block's room for writes is left past them (D3R_ARES
accounts, D3R_SRES slots), so a block that fit before still fits. ovl_dump writes only records with bit 1, the
journal saves and restores the written word with the value (a revert of a write to a read record leaves the read
record), and has_storage reads only records with bit 0.

**Tests.** tests/store/v3_rt.sh: every slot check keeps a handle of the entry it read; after every step each one
v3t_hs_at still takes must name the entry a probe finds (kind 33), and after every eviction pass v3t_hs_at must
refuse each one made before it (34); the long run of tiny indexes must meet handles whose entry the pass evicted
and that it left alone (seed 102 at 60,000 steps: 128,101 made, 7,510 / 2,569), and the runs limited to 6 lanes a
bucket a handle taken after a fill's cuckoo move moved its index cell (moved_taken: moves free no entry, so a
handle holds across them); canary 17 (v3t_hok ignores the stamp) is caught by 33 at every seed tried. The reader's side
runs in tests/node/state_disk3/run.sh's kid runs (every child build alike with full mode).

**Smoke** (this Hand, shared, load 8-20: ratios only; src-tl/tests/d3c_xb.tl with TL_D3C_XBW=1, the bench's
batched write-back: 4,000 transactions a block, each reading a sender's account and four balances, the block's end
writing each account and each slot once with the handle its read left, in a scattered order; 1,000 senders, fresh
recipients; two sets of 3 interleaved runs x 4 rounds, medians of 12): the child's write-back 12.45 / 10.97 ms ->
3.42 / 3.10 ms a block (3.1 / 2.7 -> 0.85 / 0.77 us/tx), its committed reads 20,002 -> 4,002 a block (the fresh
recipients' first reads), handles taken 6,001 and refused 0 a block; the child's block 26.4 / 26.7 -> 21.7 / 21.4
us/tx against the owner's 21.8 / 21.2 -> 20.2 / 20.3 (child over owner 1.21 / 1.26 -> 1.07 / 1.05).

