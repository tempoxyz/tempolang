# xe TL_XE=3: the pipeline's hot segment on the kernel

Status: built, Nov 29 2026. Code: src-tl/xe/xe_x3.tl (prefix x3_), its seams
in src-tl/xe/xe_pipe.tl (xpp_exec_once's switch point, xe_exec_run,
xg_propose), node/import.tl (xe_block_begin's result, the import's first
receipt index, and xe_hot_base; src-tl/xe/xe_none.tl's stubs elsewhere), src-tl/xe/xe_nst.tl (the journal: xn_jn, xn_jmark,
xn_jent, xn_jval, xn_jacct; the prefetch seam: xn_pf_on, xn_pf, xn_pf_acct,
xn_pf_flush; xe_nst_d3.tl's over disk3) and src-tl/xe/xe_fe.tl (xfe_okft: a 0x76 naming no fee token
walked as hot). Test: tests/node/xe_x3/run.sh (scripts/test.sh, groups xe
and val_full).

## What runs

TL_XE=3 in a STATE_FILES=xe build (the validator through xe_glue.tl, the
offline builder with XE_PIPE=1) changes only xe's pipeline (docs/engine/
xe_intake.md section 3.1). TL_XE unset is unchanged; TL_XE=1 is X-M1's hook
inside the import (docs/engine/xe_m1.md), unchanged; in TL_XE=3 X-M1's hook
is off (xe_nb.tl xe_block_begin).

A block is [hot segment][general segment] (docs/engine/xe_parallel.md). The
builder orders it so: every transaction the kernel runs goes first, in
selection order, then the rest in selection order (x3_order). That is a
valid order for any block the builder makes: a hot transaction is an
expiring-nonce one whose fee payer is its sender, so no per-sender nonce
sequence ties it to the others, and the general transactions keep their
relative order. TL_XE3_ARRIVAL=1 keeps the selection's order instead: the
hot segment is then its leading run (the differential against TL_XE unset).
Per proposal, on the leader, after selection:

1. **Records** (x3_prep, x3_walk, XE_KB at a time). The pipeline's records
   (xe_src.tl's slab; the v0 feed fills only the hash, length, gas limit and
   a sender when the node already has one) are completed once per hardfork
   as admission would: one walk of the raw bytes (xe_fe.tl xfe_t76: the hot
   shape, transfer or transferWithMemo, the fee token pathUSD or none, in
   which case the call's token pays, as X-M1's), the senders missing
   (keccak256_many of the signing payloads, one batched recovery), the replay
   hashes and seen keys (keccak256_many), account indexes and token columns
   (xe_idx.tl). The mark (beside the slab, one cell a ref
   tagged with the arrival's XR_POS and hash: x3 writes nothing into the
   record's last word, XR_SEEN_KID) says done, hot or not, and why not.
   A record xe's own intake admitted (TL_XE_SRC=1: a ref of admission's
   pool, flags hot, sender and admitted, a transfer or transferWithMemo;
   x3_adm) is not walked or hashed again: its front worker walked it,
   recovered its sender and hashed its replay hash and seen key with the
   same keccaks; only its account indexes and token columns are x3's
   (admission's are its own index's, xe_aix.tl). Every position of the selection is
   prepared; the candidates are those whose records are hot and whose
   tokens' configs and fee side read this block (xe_nb.tl xe_tcfg, xe_fee:
   every block).
2. **Fill** (x3_acc, x3_bal, x3_utok). The kernel's arenas (xe_nb.tl xe_mm)
   are a cache of the node state: an account's facts (its flags byte),
   balance per token column and, for a transaction naming no fee token, its
   user_tokens entry being zero, are read from the node state on first touch
   and tagged with the fill epoch x3_ep (x3_ar: 128 bytes an account).
   Warm accounts cost nothing. The ring and seen table are filled on
   demand, per block, just before the kernel (x3_ring_need: the ring slots
   the candidates can write and the seen entries the kernel can look up
   without a cell; "The ring and the seen table" below), then kept by the
   kernel and x3_ring_sync. On a backend that batches its cold reads
   (xe_nst.tl's prefetch seam: xn_pf_on() 1), the fills read keys already
   fetched: before the candidates' fills one pass (x3_pf_block) queues every
   key this epoch's fills will read (each account's record and receive
   policy, its balance in each token it is used in, a sender's user_tokens
   entry; each account's once, X3_APF) with xn_pf / xn_pf_acct and issues
   them with one xn_pf_flush; x3_ring_need queues its keys in two rounds
   (the slots and the candidates' seen keys, then the seen keys of the
   hashes the slots held) and x3_ring_sync the general segment's slots
   4,096 at a time. Over the full state xn_pf_on() is 0 and no pass
   queues anything.
3. **Kernel**: xe_tx over the candidates in selection order (xe_batch's
   prefetches, on xe_mm). One that is not a plain success (XE_SLOW or an
   invalid one: nothing written; a revert, XE_REVERT, is taken back out of
   the arenas by x3_undo: the kernel's revert rows have not been compared
   with the generic path) goes to the general segment and the next runs (with
   TL_XE3_ARRIVAL=1 the segment ends there). A gas limit that no longer fits
   the block's non-shared gas ends the block (imp_execute1's gas cut): the hot
   segment so far is the block, the rest back to the queue's head. Then
   x3_order writes the refs as [hot][rest], and the segment's keys,
   keccak256_many: each position's ring slot key, the evicted hashes' seen
   keys, the trie keys of the records the writes make. xe_ser_block is not
   used: it runs a whole block on xe_par.tl's own state without stopping at a
   transaction it refuses.
