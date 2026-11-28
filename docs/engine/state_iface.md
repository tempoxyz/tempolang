# One state interface: xe's hot tier over disk3's cold tier

Status: 2026-11-28. The contract between the in-memory execution engine xe (hot tier: arenas, key table,
write set) and disk3 (cold tier: the resident record table store/v3_rt.tl, datadir v2 behind the stager,
roots through r3). xe's side, layouts and sizes are in [xe_state_iface.md](xe_state_iface.md) (code:
src-tl/xe/xe_st.tl, xe_cold_mem.tl); disk3's record-table mechanics in [disk3.md](disk3.md) sections 2,
3.1, 11 and 13; r3's contract in [../ENGINE.md](../ENGINE.md) section 9. This page is what each side may
rely on from the other. disk3's side is node/state_disk3_xe.tl (`d3_*`, `xc_*`, linked with D3_XE=1 in
node/sources.sh); its differential test against STATE_FILES=full is tests/node/state_disk3/xe.sh.

## 1. Processes and who owns what

```mermaid
flowchart LR
  ADM[admission: forked reader] -- prefetch: device reads into v3_rt --> RT[(v3_rt: resident records)]
  ADM -- key lists --> L
  subgraph L[leader L: the only owner]
    KT[(xe key table)]
    WS[(write-set ring + old values)]
  end
  SH[shards] -- xq rings: their final entries --> WS
  L -- d3_fill_ahead / xc_fill --> RT
  L -- committed values --> AR[(xe arenas)]
  L -- r3_slot / r3_acct / r3_delacct / r3_close --> R3[r3 workers]
  L -- d3_commit: ring range + r3 roots and records --> STX[stager]
  STX -- reads ring + key table --> WS
  STX -- WAL, delta layers, merges --> V2[(datadir v2)]
  L -- d3_release: final value, mark cleared --> RT
```

| thing | the one writer | token | who may read |
|---|---|---|---|
| xe key table, write-set ring, control page | L | `XsOwn` (`xs_own`, exit 93 in a child) | L; shards write only their own xq rings (xe_ring.tl), which L copies in with `xw_take`; the stager reads by kid and ring index |
| xe arenas | L at fill, each shard its own columns | none (xe's partition rule) | shards, L |
| v3_rt (records, seqlocks, epochs, xe marks) | L | `V3Own` (`v3t_own`, exit 92 in a child) | L; forked readers holding a reserved v2 reader slot, at a pinned epoch |
| r3's ring | L | `R3Prod` (`r3_prod`, exit 100 in a child) | r3's workers |
| datadir v2 (staging, layers, WAL, merges) | the stager | `v2l_set_owner` | L and forked readers through v2 reader views |

Rules both sides keep:

- **L maps everything, before any fork**: `xs_plan` and `xm_open` (xe's one mapping), `xs_open`, then `d3_xe_attach`, then the store's open (which
  forks the stager and r3's workers, so both see xe's regions). A token made before a fork and used after
  it is a compile error (tl0c 118); a forked process that calls an owner function halts.
- **Shards hold no store handle and no reader slot.** Everything a shard reads is in xe's arenas.
- **A forked reader of disk3** (the split mempool process, a claimed build child) needs a v2 reader slot
  reserved by L before the fork (`d3_xe_reserve`) and its own claim in the child (`d3_xe_reader(slot)`).
  Any other forked process that reads the state halts (92) before it touches the table.

## 2. Keys: the hand-over

A key is in exactly one tier at a time, and it moves only by an explicit hand-over:

1. **Cold.** Its committed value is v3_rt's entry (resident) or the store's (not resident). Admission's
   prefetch makes the keys of the txs it admits resident (one io_uring batch; the device read happens
   there, off L).
2. **Fill** (L: `d3_fill_ahead(kids, n, out)`, `xc_fill(o, kid, kind, out32)`). The entry is made resident
   if it is not (a key admission did not prefetch: one batch for the block's misses, counted), its
   committed value goes into xe's arena, and the entry is **marked xe-owned** (v3_rt word 0 bit 4). From
   then on xe holds the tip, and the entry's committed value is stale from xe's first write. Marked
   entries are never evicted.
3. **Hot.** xe writes the key in its arenas and emits write-set entries. disk3 makes no versions of it.
4. **Release** (L: `d3_release(kid, val)`, `d3_release_acct(...)`). Allowed only when the committed
   watermark (section 4) is past the key's last write and no pending block writes it. L writes the final
   committed value into the entry, clears the mark and stamps the table's epoch: the key is cold again.

**Reads at an epoch.** A forked reader pins a table epoch E and takes a resident entry only under the
seqlock rule (disk3.md 3.1). **An xe-owned entry is a miss for it**, answered by the store at E exactly
(its v2 view at E; a lagging view is moved to E first, `v3t_rd_lag_need`), since the entry's value may be
older than xe's committed writes. On L, `d3_read(kid, out)` gives a key xe holds from the store at the
committed head (the stager drained first) and any other key from its entry; it never inserts.

## 3. The write set

One format feeds r3, the stager and xe's undo log: per written key per block, one 40-byte entry
(`kid u32 | kind u32`, then the 32-byte big-endian value) at monotonic ring index `off + j`, with a
parallel 32-byte old value (the committed value before the block). Keys are xe kids: the key-table entry
holds keccak(addr), keccak(slot), the raw slot and the raw address, hashed once at intern, and nobody
downstream hashes a key again. Kids are xe's, never v3_rt entry indexes (those move under eviction and
are never persisted).

| kind | value | r3 | stager |
|---|---|---|---|
| SLOT | the slot's word (zero deletes) | `r3_slot(hown, hslot, v)` | put or delete, both hashed keys |
| ABAL, ANONCE, ACH (one group, in order) | balance, nonce (low 8 bytes), code hash (zero: absent) | one `r3_acct`; ACH zero: `r3_delacct` | account put, or delete when ACH is zero |
| ACC (right after its group, only when changed) | TIP-1108 commitment | part of that `r3_acct` | the account's commitment |
| DEL | unused | `r3_delacct` | account delete with its storage |

The ordering rules (the only ones: no sequence numbers, nothing downstream dedups):

- **One entry per key per block, carrying the final value**, from exactly one emitter (xe's partition).
- **An owner's DEL comes before every slot write of that owner in the block**, with the account's group
  beside it (ACH zero when it stays absent): r3's delacct wipes the owner's storage, and the group's old
  values are what an undo needs. xe puts L's own entries, where DELs come from, first in the range.
- **A contract the block creates has its account group in the same block as its first storage write**
  (r3 needs the account's leaf or an `r3_acct` in the block).
- Across keys order is free: r3 and the stager are last-write-wins per key and see one write per key.
- **An ACC after a group with ACH zero applies nothing**: it carries the old commitment for an undo, and
  the account stays absent (r3 takes the group as one `r3_delacct`, the stager as a delete). Applying it as
  a commitment write would re-create an empty account.

Entries may stream into r3 before the block closes: `d3_r3_range(off, n)` while the block runs (the
nonce keys, final as each shard's ring batch is taken), `xc_block(o, off, n)` for the rest at close.

## 4. Blocks: close, register, commit, drop, watermark

```mermaid
sequenceDiagram
  participant L
  participant R3 as r3
  participant D3 as disk3 (on L)
  participant S as stager
  L->>L: xw_begin, xw_put / xw_take, xw_end (range off, n)
  L->>R3: d3_r3_range (shard batches, as they are taken)
  L->>R3: xc_block(off, n): the rest
  L->>R3: d3_xe_close(num): r3_close
  L->>D3: d3_xe_root(bn, root): root, storage roots, bucket records kept
  L->>D3: d3_block_ws(d32, parent32, off, n): O(1) bookkeeping
  Note over L,D3: consensus finalizes d32
  L->>D3: d3_commit(d32): destroys wipe resident slots, table epoch moves
  D3->>S: entry: ring range + r3 roots and records
  S->>S: stage the range from ring + key table, finalize, done := epoch
  L->>L: xs_set_committed(d3_xe_committed()), xk_reclaim, xw_release
```

- **Register.** `d3_block_ws(d32, parent32, off, n)`: the block's ring range, digest, parent (a pending
  block or the committed head) and the r3 close that rooted it. No probe, no copy.
- **Commit** (`d3_commit(d32)`, d32 a child of the committed head, in order). disk3 zeroes the resident
  slot entries of every account the range destroyed (`v3t_xe_wipe`), moves and publishes the table's epoch
  (`v3t_xe_commit`), hands the stager one entry (the range, r3's root, storage roots and bucket records),
  drops every pending block not under d32 and re-parents d32's children to the head. The stager stages
  the range from xe's ring and key table (accounts first, then slots with both hashed keys), finalizes v2
  and publishes done := the epoch. **A block is committed once the stager finalized it**: the WAL record
  is written and synced by the stager, and a crash before that recovers to the previous committed head.
- **Drop** (`d3_xe_drop(d32)`): the block and its descendants are forgotten; xe undoes them in r3 first
  when r3 stands on them.
- **Watermark.** `d3_xe_committed()` is the newest block the stager finalized; r3 closed every block
  before its commit, so it is min(stager done, r3 closed). L publishes it with `xs_set_committed`, and only
  then may xe `xk_reclaim` kids freed at or below it, `xw_release` a committed range, and release keys whose
  last write it covers. The stager and r3 may assert `xk_reusable(kid, N) == 0` for every kid of a block N
  they still hold.

## 5. Fork switches

xe's arenas hold the tip only, and disk3 keeps only each pending block's range, digest and parent (no
per-write versions: a probe and an insert per write would cost L 7-12 ms a block). A switch from tip A
to tip B over their common ancestor C:

1. xe undoes A's blocks down to C in its arenas from the old values, and L calls `xc_undo(o, off, n)` for
   each, newest first: disk3 streams the old values into r3 last entry first (an account group whole) and
   rebuilds in r3 every account the range destroyed (its storage from the store and the path). A range
   with a DEL but no group for that account is refused: the fields before the DEL are not in the write set.
2. For each block from C to B, oldest first, `d3_ws_of(d32)` gives its range; xe re-applies it in its
   arenas and L calls `xc_block(o, off, n)`.
3. A destroy undone outside `xc_undo`: `d3_r3_rebuild(kid, ...)`.

All of it is off the hot path: a switch happens only when consensus picks another proposal.

## 6. What each side assumes, and what holds it

| assumption | held by |
|---|---|
| no device read on L in steady state | admission's prefetch; L's misses are batched and counted (`d3_xe_stat` 0, 1) |
| a forked reader never takes an xe-owned entry's stale value | the `v3t_rd_a` / `v3t_rd_s` miss rule; tests/store/v3_rt.sh canaries 12, 13 |
| eviction never drops an xe-owned entry | `v3t_evict_s1` / `v3t_evict_a1`; canary 11 |
| disk3 in xe mode equals full mode after every block and commit | tests/node/state_disk3/xe.sh: the same G, E, R and C lines as STATE_FILES=full, and the stager's store root equal to the head's after every commit |
| kids stay stable while a consumer holds their block | `xk_reusable`; tests/xe_st |
| undo then re-apply gives the same roots | tests/xe_cold (in memory); xe.sh's switches and rebuilds (disk3) |

## 7. Open

- r3 reading the ring and key table directly instead of an `r3_slot` per entry from L: W2's option if L's
  ~10 ns per entry shows in a profile.
- The first xe-over-disk3 node run waits on xe's executor (`xe_par_block` / `xe_ser_block`) and builder.
- Account-field writes stay in the general tier on L; the hot shape writes SLOT entries only.
- src-tl/xe/xe_cold_mem.tl applies an ACC after a group with ACH zero (`xc_put` calls
  `bk_state_set_config_commitment`, which re-creates the account): it should skip it, as
  src-tl/tests/d3xe_full.tl does.