4. **Emit** (xe_hot_put, from imp_execute1's xe_block_begin after exec_block_begin, before
   the general segment's first transaction): the hot segment's final values
   into the node state through xe_nst.tl, each key once (every balance cell
   the kernel wrote, the fee manager's balance and collected_fees per fee
   token paid in, the evicted seen entries zeroed, each seen entry and ring
   slot with its trie key, the ring pointer), then a new journal
   epoch (state_checkpoint: store/state.tl journals a record once an epoch,
   so a slot the segment wrote and the general segment writes again in the
   same epoch, exec's batched write-back at the block's end, would not show),
   then the receipts into the open receipts trie at keys 0..h-1 with
   cumulative gas and bloom (xe_nb.tl xe_take's tails, the lanes, the RPC's
   kept receipts). With r3 roots (TL_FULL_R3=1), while the writes go in
   (every TL_XE3_R3E_N writes, default 4,096: xe_x3.tl x3_r3_tick) and
   right after them, before the receipts, the segment's dirty records go to
   r3 at once (xe_nst.tl xn_root_early, store/state_r3.tl sr3_early: the
   root's stream, mid-block), so r3's workers apply and hash them during
   the rest of the writes, the receipts, the general segment and the
   receipts root rather than after the block's close; a record written
   again is marked and streamed again at the root, and a slot whose
   account is absent at that point stays dirty for the root to decide.
   Any point between two writes is safe (a write is whole when xn_wr
   returns). TL_XE3_NOR3E=1 streams at the root only, as before; a
   TL_XE3_R3E_N larger than the segment's writes streams once, after them. The import's own receipts start at h and its gas at the
   segment's: roots, receipts root, bloom and the seal stay the node's.
   (The nonce writes prefetch the slot-table cells their probes start at
   (xe_nst.tl xn_spf, store/state.tl bk_state_sprefetch: the big table's
   and the TL_NOCOW overlay's, 16 keys ahead; the records they name 8
   ahead), the balance writes their records (xn_hpf), and the new seen
   entries and ring slots take their trie keys in the write
   (bk_state_sstore_h); x3_ring_need's reads prefetch the same way, and
   x3_keys skips each ring slot key x3_ring_need already hashed (x3_rkp)
   and each evicted hash's seen key (x3_okp). Each ring slot keeps two
   record handles (x3_hdl, 16 bytes a slot, kept across epochs): its own
   record and the seen record of the hash it holds, from x3_ring_need's
   reads (xe_nst.tl xn_rdh) and emit's writes; emit's writes of the ring
   slot and the evicted seen entry, and later reads of them, offer them,
   so those writes find their records without a probe (a stale handle is
   checked and only slower, st_hint_slot). The slots and seen entries
   expected in the big table are prefetched there only (xn_spfb, not the
   TL_NOCOW overlay's cell); x3_ring_need reads the slots first, then looks
   for their hashes' cells, prefetched as each slot is read. Each of those
   loops also fetches, X3_PFK = 48 positions ahead, the line holding the
   key its table prefetch (X3_PFD = 32 ahead) hashes (x3_tsp's, a record's
   XR_SEEN), a handle's record whole ahead of a write (xe_nst.tl xn_hpfw),
   and the balance write-back an account's xi record 16 ahead. A ring slot
   with no handle yet (the first pass over the ring after a start) is
   offered a guessed record (x3_gslot, x3_gseen): records stay where they
   were made, so a ring loaded or written in order puts slot p + 1's
   record a fixed stride after slot p's and its hash's seen record at a
   fixed offset from it; once two strides (offsets) in a row agree the
   next one is offered, checked by st_hint_slot like any handle (a wrong
   guess costs the line it read, then the probe), and prefetched in place
   of the table cell. xn_guess_on() is 0 over disk3, whose handles are not
   records.)
5. **General**: xpp_exec_once assembles and executes the rest as today
   (build-mode imp_execute on just those refs; failed ones struck and the
   block executed again, writing the hot segment again each time).
6. **After** (x3_after, once the execution is final): first the block's
   senders by position for the RPC (x3_senders): the import ran the general
   segment alone, so its sender table (node/import.tl imp_senders, which
   vt_rx_save keeps beside the kept receipts and node/rpc.tl's store reads
   as each transaction's from and fee payer) holds the general senders at
   0..g-1; they move to h..h+g-1 and the hot records' senders (XR_SENDER)
   fill 0..h-1, only while the RPC keeps receipts (imp_keep). Then the
   cache follows the general segment and the block's end: the ring slots the general segment
   wrote, from the kernel's pointer to the node's, are read again (each
   slot's hash, held from here; the evicted one's cell gone when the cache
   held the slot; the new one's seen value), and each cached value whose record
   the block's journal shows written after the hot segment's writes is
   refreshed in place from that record (x3_inv; x3_rm_find maps a slot key
   to its account): a balance in a token xe knows (xn_jval: the slot
   record's value now, no read through the state), a receive policy (the
   flags' XF_POLICY), a user_tokens entry, an account record's facts (code,
   an existing account with nonce 0, from T14 a configuration commitment:
   xn_jacct, x3_facts_sync). Nothing is dropped: the general segment costs
   the next blocks no fills. The fee manager's balances and collected fees,
   and the tokens' configs, are read every block anyway. The cache then
   reflects the block once it is sealed (x3_sealed: x3_tag).

   The reverse map (slot key to account: x3_rm_put, x3_rm_find) has 4-byte
   cells, 8 per account of xe's account cap (xe_idx.tl xi_cap,
   TL_XE_ACCTS; three keys an account, load at most 3/8): mapped at its
   largest (32 MiB at XI_MAX), touched only in its first 8 x cap cells, so
   its resident part follows the cap (32 KiB at 1,024, 4 MiB at 131,072).
   Account lookups go through xi_find, which probes the capped table.

**The selection's estimate.** xe_pipe.tl's selection caps a block at what
fits the time left over the learned ns a transaction (xpp_xns, a moving
average). A cache filled from nothing is not a cost of the block's size:
x3 reports it (x3_once_us: the cold account fills past X3_FILL_SS = 200 us
a candidate) and xg_propose learns from the execution less it; the first
execution's deadline (imp_b_deadline) moves by it too. The ring and seen
fills (x3_rfill_us) are now the block's own work, at most three reads a
candidate, and are learned. Besides node/propose.tl's rule
(PR_EST_MIN transactions or more, or a capped block that filled its cap)
xe_pipe learns from every block of XPP_EST_N = 32 or more, and a sample is
at most XPP_XNS_MAX = 200 us a transaction. Before this, a bench-box disk3
run's first hot block (809 transactions, 11.4 s, nearly all of it the ring
fill read slot by slot from disk3) set xpp_xns to about 14 ms, the cap to
87 transactions a block, and no 87-transaction block (under PR_EST_MIN)
could lower it: 111.7 tx/s for the rest of the run. That fill (every live
ring slot and its seen entry, up to 3,000,000 of each, in the first block:
11.2 s one by one and 26.8 s batched over disk3 on the bench box at
88e2ab23) is gone: x3_ring_need reads per block only what that block can
reach.

A proposal whose parent is not the block the cache reflects (a decoy, a
nullified view, a rewind, a proposal that failed or never sealed, a cache
whose ring pointer is not the node's) drops it first (x3_drop): a new
epoch (every account's cells and every ring slot stale), the seen table
emptied (the cells of the slots held that epoch deleted, by x3_hold's list,
or past X3_HLD = 750,000 of them the whole 64 MiB zeroed) and the kernel's
pointer read from the node; nothing else is read. Correctness first; the
counter says how often. A drop costs microseconds to tens of ms, no longer
a ring fill.

The cache follows every block it can, so that parent is almost always the
last block: a proposal with no hot segment (every position general, or an
empty block) on the block the cache reflects keeps it (xe_x3.tl x3_keep0:
live with a segment of 0, so the import's xe_hot_put marks the journal,
x3_after follows the block's ring slots and refreshes every account its
journal shows written, x3_sealed tags it), and so does a peer's block
imported on it with TL_XE_VERIFY=0, and under TL_XE=4 (xe_x3v.tl
x3v_keep, the same through the import's plain verify branch; xe_vfy_end
tags it, and a catch-up that stops part way leaves the cache invalid).
x3_keep= on the XP and RESULT lines counts those blocks. Measured on the
Hand (tests/xe/multi.sh, four xe validators rotating leaders, about 100
blocks): proposals' drops 12 / 13 / 14 / 17 per validator on main, 0 with
the cache following the others' blocks (kept 70-83 each), every chain
identical and REF's import all ok; with TL_XE=4 the ring stays exact on
every validator (x4_cov 114-288, no drop).

## The ring and the seen table

NonceManager keeps ring (3,000,000 slots of replay hashes; ring_ptr the
next one written) and seen (replay hash to its transaction's valid_before).
A transaction with replay hash h at slot p = ring_ptr is invalid when
seen[h] > now (a replay) or when the hash old that ring[p] holds has
seen[old] > now (the ring is full); else it zeroes seen[old], writes
ring[p] = h and seen[h] = valid_before, and moves ring_ptr on. The kernel
reads exactly seen[h], ring[p] and seen[old]; xe_hot_put writes what it
wrote.

The cache keeps ring slots, each with its fill epoch (x3_rsl: held when it
is x3_ep), and xe_kern.tl's seen table, whose cells each name a ring slot
holding their hash (the expiry in the XE_EXP column by slot). Every cell
names a held slot: cells are only put naming one, and a drop empties the
table as it unholds every slot. Between blocks (the sealed block the cache
reflects):

- (I1) a held slot holds the node's hash for it;
- (I2) a cell's expiry is the node's seen value of its hash, or the node's
  is 0 and the cell's expiry is at most the time of every later block;
- (I3) a hash with no cell says nothing: the node may hold any value.

**Before the kernel** (x3_ring_need), with m candidates (the most the
kernel can run; each one it runs moves the pointer once) and p0 the
kernel's pointer:

- (a) each slot of p0 .. p0 + m - 1 (mod 3,000,000) not held is read and
  held (I1); its hash is the one a transaction there evicts;
- (b) each of those slots whose hash has no cell: seen[hash] read (keccak
  of the hash as x3_ring_sync and x3_keys do), a cell naming the slot put
  when nonzero (exact);
- (c) each candidate whose hash has no cell: seen[h] read (XR_SEEN, admission's
  key: no hash). Above the block time, it is a replay of a transaction the
  cache never saw: refused here (x3_why 56, the kernel's XE_INV_REPLAY
  code; the generic path refuses it too), with TL_XE3_ARRIVAL=1 the
  candidates after it to the general segment (90). At or below the block
  time (0 included) it reads as no cell does, and stays without one.

All of it is queued through the prefetch seam in two rounds (the slots and
every seen key known so far, then the seen keys of the hashes the slots
read), each issued with one xn_pf_flush before its reads.

**The kernel then decides as the node does.** The replay check of a
candidate h reads a cell that was there (I2: the node's value, or 0 and an
expiry at most now, which reads the same: not a replay), or no cell, where
(c) read a node value at most now (or refused the candidate). The ring-full
check at slot p: p lies in p0 .. p0 + m - 1, held after (a), so ring[p] is
the node's; seen[old] is a cell (I2, or put by (b)) or (b) read 0. Within
the block the node's ring and seen change only by this block's earlier hot
transactions (the general segment runs after), and the kernel's table
holds exactly those writes: an insert puts h's cell (a duplicate is then a
replay), an eviction deletes old's (the node zeroes it), and a slot is
written at most once a block (m is below the ring's size). A candidate the
kernel refuses for any reason leaves the arenas as they were.

**After the block** I1 and I2 hold again. The kernel's writes are to held
slots and its cells exact (valid_before; an eviction deletes). The general
segment writes the slots from the kernel's pointer to the node's, which
x3_ring_sync reads again: each slot's new hash (held from here) and its
seen value (a cell put, or renamed to this slot if the hash had one: the
node's value is its newest insert's), and the evicted hash's cell deleted
when the cache held the slot (the node zeroed it). When it did not, the
evicted hash is unknown; if it has a cell (naming another held slot: a hash
in two slots), the cell stays: the node evicted it only because its value,
the cell's expiry, was at most that block's time (I2's second case), and a
later insert of the hash, the kernel's or x3_ring_sync's, renames it. A
revert the kernel took back (x3_undo) deletes the transaction's cell and
puts the evicted one back with an expiry at most now. A failed execution
or a proposal never sealed leaves the cache unkept (x3_live 0): the next
proposal drops it.

**Why every candidate's seen entry.** A hash whose node entry is live but
has no cell (a transaction included before the epoch: before a drop, the
node's start, or in a block another validator proposed) would pass the
kernel's replay check. (c) reads it for every candidate the kernel can run,
including those after a first refusal. TL_XE3_CANARY=2 skips (c), and the
rpl input's replays (after a drop their hashes have no cell) then run hot
and change the chain.

**What it reads.** At most three values a candidate: its slot (once an
epoch: then held), that slot's hash's seen entry (none for an empty slot,
or a hash with a cell) and its own seen entry (none when it has a cell).
Before the ring wraps the slots ahead are empty; once the cache has written
a slot within the epoch, its slot and its hash's cell are held. A full ring
after a drop or at the node's start costs up to three reads a candidate
until the pointer has come round. Entries written before the epoch expire
at most 300 s (MAX_EXPIRY_SECS) after it began, after which (b) and (c)
could be skipped, but for a genesis's own seen entries (no expiry bound);
not done (on a chain with the token below, a genesis has none).

**When the reads are skipped.** Both skips stand on one property of the
chain:

- (P) every nonzero seen entry's hash is held by some ring slot, and a
  ring slot no transaction wrote is empty.

The precompile keeps (P) (examples/precompiles/nonce.tl
check_and_mark_expiring_nonce): seen[h] becomes nonzero only by the insert
that writes h into ring[ptr], becomes zero only when the slot holding h
evicts it, and nothing else writes the NonceManager's seen entries, ring or
pointer. So (P) holds on a chain whose genesis held no NonceManager
storage. A genesis can break it: a seen entry it holds that no slot holds
is never evicted, and live it refuses that hash for good, which a cache
that skipped (c) would miss.

The check is a sealed type, `sealed GenesisClean = x3_gclean;` (tl0c's
units pass: only x3_gclean makes one, error 115 elsewhere, and a value must
be ruled nonzero before it is passed on, 116; tests/units
reject_genesis_unchecked, reject_genesis_zero, ok_genesis_clean).
x3_gclean runs once a process, at the cache's first epoch (x3_drop), and
mints the token on either of two checks:

- the genesis this process sealed held no NonceManager storage
  (node/state_full.tl sf_gnm: prestate_reset checks state_has_storage when
  the genesis load ends, on the alloc and its state files, the state block
  1 runs on; after the seal no prestate line or state file loads, so every
  state the node runs on descends from it by blocks). This is the check a
  running chain needs: blocks before the cache's first epoch (the bench's
  funding blocks, a block x3 skips) write the ring, and the first epoch's
  state then holds NonceManager storage though (P) holds. Over disk3
  (xe/xe_nst_d3.tl xn_gnm 0) it is never made: a datadir at any height
  carries the same genesis lines.
- the state that epoch starts on holds no NonceManager storage
  (state_has_storage, node/iface.tl: no nonzero slot; so no seen entry, no
  ring slot, pointer 0). A state with none has ancestors with none (a
  NonceManager slot that is nonzero never returns to zero but for an
  evicted seen entry, whose ring slot keeps a hash), so its genesis had
  none. It holds whichever loader built the state (A/S lines, a state
  file, a disk3 datadir at height 0).

Either way (P) holds for every state the cache meets on that chain later,
rewinds and forks included. Any other start (a genesis or datadir that
holds NonceManager storage, a disk3 node started past blocks that used the
ring or 2D nonces) gets no token, and every read stays. x3_ring_need's skips
take the token (x3_ring_cov, x3_ring_skip).

With the token each drop also records x3_et (x3_ring_tail): node slots
from it on were empty when the epoch began. 0 at the first epoch when its
state holds no NonceManager storage (every slot empty); at any other drop the node's pointer
np when the ring never wrapped, else XE_RN (nothing known). Under (P) a
slot is written only at the pointer, which moves by one and wraps at
300,000 before T11 and XE_RN from T11, forks only moving forward, and a
written slot holds a replay hash (a keccak256, never zero). A wrap at XE_RN
writes slot XE_RN - 1 first, and one at 300,000, or a pointer past it,
writes slot 299,999; so slot XE_RN - 1 empty, and slot 299,999 empty when
np < 300,000, mean no wrap and no slot from np on written: two reads a drop
(not in x3_rfill_n). Every slot written during the epoch is held (the
kernel's slots, x3_ring_sync's), so a slot not held from x3_et on is empty.

- (a) skipped: a slot not held at x3_et or above is held with a zero hash,
  no read (x3_esk counts them).
- Covered (x3_ring_cov): x3_et 0, or every slot held this epoch (x3_hln >=
  XE_RN, as TL_XE=4's x4_covered). Then every hash with a nonzero seen
  entry has a cell (it is in a slot, held: when the slot was held its
  seen value was read and a cell put, or the kernel or x3_ring_sync wrote
  it with one; after that the entry changes only by an insert, which puts
  or renames the cell, or an eviction, which deletes both), and every slot
  not held is empty. x3_ring_need then reads nothing: (a) as above, (b)
  none (a hash with no cell has seen value 0), (c) none (the same: a
  replay of a hash with a cell is the kernel's to refuse). x3_cov counts
  those calls.

A fresh chain is covered until its first drop and, once the ring has
gone round in one epoch, again; after a drop at pointer np, (a) is
skipped for the slots from np on (until the ring wraps, the first
3,000,000 transactions) and (b) and (c) are read as before. TL_XE3_CANARY=3
mints the token without its check.

**The expired-genesis token.** A state-bloat genesis (tempo
generate-state-bloat without --no-nonce-ring) fills the ring: every slot
holds a hash and its seen entry is 1, so (P) fails and GenesisClean is never
made, and x3_ring_need reads (a), (b) and (c) for every candidate. Those
seen values are all far below any block time, which gives a second
property:

- (E) every seen value the genesis holds is at most T, and T is at or below
  the block's time.

What the precompile does with a seen value (node/handler_ft.tl
hd_ftn_mark, examples/precompiles/nonce.tl): (c) refuses the transaction
only when the stored value is above now (a replay), and otherwise the
insert writes the candidate's entry (valid_before) and ring slot; (b)
refuses only when the evicted hash's value is above now (a full ring), and
otherwise writes that entry zero. A value at or below now therefore acts
exactly as 0 (absent) in every path, and the zero is written whatever was
read: x3_put_nonce writes it for every evicted hash (X3_TOLD nonzero),
read or not, through the slot's record handle or a lookup when the handle
is stale, so the state and its root do not depend on the read. A replay
is still refused: its own entry is above now and has a cell (below).

Under (E), a seen value above T is an insert's (valid_before > now >= T)
by a transaction since genesis, and stays nonzero only while a slot that
insert wrote holds the hash (an eviction zeroes it). So once every slot
written since genesis is held this epoch, every hash with a value above T
has a cell (held slots put one, as for GenesisClean's coverage), and a
hash with no cell has a value at most T <= now: (b) and (c) read as 0
without a read, and (a) stays (it names the hash the eviction zeroes).

- The check (node/state_full.tl sf_gx_scan, with sf_gnm when the genesis
  holds NonceManager storage): one pass over the NonceManager's slots. The
  pointer (slot 3) gives the genesis pointer gp; every other word that fits
  a u64 counts toward T (seen entries, any small ring word, anything else
  in the account: T is their largest); a word above 2^64 - 1 must be a ring
  slot, checked by counting them (B) and then the ring slots
  keccak256(u(i) . u(2)), i from 0 up, holding such a word, until they
  reach B (at most 3,000,000 keys, hashed 256 at a time). It also keeps
  the genesis words of slots gp - 1 (mod XE_RN), 299,999 and XE_RN - 1.
  sf_gx 1 when it passes. Over disk3 it is never made (xe_nst_d3.tl xn_gx
  0), as GenesisClean's sf_gnm.
- The token, `sealed GenesisExpired = x3_gexp;`, minted once a process at
  the cache's first ring fill when sf_gx is 1 and T is at or below that
  block's time; x3_gx_cov checks T against every block's time again (a
  rewind's block may be older). Never with GenesisClean.
- The hold (x3_gx_hold, at each epoch's first ring fill): every slot
  written since genesis is on the arc of n slots from gp to the pointer
  (mod XE_RN) unless the pointer came round. A pointer that comes round
  writes one of gp - 1, 299,999 (a wrap at the pre-T11 capacity) or
  XE_RN - 1 (one at XE_RN) before it writes any slot twice or any slot off
  the arc: with gp = 0 a wrap writes the capacity's last slot first; with
  gp > 0, back at 0 the pointer must pass gp - 1 to reach the arc's end at
  or past gp, and a wrap at 300,000 from 0 again writes 299,999. So each
  of those three slots that is off the arc must still hold its genesis
  word (a written slot holds a transaction's replay hash; this assumes no
  transaction's replay hash equals one of those genesis words), at most
  three reads; then the arc's slots are read and held with their hashes'
  seen values (x3_ring_sync, two reads a slot, in x3_rfill_n). At most
  X3_GXP (65,536) slots; and after a drop only when n is at most the
  epoch's first block's candidates or the average an epoch has had (two
  reads a slot held against two saved a candidate). An epoch that does not hold reads as without the
  token. During the epoch every slot written is held (the kernel's,
  x3_ring_sync's), so the hold lasts until the next drop.
- TL_XE3_CANARY=4 mints the token and takes its time bound without their
  checks (tests/node/xe_x3 gsn: its genesis seen value 2^40 for a later
  transaction's hash, so that replay runs hot and the chain differs);
  TL_XE3_CANARY=2 also skips the hold (rpl: a replay after a drop runs
  hot).

On a lone validator with no drop the first epoch holds the few slots the
warm-up wrote and every candidate then costs one read, its ring slot.

## Coverage: the ring loaded whole (TL_X3_COV=1)

Once every ring slot is held in the epoch (x3_hln reaches 3,000,000), every
live seen entry has a cell, so x3_ring_need reads nothing (xe_x4.tl
x4_covered and x4_ring_skip). On its own that takes a full lap of the ring
in one epoch. TL_X3_COV=1 (src-tl/xe/xe_x3r.tl, default off) loads the
whole ring once an epoch, so coverage holds under TL_XE=3 too:

- **In memory**, x3_ring_sync reads the whole ring at the epoch's first hot
  segment, as TL_XE=4's x4_ring_load does. This is a one-time cost
  (x3_once_us).
- **Over disk3**, the node does not read the ring itself. disk3's nonce
  tables (node/state_disk3_hot.tl) hold ring[i] for every index and seen[h]
  for every hash in the ring, and the feeder process that built them answers
  dump requests from them (d3hd_*). Each answer covers a window of 65,536
  indices: per index i, the hash h = ring[i] and seen[h]. The feeder reads
  the tables between two reads of the readers' generation word
  (node/state_disk3_rds.tl). When it is the same, even and held, every tuple
  is the committed value at the tables' epoch S, with P their ring pointer;
  otherwise the answer says "not still" and the window is asked for again.
  L asks for one window a block and installs the last answer at the next
  block's hot segment, before x3_ring_need. It never waits.

Coverage is claimed only with the clean-genesis token (x4_covered needs
x3_gc, as TL_XE=4's does since the token landed): a genesis seen entry no
ring slot holds is in neither the dump nor the ring. Over disk3 the token is
not minted today (xe_nst_d3.tl xn_gnm answers 0: a datadir may be past
genesis), so there the load holds every slot and names every ring hash's
seen value, which leaves x3_ring_need's (a) and (b) nothing to read, and
only (c), each candidate's own seen entry, stays on L (one read a
candidate instead of up to three).

Installing a window, with T the kernel's pointer:

1. First every slot of P .. T - 1 not held is read through x3_ring_sync, at
   the tip's values. Those are the only slots a commit after S or a pending
   block can have written.
2. Then each tuple whose index is outside P .. T - 1 and not held takes its
   slot (held from here). A cell is put for its hash when the seen value is
   nonzero and the hash has no cell.

After S, seen[h] changes only through a write of a slot in P .. T - 1:

- an insert of h there, which left h a cell, so h is skipped;
- an eviction of h from there, which zeroed a value that was at most that
  block's time (I2's second case).

So I1 and I2 hold after each window. A drop starts the windows again from
index 0. Once every index has been offered, any slot still not held is read
through x3_ring_sync, and coverage holds.

**Its states** (named as docs/engine/disk3_states.md names disk3's):

- **The dump channel** is a second request channel of the builder and
  feeder protocol (machine 20). It goes Idle, then Asked (d3hd_seq written,
  x3r_out 1), then Answered: done equals seq, and the answer is still (1)
  or not still (2). It is asked only while the hot tables are held
  (machine 19, d3h_st 1, adopted by a poll), and its answer rests on the
  hot sync window (machine 21): the generation unchanged and even across
  the feeder's read.
- **The xe side, per epoch** (x3r_st): Loading (0), Covered (1) or Gave up
  (3). A drop starts a new epoch at Loading. Gave up and Covered hold until
  the next drop.
- **Off cases.** When the hot tables are off (any d3h_off reason,
  including 13 when xe starts its phase-2 seam), nothing is asked, and the
  epoch stays Loading with x3_ring_need's on-demand reads.

TL_X3_STRICT=1 (tests) counts in x3r_bad a covered epoch taking
x3_ring_need's read path, or a load that gave up; TL_X3R_CHECK=1 (tests)
reads every slot a window installs back from the node at the tip (its hash,
and its hash's seen value: equal or 0) and counts differences there too.
The tests require x3r_bad=0. Counters on the XP and RESULT lines:

| counter | meaning |
|---|---|
| x3r_cov | 1 when the epoch is covered |
| x3r_ins | slots installed from the feeder's windows |
| x3r_win | slots read on L by step 1 and the final sweep |
| x3r_us | L's µs for the load: this proposal's on the XP line, the run's on the RESULT line |
| x3r_ns | windows answered while the tables changed |
| x3r_chk, x3r_bad | slots read back (TL_X3R_CHECK=1); strict and check failures (must be 0) |
| x3r_on, x3r_gc | 1 when TL_X3_COV is on; 1 when x3 holds the clean-genesis token |
| x3r_cov_us, x3r_cov_blk | us and hot blocks from the first step to the first coverage (0: not yet) |

These counters are printed on every XP and RESULT line (zeros with TL_X3_COV
off, so a run's lines show whether coverage ran and when it held).

**The writes of a covered ring (xn_ring_wr).** A slot x3's fill reads has its
record in the record table when x3_put_nonce writes it. A covered ring is not
read, so each write missed the record table and, with no index offered, went
to the store, which L waited for. Measured on a four-validator disk3 net
(TL_XE=3 TL_XE_SRC=0, a ring filled by 3,000,000 transactions and the
validators restarted, 70k offered, 50 s, main 46ccd63): without TL_X3_COV L
spent 5.64 us a hot transaction on the build and the fill 2.14; with it
9.61 (the ring and seen fill fell to 0.32, but x3_emit_ns rose from 2.0 to
7.6 and L waited 0.495 store reads, 3.25 us, a transaction), and included tx/s
fell from 44,980 to 38,293. x3_put_nonce now writes the ring slot through
xn_ring_wr, which offers the slot's index as xn_ring_rd does
(state_disk3_hot.tl d3h_ring_at), so the miss is answered from the nonce
tables' memory: the store reads L waits for fall to 0.0002 a transaction
(N=3, 40 s: build 5.87, 6.05, 5.94 us off and 8.10, 7.36, 6.78 on; included
42.8k, 44.8k, 44.1k off and 41.4k, 42.3k, 44.4k on; verify p50 208, 208, 201
ms off and 191, 181, 181 on). Coverage still builds 1 to 2 us a transaction
slower than the on-demand fill, probably because the record-table fills the reads did
in batches (with hinted trie keys) now happen at the writes one by one:
TL_X3_COV stays off by default.


### TL_X3_COV at 75 GiB: why it does not help (2026-12-02)

Measured on bloat75gf, 150k offered, 30 s, D1's settings, unverified (the Rust replays were cut):

- Coverage holds from about the 40th block (all 46 windows installed, 0.26-0.28 s on L once). x3_ring_need's fill on L falls from 2.28-2.41 to 0.001-0.17 us a hot transaction.
- L's build is unchanged (6.5 us/tx in both arms in one A/B; XP 7.58/7.93 off against 7.73/7.75 on in another), and so is included tx/s (medians 101,783 off against 100,445 on; 104,435 on with the write prefetch below against 103,255 without).
- The time reappears in x3_put_nonce (~1.35 to ~3.98 us a hot transaction; emit ~2.1 to ~4.8).

The cause, counted by path on the xe_d3 devnet (20,568 hot transactions, x3_put_nonce's record-table writes):

| | resident probe | fill (insert) | hint |
|---|---|---|---|
| TL_X3_COV=0 | 41,715 (258 ns each) | 1,164 (372 ns) | 0 |
| TL_X3_COV=1 | 21,547 (269 ns) | 21,732 (494 ns) | 0 |

About one write a hot transaction turns from a probe of a resident entry into the insert of a new one. Without coverage x3_ring_need's own read of that key was the miss that inserted it (counted in x3_rfill_us). Coverage cannot take the insert away: it only moves it into the write. At 75 GiB the insert is the dearer part (a cold index and slab). So:

- a batched read ahead of the writes (TL_X3_PFW, tried and dropped) fired (~9.5M keys a run) and changed nothing (x3_pn_ns the same on and off);
- a record handle for the writes (xn_pf tickets through if_shint) would skip only the cheap resident probe.

Coverage stays off by default. Do not retry it as a read cut; only the reads that were pure probes of resident entries are left to save.

## Counters

The XP line (xe_glue.tl, x3_summary: the last proposal) and the builder's
RESULT line (node_build_xe.tl, x3_result: totals): x3_hot= x3_gen= (hot and
general transactions), x3_fill= (cells read from the node state), x3_inv=
(cached values the general segment changed, refreshed in place), x3_ring=
(ring slots caught up from general transactions), x3_drop= (cache drops,
total), x3_rev= (reverts undone), x3_cut= (blocks cut in the hot segment),
and L's ns a transaction, every phase from xe_exec_run's clock (the XP
line's exe_us = fill + kernel + emit + roots + rest): x3_fill_ns (records
and cold cells, a hot transaction; x3_prep_ns is the records' part: walk,
recovery, hashes), x3_k_ns (kernel and the segment's keys), x3_emit_ns (the
writes, the early r3 stream and the receipts; x3_rcpt_ns the receipts),
x3_rest_us (us, the block's: the execution less the other three and the
roots, so the general segment, the import's per-block work, the cache's
catch-up and every round's re-execution of a block that struck a
transaction; RESULT gives its mean a block. It replaced x3_gen_ns, which
divided this per-block rest by the block's few general transactions and
read as tens of us a transaction); then x3_why=<reason>:<count>,... (why
each transaction of the selection did not run hot; "-" when all did). Then
x3_rfill_us= (us in the ring and seen fills, x3_ring_need, and the drops),
x3_once_us= (the one-time us the selection did not learn: cold account
fills past X3_FILL_SS a candidate), x3_pf= (keys queued for prefetch; 0
over the full state) and xpp_xns= (the selection's learned execution ns a
transaction after this block). RESULT adds x3_blk= (blocks with a hot
segment), the totals of the first three, the final xpp_xns= and
xpp_xs_max= (the largest sample learned, ns a transaction). Both end with
x3_rfill_n= (values the ring and seen fills read from the node:
x3_ring_need's and x3_ring_sync's); the XP line then gives the block's us:
x3_asm_us (x3_hot's end to the import: the general block's assembly and
decode), x3_imp_us (the imports less emit and roots: senders, block begin
and end, the general transactions), x3_aft_us (x3_after), x3_r3s_us and
x3_r3w_us (r3's streaming, early and at the root, and its root wait; 0
without r3) and x3_root_us (the receipts and state roots, the P line's
root_us). Both then give x3_gn= and x3_gh= (run totals: ring slot and
seen records x3_ring_need guessed, and the guesses that were the record).
RESULT ends with x3_cov= (x3_ring_need calls that read nothing: the ring
covered), x3_esk= (ring slots held as empty without a read) and
x3_gclean= (1: the clean-genesis token was minted; "When the reads are
skipped"), then x3_gexp= (1: the expired-genesis token was minted; the XP
line gives it too), x3_gxc= (epochs that held every slot written since
genesis), x3_gxp= (the slots they held, two reads each in x3_rfill_n) and
x3_gxn= (candidates whose seen reads were skipped; "The expired-genesis
token").

x3_why's reasons (xe_x3.tl's list): 1 TL_XE=3 off for the block (the fork,
a zone, TL_PAR workers), 2 no hot segment (no cache, or no candidate); the
record: 60 its raw length, 61 not a 0x76 transaction, 62 the walk refused
it, 63 not the hot shape (a fee token other than pathUSD, a fee payer, an
access or authorization list, a protocol or 2D nonce, a virtual recipient,
...), 64 neither transfer nor transferWithMemo, 65 its signature, 66 no
sender, 67 the account index or token ids full; 70 the fee token's side
unread, 71 a cell the state did not answer, 72 a stored fee token
preference; the kernel (xe_nb.tl xe_kwhy's codes): 51 a revert, 52-57
invalid (price, gas, time, fee, replay, the ring full; 56 also a replay
x3_ring_need refused before the kernel), 100 + an XE_SLOW
case (106-109 the fee part, 110-115 the call's configs and flags, 116-118
TIP-1060 credits and overflow, 119 gas); 80 after a gas cut (back to the
queue); 90 after the segment ended (TL_XE3_ARRIVAL=1).

## A follower's import through xe (TL_XE_VERIFY, on by default)

Status: built, Nov 30 2026. Code: src-tl/xe/xe_x3v.tl (prefix x3v_), its seams
in node/voter.tl vt_apply (xe_vfy_begin before the block's imp_execute,
xe_vfy_end after it; src-tl/xe/xe_none.tl's stubs elsewhere), node/import.tl
(imp_execute1's plain verify branch, xok 2, and its loop's first position,
xe_hot_skip) and xe_x3.tl (a record by ref through x3_srec and x3_sraw, the
block's facts through x3_blk_at, xe_hot_put's verify case). On by default
with TL_XE=3 in a STATE_FILES=xe build since Dec 1 2026 (the netbench A/B at
0561d0e76, docs/engine/netbench_stages.md: 41,060 against 35,680 landed
tx/s, +15.1%); TL_XE_VERIFY=0 keeps the generic import, 2 also prints an XVB line a
block with its phases' us. TL_XE=4 keeps the generic import (its sealer
process builds the leader's receipts only). Test: tests/xe/multi.sh VERIFY=1
(the default) and NEG=1 (scripts/test.sh GROUP=xe: xe_multi_verify,
xe_multi_neg); VERIFY=0, the generic import with the cache following the peers'
blocks (xe_multi).

Without it, a validator of several verifies another leader's block through
the generic import (~30k tx/s measured on the bench box at 2,500 MHz), and
the leader's cache is dropped at its next proposal, whose parent is that
block. With it, vt_apply's import of a block (a peer's verification, a
finalization's commit, the catch-up and the block store's replay):

1. **The hot prefix** (xe_vfy_begin, after the body check and the senders'
   hints): the block's leading run of 0x76 transactions (at most PR_MAXTX)
   is copied into records of its own (a ref is the block position, never the
   pipeline's slab), each sender the import's hint when it has one (the
   mempool's, the sender cache's, a recovery worker's: senders recovered at
   gossip are not recovered again). Then x3_hot's steps in arrival order: the
   records completed (x3_prep: walk, the senders still missing in one batched
   recovery, replay hashes and seen keys, indexes and columns), the cold cells
   filled, the ring and seen entries read (a live replay hash refuses its
   candidate), and the kernel over the candidates in block order until the
   first it does not run to a plain success (XE_SLOW, invalid, a revert taken
   back, a gas limit past the block's gas left). The block's facts are its
   header's (timestamp, base fee, gas limit, beneficiary), which the header
   checks compared with the parent already. The senders x3_prep recovered
   become hints, so the import's sender loop recovers none of them again.
2. **The import** (imp_execute1's plain verify branch: no TL_PAR workers,
   staged receipts or per-transaction write-back) asks xe_hot_put after
   exec_block_begin, as on the leader: the segment's writes, its receipts at
   0 .. h - 1, gas and lanes. Its loop starts at position h and runs the rest
   generically, so a transaction the kernel refused is the generic path's,
   with its code. The gas used, receipts root, bloom and state root are
   compared with the header's as for any block: a block whose header does
   not match is refused with the generic path's code (E_STATE_ROOT for a
   wrong balance). Any other branch writes nothing and runs every
   transaction (the cache dropped).
3. **The cache follows the block** (xe_vfy_end): imported, the cache catches
   up with what the rest of the block wrote (x3_after1: the ring slots from
   the kernel's pointer to the node's, then each cached cell the journal
   shows written after the segment, x3_inv) and reflects the block (x3_tag
   its digest): the next proposal on it, or the next peer block on it, finds
   a warm cache. Refused: the cache is unkept (dropped at its next use) and
   the node prints "XV <number> refused code=<import code> hot=<h>
   n=<transactions>".

The cache is used when it reflects the block's parent; otherwise it is
dropped first when the block has candidates (as a proposal on another parent
drops it). A block with no candidate on a cache that reflects its parent
arms an empty segment, so the cache still follows it. The blocks xe's own
proposal imports (its ancestors, a round's re-execution, a seal verified as a
peer's) take the generic import (xe_pipe.tl xpp_busy). The XP line adds
xv_blk= (blocks whose leading segment ran on the kernel), xv_hot=, xv_gen=,
xv_keep= (blocks the cache followed), xv_drop=, xv_bad= (refused after a
segment ran), xv_fall= (blocks the import's branch kept off it) and xv_us=.

**Checks.** tests/xe/multi.sh VERIFY=1: four STATE_FILES=xe validators with
TL_XE=3 TL_XE_MULTI=1 (the verify on by default): the same digest at every height, the
same chain over the four RPCs, the receipts of the biggest block the same
JSON over the four, the full validator importing the chain with every root
checked, and on every validator peer blocks through the kernel (Hand run:
24 to 29 blocks, 4,066 to 5,624 hot transactions each) with the cache kept
across them: the proposals' x3_drop fell from 8, 14, 8 and 8 (TL_XE_MULTI
alone) to 1, 0, 0 and 0, and their fills to 0 on warm proposals. NEG=1 runs
one validator with TL_XE_CANARY=1 (its first hot block's recipient one
higher, so a wrong state root): the other three refuse it through the verify
path (XV code 27 after a 55-transaction hot segment, their X line), and the
chain checks hold without it.

**Local measurements** (the shared 5-vCPU Hand, direction only: the offline
builder's chain, XE_PIPE=1 XE=3 TXG=1, 16,000 accounts x 4, FEED=16000: blocks
of 32,000, 16,000 and 16,000 hot transfers, imported from genesis by
node/val_glue.tl's catch-up, "node: vx" lines; scripts/node-build/bench.sh
CHECK=1 with VBIN and VENV, three interleaved reps):

| senders | full validator (TL_PAR=0) | xe, generic (TL_XE=3) | xe verify (TL_XE=3 TL_XE_VERIFY=1) |
|---|---|---|---|
| from the mempool (PREWARM=1: U 2, the pool's senders recovered first) | 13.2 - 13.9 us/tx (72k - 76k tx/s) | 13.0 - 13.6 us/tx (74k - 77k) | 7.2 - 8.1 us/tx (124k - 138k) |
| recovered in the import (U 1) | 19.1 - 20.2 us/tx | 20.2 - 20.7 us/tx | 13.1 - 13.7 us/tx |

(TL_FULL_R3=1 in both xe columns.) A warm 16,000-transaction block in the
first row: 94 to 108 ms through xe against about 200 ms generic; its XVB line
(TL_XE_VERIFY=2): records 1.1 ms, completion 10 ms (walk and two keccaks a
transaction), warm fills 1.3 ms, ring and seen reads 10 ms (each candidate's
seen entry: a peer's transactions were never in this cache), kernel and keys
4 ms; the stages (TL_STAGES=1) put the execution with the segment's writes at
75 ms of 64,000 (494 generic), the block end at 0 (136) and the state root at
120 ms (159). The first block pays its cold fills (40,000 cells, 40 ms).

**On the bench box**: scripts/engine/xe_verify_box.sh replays one xe_box.sh
load's block store into the xe bundle with TL_XE_VERIFY=2, into the same
bundle generic and into the full bundle, N=3 each, interleaved, and prints
each arm's import tx/s (the catch-up's stage sums) beside the leader's (the
load's tps and its XP lines' execution rate). Nov 30 2026, this code on
192a5013: one m4-metal-large in FRA (EPYC 9254), cores 0-7 at 4,059-4,060
MHz before, between and after. The leader, at X-M4's settings (150k
offered; docs/REAL_STATE.md), included 106,729 tx/s: 335 blocks, 6,691,065
transactions, its chain all_ok in xe_box.sh verify. Its senders are
recovered in the import (U 1):

| arm | import tx/s (3 replays) | median | all_ok |
|---|---|---|---|
| xe verify (TL_XE=3 TL_XE_VERIFY=2) | 58,965 / 59,176 / 59,187 | **59,176** | 3/3 |
| xe, generic (TL_XE=3) | 44,117 / 44,208 / 44,223 | 44,208 | 3/3 |
| full validator (its defaults) | 41,097 / 41,271 / 41,582 | 41,271 | 3/3 |

The verify path ran 6,684,323 of the 6,691,065 transactions on the kernel
and the execution stage fell from 36.7 s (generic) to 2.9 s, so the
follower verifies at 1.34x the generic import but 0.55x the leader's rate.
What is left is the senders (58 to 59 s in both xe arms, recovered on one
core: x3_prep's batched recovery is 53 s of xe verify's 113 s; 0.4 s in the
full validator, whose TL_PAR workers recover them) and the state root (35 s
in xe verify).

**Senders off the verify thread** (Nov 30 2026, node/voter.tl and
node/val_glue.tl, every validator, not only xe's). The sender workers
(vt_vs_start, TL_VSW, default half the CPUs) used to take a peer block's
transactions only when the pool was live, and kept one block's jobs, so a
replayed block (no pool) and a block arriving before its parent imported
(the next height while this one verifies) left their senders to the
verify thread: x3_prep's batched recovery, one core. Now:

- vt_vs_block posts every transaction of a block when no live pool knows
  any (a catch-up's replay, a validator not fed yet), and keeps VT_VSB (4)
  blocks' jobs in banks, so a block that arrives ahead of its parent no
  longer takes the parent's jobs.
- With no pool, vt_mp_hints takes them through vt_vs_hints: the jobs the
  workers finished from the block's near end, this thread recovering
  batches from the far end until the two meet (vt_rw_help's shape). A job
  that failed is left to execution, which recovers it and reports the
  failure in order, as before.
- vg_store_replay starts the sender workers before replaying a store, and
  keeps block h + 1 (vg_sr_ahead: read and vt_node_block, as an early
  arrival) before importing block h, so its senders are recovered while h
  executes.
- The input catch-up (R lines on stdin, the frozen checker's and an
  offline follower's import) starts them at its first block too (TL_CUVS,
  default on; TL_CUVS=0 off). It reads no block ahead, so each block's jobs
  are posted at its arrival and recovered by the workers while this thread
  takes the list's far end. Dec 8 2026, c7i.metal-48xl (192 vCPU), the 1M
  chain (49 blocks of 20k transfers), val built FULL_R3=1 with TL_XE=3
  TL_XE_VERIFY=1 TL_PAR=0, N=3 interleaved: verify 10.66 / 10.70 / 10.76
  us/tx off, 4.99 / 5.01 / 5.56 on (mp_hints 0 -> 1,000,000). The par
  verifier (TL_PAR=16 default, no xe verify) goes 9.98 -> 8.70 (N=1).

The senders reach x3v_load as hints, so x3_prep recovers none of them.

**On the bench box** (Nov 30 2026, one m4-metal-large in FRA, EPYC 9254,
cores 0-7 at 4,060 MHz gated): one xe_box.sh load with this change (built
at a54a745b, the same tree as 3f9b65b2 before its rebase onto ee242622;
TL_XE=3 TL_FULL_R3=1 TL_XE_SRC=1, 150k offered): the leader included 135,040 tx/s, 403 blocks, 8,427,552
transactions, Rust tempo 1.19.0 replaying all 403 blocks with every check
passing (rust_import_ok=1) and the full validator all_ok. Its block store
replayed by xe_verify_box.sh into the bundle before (6812397c) and after,
N=3 each, interleaved, every replay all_ok:

| arm | before: import tx/s | after: import tx/s | median gain |
|---|---|---|---|
| xe_vfy (TL_XE_VERIFY=2, own trie roots) | 59,475 / 60,818 / 59,753 (**59,753**) | 99,087 / 101,820 / 102,977 (**101,820**) | +70% |
| xe_vfy_r3 (the same with TL_FULL_R3=1) | 84,302 / 82,228 / 83,250 (**83,250**) | 195,267 / 194,187 / 186,851 (**194,187**) | +133% |

xe_vfy_r3's roots are r3's, as the leader's were, so its all_ok is not an
independent check (the xe_vfy rows and Rust's replay are). The catch-up's
stages (TL_STAGES=1, us a transaction over the 8,427,552, one replay each):

| stage | xe_vfy before | xe_vfy after | xe_vfy_r3 before | xe_vfy_r3 after |
|---|---|---|---|---|
| between blocks (st_io: store read, commit, the next block kept) | 1.46 | 1.59 | 1.43 | 1.61 |
| decode (the block posted ahead is decoded again) | 0 | 0.32 | 0 | 0.32 |
| body checks | 0.33 | 0.33 | 0.33 | 0.33 |
| senders and xe_vfy_begin (st_snd) | 8.88 | 1.47 | 8.71 | 1.45 |
| execution (st_exec) | 0.39 | 0.40 | 0.50 | 0.50 |
| receipts root | 0.58 | 0.59 | 0.62 | 0.63 |
| state root | 5.17 | 5.38 | 0.27 | 0.28 |
| total | 16.8 | 10.1 | 11.9 | 5.1 |

Within st_snd after: x3_prep 0.49 (was 7.88), kernel and keys 0.27, ring
and seen reads 0.23, cold fills 0.05, the rest the hints (taking the
workers' jobs and this thread's share of the far end). With r3 roots the
follower now imports faster than the leader includes (194k vs 135k).

**One decode a replayed block** (Dec 1 2026, node/voter.tl vt_node_block_ahead,
node/val_glue.tl vg_store_replay). The block a replay posts ahead (h + 1, kept
while h imports) was decoded whole into pool slot 0 only to find and hash its
transactions, and h's import then decoded h again, so every block was decoded
twice and its transactions hashed twice (mempool.tl mp_txh: mp_hx holds one
block's hashes, by then the next block's). Now:

- vt_node_block_ahead decodes the block's header alone (vt_decode_hdr: its
  number, time and parent, and the digest, the keccak of its bytes) and finds
  its transactions by their RLP headers; each one is hashed (keccak256_many,
  256 at a time) into its bank of vt_vs_hx and posted to the sender workers.
  Its import decodes it once (vt_apply). Without the workers, with a live pool
  or a list that does not scan, it is vt_node_block's.
- Each bank keeps its block's transaction hashes (vt_vs_hk), vt_vs_block's
  too, and vt_vs_hints and vt_mp_hints take them (vt_vs_hx_use, mempool.tl
  mp_hx_set) instead of hashing the block again.
- vg_store_replay imports block h + 1 from the buffer vg_sr_ahead read it
  into (two buffers, swapped) instead of reading and checking its record
  again (bs_read: a pread and the record's FNV).
- vt_node_verify's already-executed path (a block this validator built or
  verified, with vt_ctx_on) reads only the header's consensus context, so it
  decodes the header alone too (vt_decode_hdr, vt_ctx_ok_at; vt_n_ctxdec
  counts them): it runs once for each of a leader's own proposals, which
  decoded the whole block (about 6 ms for a 20,000-transaction block at
  0.32 us a transaction).

On the bench box (Dec 1 2026, one m4-metal-large in AMS, EPYC 9254, cores 0-7
at 4,051 MHz gated): one xe_box.sh load with this change (TL_XE=3
TL_FULL_R3=1 TL_XE_SRC=1, 150k offered): the leader included 132,098 tx/s,
396 blocks, 8,245,181 transactions, Rust tempo 1.19.0 replaying all 396 with
every check passing. Its store replayed by xe_verify_box.sh (ARMS=xe_vfy_r3,
N=1 a call) into the bundle before (main at 2c725b53) and after, interleaved,
every replay all_ok:

| arm | before: import tx/s | after: import tx/s | median gain |
|---|---|---|---|
| xe_vfy_r3 | 203,268 / 205,718 / 205,303 (**205,303**) | 225,901 / 223,810 / 235,590 (**225,901**) | +10% |

The stages (us a transaction over the 8,245,181, mean of the three):

| stage | before | after |
|---|---|---|
| between blocks (st_io) | 1.33 | 1.00 |
| decode (the import's own, the only one) | 0.31 | 0.31 |
| senders and xe_vfy_begin (st_snd) | 1.48 | 1.32 |
| execution | 0.54 | 0.51 |
| receipts root | 0.61 | 0.61 |
| state root | 0.29 | 0.31 |
| total | 4.88 | 4.38 |

The same A/B on the tree before 1c874da2 (which made a peer block's arrival
decode lazy under xe's verify, so the block posted ahead was decoded whole
there), at 210c45a7 on an FRA box with its own load (393 blocks, 8,239,661
transactions, Rust 1.19.0 all_ok): 198,450 to 232,574 tx/s (+17%), the
between-blocks stage 1.60 to 0.99 us a transaction.

**The follower's receipts root by the ordered trie** (Dec 1 2026,
node/import.tl imp_execute's verify branch). A verified block's receipts
root was mpt's trie_root over the open trie (a sort of the keys, a walk,
every leaf encoded again); the build has taken it with xe_rroot since
b4ee0d49 (xe_seal.tl's ordered trie over the same entries, keys rlp(0..n-1)).
The verify branch now takes it the same way, mpt's trie_root still for
anything else (one entry, keys not from 0, no xe). state_root_pre runs first
as before, so r3's workers root the state meanwhile.

Same box, same load (the leader, built from the commits before this one, included 126,478 tx/s, 406
blocks, 7,866,684 transactions, Rust tempo 1.19.0 replaying all 406 with
every check passing), its store replayed by xe_verify_box.sh (ARMS=xe_vfy_r3,
N=1 a call) into the bundle before and after, interleaved, every replay
all_ok:

| arm | before: import tx/s | after: import tx/s | median gain |
|---|---|---|---|
| xe_vfy_r3 | 233,121 / 230,660 / 233,190 (**233,121**) | 237,241 / 239,984 / 244,763 (**239,984**) | +2.9% |

The receipts root went from 0.61 to 0.36 us a transaction (st_rroot 4,755 /
4,834 / 4,767 ms to 2,811 / 2,803 / 2,788 ms); about half of that comes back
as the wait for r3's state root (st_sroot 2,553-2,793 ms to 3,534-3,884 ms),
which the receipts root used to hide. What is left is the leaves' keccak and
that wait, which only overlapping the next block removes.


Local check (dev run on the shared Hand, direction only): tests/xe/multi.sh
GOSSIP=1's store replayed (34,000 transactions, 249 blocks, same tip
digest), x3_prep's time 389 ms -> 38 ms and the catch-up's mp_hints 0 ->
34,000. tests/xe/multi.sh takes VAL_U=1 to give each validator a "U 1" line
(the vx line a block, with its stages under TL_STAGES=1).

**Not done.** With xe's intake (TL_XE_SRC=1) the consensus process's
mempool does not hold the transactions, so their senders come from the
recovery workers' jobs or x3_prep's batched recovery, not from admission's
records (no lookup by hash there yet). The import still hashes every 0x76
transaction's replay hash for exec (hd_ftk_block) while x3_prep hashes the
prefix's again. A block whose hot transactions are not its leading run (the
old path's order) runs only its leading run on the kernel.

## Hot transactions gossiped (TL_XE_GOSSIP=1)

Status: built, Nov 30 2026, off by default. With xe's intake (TL_XE_SRC=1)
a hot transaction a validator's RPC admitted stayed in that validator's
admission pool, so with TL_XE_MULTI=1 it waited until that validator led.
With TL_XE_GOSSIP=1, src-tl/xe/xe_src_adm.tl xsa_pump sends each hot record
admission admitted (flags hot, sender, admitted; transfer or
transferWithMemo) to the gossip peers as it reaches the leader's queue: its
raw bytes and the sender its front worker recovered, in node/val_glue.tl's
version 2 batch (node_gossip_tx), which a peer admits with that sender
while its own recovery job runs. A peer pools it from its mempool as a
general record (xe_in.tl xin_mfeed), whose walk finds it hot (x3_prep).
Once a finalized block holds it, the sender's admitted copy is freed when
the selection meets it (xe_src.tl xe_src_gone: mp_was_included), not
proposed again. Records admission refused and the general tier are not
gossiped from here, and a peer's copy never reaches its admission, so
nothing echoes.

Test: tests/xe/multi.sh GOSSIP=1 VERIFY=1 (scripts/test.sh xe_multi_gossip):
every validator with TL_XE_SRC=1 TL_XE_GOSSIP=1 and admission in the
consensus process (TL_XE_ADM_PROC=0), the hot transfers (6,400) sent to
slot 2's RPC only: all admitted and included, and every validator led blocks
with hot transactions (Hand run: 1,710, 2,133, 750 and 1,807 hot), the
chain, receipts and full-node import checks as before. GOSSIP=0 sends them
the same way without TL_XE_GOSSIP: only slot 2 proposes them.

**Not done.** With admission in its own process (TL_XE_ADM_PROC=1, the
default since 29a20b37) a validator's consensus process cannot index an
address its own admission never saw (xe_idx.tl xi_get_ax: the account
index has one writer, admission's process), so peers include the gossiped
transfers on the generic path (x3_why 67), and TL_XE_VERIFY runs a peer
block's transfers between such accounts generically too. Feeding gossiped
records to the peer's admission (a ring from the consensus process to
admission, as the front workers' staging) or a second index writer would
lift it.

## The state root off the leader (deferred root): the store's half built

What still waits on r3 is the leader itself: xg_propose executes a block and seals it in one call, and the seal
needs the block's state root (the header holds it, the digest covers the header, and the candidate, the overlay,
the kept receipts and the finalization keep are all keyed by the digest). Streaming earlier and more workers
shorten the wait (docs/REAL_STATE.md "the root wait"); taking it off the leader needs the pipelined propose's shape
(node/pipe.tl, docs/ARCHITECTURE.md "Pipelined propose"): block N + 1 executes on N's provisional post-state while
r3 roots N, and N is sealed and returned once its root arrives. No consensus change for a lone validator, which is
the only one xe's pipeline proposes for; what it takes:

- Store (built): store/state_r3.tl's sr3_post (the root's stream and r3_close(N), no wait; a ticket) and
  sr3_take(ticket, out32) (r3_root(N)), with every other root (state_root, sr3_mm_cur's catch-up for proofs and
  images, sr3_cap's restart, loads) reading a posted one first, and a dropped block's posted root read and discarded
  or left (a rewind only marks records dirty, so r3 needs no undo); its API note heads the file, docs/engine/r3.md
  "Deferred root" has the rest. Not yet: over it the pipeline's store interface (pp_st_defer, pp_st_ready,
  pp_st_attach, pp_st_drop) for the in-memory node with r3, whose only implementation today is the test fake
  node/pipe_st_full.tl (it roots at once).
- xe_pipe.tl: xg_propose split as pp_propose is: the pending block parked as posted; a call executes the next
  block on its provisional digest (x3_hot's parent, x3_sealed and xe_fin_keep keyed by it, then renamed with the
  candidate slot and the overlay, pp_st_rename), attaches the pending root, seals with this call's view and extra
  data, rewrites the next block's EIP-2935 history slot to the real digest and executes it again when it read the
  parent's hash (tp_bh_guard; the hot segment never does), then posts the next root.
- Glue: xe_glue.tl and node/pipe_glue.tl both take val_glue_prop.tl's place, so one glue carrying the cadence
  (ppg_cadence), the candidate journal kept before a proposal returns (pipe_cand.tl ppc_keep) and the extra-data
  rule (pp_xok).
- Checks: xe twins of tests/node/pipe (chains byte-identical with and without, BH=1/2 re-executions, decoys,
  refused deferrals) and tests/node/pipe_devnet on a STATE_FILES=xe bundle.

Returning N after N + 1's execution moves a block's latency from its own root wait to the next block's execution;
the leader's busy time loses the wait.

## Running it

- Offline: `XE_PIPE=1 XE=3 scripts/node-build/bench.sh` (the builder nb-xe-xepipe with
  TL_XE=3; CHECK=1 imports the chain with the full validator).
- Node: a STATE_FILES=xe validator (scripts/node-devnet/build-validator.sh
  with STATE_FILES=xe, or `STATE_FILES=xe sh scripts/harness/pack.sh`) run with
  TL_XE=3 in its environment; a lone validator (vd_n <= 1) proposes through
  xe's pipeline and prints x3_* on each XP line. TL_PAR set explicitly turns
  it off (its workers would read the state before the hot segment's writes).
- Forks: T12 to T15 outside zones (X-M1's gate in xe_block_begin; from T14
  an account with a configuration commitment is the generic path's, as
  xe_acc); other forks run every transaction through the seam. A fork
  change between proposals drops the cache.

## Checks

tests/node/xe_x3/run.sh builds each input three ways on the offline builder:
TL_XE unset, TL_XE=3 TL_XE3_ARRIVAL=1 (its chain byte for byte TL_XE
unset's: the B and R lines, a block hash covering its state, receipts and
transactions roots, bloom and gas) and TL_XE=3 (hot first: the full
validator imports its chain, "RESULT check all_ok=1", and where every
transaction runs hot it equals TL_XE unset's too):

| input | what | TL_XE=3 x3_hot / x3_gen | arrival order | also |
|---|---|---|---|---|
| txg | TXG=1 | 1,600 / 0 | the same | |
| mix | MIX "1 1 1 1 30 1" (EIP-1559, protocol and 2D nonces, fresh accounts, expiring with the fee token left to the call's, fee-token payers, interleaved in arrival order), failed ones retried | 1,556 / 220 | 280 / 1,496 | x3_fill 1,800 (808 in arrival order), x3_inv 380, why 61:64, 63:228 |
| memo | TXG=1, every call transferWithMemo | 1,600 / 0 | the same | |
| decoy | TXG=1, NB_DECOY=3 | 2,050 / 0 | the same | x3_drop 3 |
| cut | TXG=1, block gas limit 2,000,000 | 1,600 / 0 | the same | x3_cut 45, why 80:3,181 |
| t15 | TXG=1, 55% transferWithMemo, T14 and T15 from genesis | 1,600 / 0 | the same | chains only (*) |
| t15mix | mix on that genesis | 1,556 / 220 | 280 / 1,496 | chains only (*) |
| noacct | TXG=1, holders with no account record | 1,600 / 0 | the same | |
| cap | mix with TL_XE_ACCTS=1024 | 1,556 / 220 | chains identical | |
| evt, evf | TXG=1 on a ring that has come round (TL_NB_RING=7000; evf with a live slot) | 1,800 / 0 | the same | why 54:18,600; x3_rfill_n 26,855 |
| evm | the mix on such a ring | 772 / 3,692 | | |
| rpl | evt with NB_DECOY=3 and replays (bench.sh REPLAY "40 900": every 40th transaction again 900 lines later, v byte 27/28 as 0/1: another transaction hash, the same replay hash) | 2,378 / 0 | the same | x3_drop 36, why 56:22 (replays refused), 54:19,223 |
| gcl | rpl on val_full's genesis (no NonceManager storage: the token) | 2,378 / 0 | the same | x3_gclean 1, x3_cov 3, x3_esk 7,335, why 56:22, x3_rfill_n 21,173 (rpl 37,711) |
| gsn | txg on val_full's genesis plus a live seen entry (2^40) for block 4's last hot transaction (TL_NB_SEENK=4), a hash no slot holds | 1,599 / 0 | the same | x3_gclean 0, why 56:3 (the genesis entry's replay refused) |

On every input the ring and seen fills read at most three values a
candidate (x3_rfill_n at most 3 x (x3_hot + x3_why's counts) + 2 x
x3_ring): no fill of the whole ring. On every genesis with no NonceManager
storage the token is minted and the first epoch reads nothing (x3_cov >
0; txg: x3_rfill_n 0, x3_esk 1,600); on TL_NB_RING's rings and gsn's
genesis it is not. TL_XE=4 is covered only with the token too: before, on
gsn x4_covered took the loaded ring as exact and its chain differed from
TL_XE=3's (the genesis entry's replay ran hot).

(*) The full validator refuses the builder's block 1 on the T15 genesis
with TL_XE unset too (tests/node/xe_m1 says the same), so there the chains
are the check. Canaries on mix, in both orders: TL_XE3_CANARY=1 skips the
refresh, TL_XE_CANARY=1 adds 1 to a balance the kernel writes; on rpl, in
both orders, TL_XE3_CANARY=2 skips the candidates' seen entries (c), so a
replay whose hash the cache never saw runs hot (on gcl too: after a drop);
on gsn, in both orders, TL_XE3_CANARY=3 mints the token without its
check, so the genesis entry's replay runs hot; each changes the chain.
Not covered: a revert in the hot segment (no input reverts; x3_rev counts
them). A transaction can repeat a replay hash only with the same
valid_before (the hash covers it), so a hash repeated after its expiry is
the ring's own (evt's hashes in two slots), not a later transaction.

The mix found the journal epoch (step 4): without the new epoch, exec's
batched write-back of a balance the hot segment had written in the same
epoch left no journal entry, the stale cell went into a later block, and
the validator refused it (E_STATE_ROOT).

## Measurements

The expired-genesis skip ("The expired-genesis token"; the Hand, a lone
xe validator, TL_XE=3 TL_XE_SRC=1 TL_XE_FULL=1, on tests/node/pipe_devnet's
genesis and dump plus a 20,000-slot expired ring from
tests/node/state_disk3/nonce_dump.py, tests/xe/big_send.sh with
N_BIG=12000: 500 warm-up transfers, then a block of 12,000; main aa6f9e12
against this change, three runs each, the first under load from other
tests): the 12,000-transaction block's x3_rfill_n 36,000 -> 13,003 in
every run (12,000 ring slots, 1,000 for the 500 warm-up slots held, three
wrap checks), with or without a drop before it; x3_rfill_us 29,340 /
9,857 / 8,887 -> 11,377 / 3,170 / 3,880; x3_emit_ns 5,716 / 1,525 / 1,556
-> 4,518 / 1,595 / 1,695 (the evicted entries' zero writes look their
records up when no read left a handle). The offline builder's evt input
(tests/node/xe_x3): 26,855 -> 1,953 reads, rpl's (36 drops, most epochs
not held by the cost rule) 37,711 -> 36,300.

The clean-genesis skip ("When the reads are skipped"; the Hand, the offline
builder XE_PIPE=1 on TL_XE=3, TXG=1 on val_full's genesis, 80,000
transactions of 20,000 accounts x 4, FEED=0, BMS=500: three blocks of up
to 32,516; three interleaved runs of main 44364cf0 and this change on the
same input): every slot the blocks reach is empty and the ring covered, so
x3_ring_need reads nothing.

| | main | the skip |
|---|---|---|
| node reads by the ring fill (x3_rfill_n) | 160,000 (each slot, each candidate's seen entry) | 0 (x3_cov 3, x3_esk 80,000) |
| x3_rfill_us | 47,726 / 48,905 / 59,698 (0.60-0.75 us a transaction) | 6,776 / 3,389 / 3,260 (0.04-0.08 us) |
| x3_k_ns (kernel and keys) | 341 / 366 / 372 | 392 / 404 / 396 (x3_keys hashes the slot keys x3_ring_need no longer does) |

Once every slot is held in an epoch main reads only (c), one value a
candidate, which the skip leaves out too; not measured (it takes 3,000,000
transactions in one epoch). After a drop (gcl, rpl's input on a clean
genesis) the reads fall from rpl's 37,711 to 21,173: the slots past the
pointer are held without a read, (b) and (c) stay.

The token from the sealed genesis (the Hand, the offline builder XE_PIPE=1
on TL_XE=3, TXG=1 on val_full's genesis, 160,000 transactions of 40,000
accounts x 4, FEED=20000, BMS=500: 7 blocks of up to 32,264; the first k
proposals with x3 off, TL_XE3_COLD=k, so they write the ring before the
cache's first epoch; three runs each of the state-only check and this one
on the same input): (a) is skipped from the pointer on, (c) stays.

| | k | state-only check | the sealed genesis |
|---|---|---|---|
| x3_gclean | 1, 2 | 0 | 1 |
| x3_rfill_n (hot transactions) | 1 (127,736) | 255,472 | 127,736 (x3_esk 127,736) |
| x3_rfill_us | 1 | 68,717 / 157,584 / 70,286 | 47,628 / 44,663 / 46,142 |
| x3_rfill_n (hot transactions) | 2 (100,000) | 200,000 | 100,000 (x3_esk 100,000) |
| x3_rfill_us | 2 | 54,626 / 51,622 / 55,197 | 32,223 / 29,278 / 29,150 |

The on-demand ring fill (the Hand, the offline builder XE_PIPE=1 XE=3 on
evt's ring: TL_NB_RING=7000, 2,000 accounts x 4, TXG=1, BMS=2000; before
is main 88e2ab23's fill of the whole wrapped ring):

| | blocks of 150 (FEED=1500) | blocks of 4,000 (FEED=0) |
|---|---|---|
| x3_rfill_us, before / after | 626,586 / 12,392 | 673,295 / 11,991 |
| node reads by the ring fill | ~3,007,000 (every slot, each live hash's seen) / 26,855 (1.3 a candidate) | ~3,007,000 / 22,455 (2.8 a hot transaction) |
| first block's exec_us | 631,072 / 4,158 | 739,656 / 68,234 |
| exec_tx_s | 2,419 / 13,264 | 10,022 / 63,936 |
| x3_once_us | 626,586 / 0 | 673,295 / 0 |

Shared 5-vCPU Hand (direction only for time), the offline builder (XE_PIPE=1)
over two inputs, two interleaved rounds of the four modes (TL_XE unset,
TL_XE=1, TL_XE=3 TL_XE3_ARRIVAL=1, TL_XE=3), the builder's exec_tx_s:

| input | unset | TL_XE=1 | TL_XE=3 arrival | TL_XE=3 |
|---|---|---|---|---|
| txgen-like: 48,000 TXG transfers, 55% transferWithMemo, 4,000 senders holding only storage (TL_NB_NOACCT), FEED=4000 | 11,792 - 13,137 | 15,978 - 16,495 | 51,419 - 51,464 | 48,546 - 48,562 |
| load-like mix: MIX "1 1 1 1 30 1", 2,000 accounts x 8, FEED=4000 (5 blocks, 15,628 included, 1,116 struck and retried) | 6,688 - 6,702 | 7,343 - 7,546 | 13,994 - 14,845 | 20,118 - 21,722 |

On the mix TL_XE=3 runs 13,708 of 15,628 hot (arrival order: 68) with
6,000 fills (0.44 a hot transaction) and 2,784 values refreshed after the
general segments; x3_why=61:492,63:2544 (the EIP-1559 transfers, and the
0x76 ones on protocol or 2D nonces). Per hot transaction: records 14.6 us
(sender recovery: the bench's v0 records carry no sender, which the node's
sender cache gives), kernel with keys 1.0-2.3 us, emit 6.7-8.6 us. On the
txgen-like input every transaction runs hot either way (x3_why=-), 10,000
fills for 48,000 (one per account and token).

Before the reorder and the refresh, ADMIT's node run (load.sh 150k, the bench
box, main 7994e09) ran 9% hot (x3_hot 172,824 of 1,867,315: the hot
segment ended at a block's first refused transaction) with 15 fills a hot
transaction (each general transaction's writes dropped its accounts' cells).
