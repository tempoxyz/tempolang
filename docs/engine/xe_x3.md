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
   for their hashes' cells, prefetched as each slot is read.)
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
not done.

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
root_us).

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

## The state root off the leader (deferred root): TL_XE_DEFER=1

Status: built for TL_XE=3 and TL_XE=4 (the sealer process, docs/engine/xe_shard_exec.md: the roots stage's first
form), off by default (TL_XE_DEFER=1 turns it on); the store's half is
store/state_r3.tl's sr3_post / sr3_take (docs/engine/r3.md "Deferred root"). Code: src-tl/xe/xe_dfr.tl
(prefix xdf_), its seams in src-tl/xe/xe_pipe.tl (xg_propose split into xpp_start, xpp_head: selection and
execution, and xpp_tail: seal, finalization keep and the estimate; xe_seal_block's provisional mode, xpp_prov;
xe_exec_run leaves a block ahead with nothing selected unexecuted; xe_sel_take's xpp_l_full), node/import.tl
(imp_b_xdr: bit 1 a build with no state root, bit 2 a provisional parent), node/pipe_st_r3.tl (node/pipe.tl's
store interface, pp_st_*, over store/state_r3.tl's sr3_post / sr3_take, with node/pipe_st_sf.tl's overlay rename:
both linked into STATE_FILES=xe builds over the in-memory state by node/sources.sh), xe_nst.tl / xe_nst_d3.tl
(xn_dfr_ok: over disk3 the pipeline stays sequential) and xe_glue.tl (cadence, extra data, the XP line). Test:
tests/node/xe_dfr/run.sh (scripts/test.sh, groups xe and val_full).

xg_propose executed a block and sealed it in one call, and the seal needs the block's state root (the header holds
it, the digest covers the header, and the candidate, the overlay, the kept receipts and the finalization keep are
keyed by the digest). With TL_XE_DEFER=1 it has node/pipe.tl's shape: a call with block N pending (executed in the
call before, its root posted to r3, sealed provisionally: zero state root, its own digest d'_N, a verified
candidate and overlay d'_N, its receipts kept, its refs in the finalization keep, x3's cache tagged d'_N)

1. selects and executes N + 1 on d'_N (xpp_head with imp_b_xdr 3: no state root at its end, the parent's root not
   checked, the BLOCKHASH ring's cell for N emptied and a read of N's hash, BLOCKHASH or the EIP-2935 history
   contract, failing the build as under imp_b_defer; the hot segment never reads it), its timestamp the next one
   after N's (max(now, N's + 1), or N's plus TL_XE_DEFER_TS ms for the builder's comparisons);
2. takes N's root (pp_st_attach: sr3_take, the wait that is left), writes N's header with it and this call's
   consensus context and extra data (xpp_block from N's kept refs and parent record), and renames d'_N to d_N in
   the candidate slot (its bytes become the real block's), the overlay (pp_st_rename), the kept receipts and the
   finalization keep, keeps N's parent record (vt_ad_built) and its hashes for its finalization (xe_seal_keep),
   and puts d_N in the BLOCKHASH ring;
3. rewrites N + 1's EIP-2935 slot of its parent from d'_N to d_N (xe_nst.tl's slot read and write), posts N + 1's
   root (pp_st_defer: sr3_post, no wait) and seals it provisionally on d_N: the pending block for the next call;
   when its first execution read N's hash it is executed again on d_N first (xdf_again);
4. returns d_N, its bytes in xpp_buf, the state back at the tip.

With no block pending, or one on another parent (a decoy, a nullified view: dropped first, its refs back to the
queue before the finalization poll requeues the dead block's, so they keep their order), the call builds N at once
(imp_b_xdr 1), posts its root, seals it provisionally, then runs 1-4. A block executed with a failure left in it
is rooted at once and goes the sequential way, as do extra data the caller does not vouch for (xdf_xok: the glue
vouches for our DKG dealer log, the builder for NB_EXTRA's) and vt_self_check; a next block that selected nothing
is not executed ahead, so the next call builds with what arrived by then. The glue's cadence is
node/pipe_glue.tl's (xdf_cadence: the pending block closed at its timestamp), and at once after a block whose
selection stopped at a cap only with TL_XE_FULL=1, as the sequential pipeline's (proposing at once without it took
the next block's selection before the pool refilled: on the box blocks alternated between the 8 MiB byte cap and
what arrived meanwhile). x3's cache needs nothing new: it follows the block executed last, and its tag is the provisional
digest the next block executes on.

The sequential pipeline makes every block the deferred one does from the same transactions in the same order and
timestamps: tests/node/xe_dfr/run.sh builds each input both ways on the offline builder and compares the chains
byte for byte (the sequential one imported by the full validator, every root checked), the deferred one once
under TL_XE=3 and once under TL_XE=4 (its sealer sealed blocks: x4_blk > 0), both against the TL_XE=3 sequential
chain: TXG=1 with roots at once
and over r3, the mix (struck and retried transactions), decoys (pending blocks dropped), a gas-limit cut (46
blocks), extra data every third block, BH=1 and BH=2 (contracts reading BLOCKHASH and the history contract: every
next block executed again on the real hash), a ring that has come round with arrivals block by block, and every
third post refused. The deferred builder stops with the pool empty, where the sequential one adds empty blocks.
Canaries on the r3 input under TL_XE=4 (TL_XE_DEFER_CANARY, read by the test-only seam src-tl/tests/xe_dfr_canary.tl,
which the offline builder links with XE_DFR_CANARY=1 in the node's no-op xe/xe_dfr_canary_none.tl's place), each
must change the chain: 1, the third root taken is
the one taken before it (node/pipe_st_r3.tl: a take that read r3's root before block N's close); 2, the next
block's EIP-2935 slot of its parent rewritten after its root's post (xe_dfr.tl: a write that misses its block's
close). Both are caught (the chains differ from the third block on).

r3's producer stays L, through store/state_r3.tl's sr3_post (r3's publish API: no write-set ranges), so r3's one
producer rule holds; r3's workers are the stage's processes and r3's own root ring its output. A roots stage in
processes of its own (r3's only producer there, fed per key from the write set as node/state_disk3_xe.tl's
d3_r3_range feeds it over disk3) needs the emit stage's write set first (docs/engine/xe_shard_exec.md section 7).

The box found one bug the builder could not: under TL_XE=4 the sealer died on its first general receipt with a log
whenever L had mapped node/import.tl's 10 MiB bloom cache (imp_bm) before the sealer's fork: the kernel merged it
into a neighbouring mapping of 16 MiB or more, which the fork's hygiene advises MADV_DONTFORK, so the sealer held
a nonzero imp_bm with nothing mapped there (a segfault in imp_bloom_add, then L halts). tests/node/pipe_devnet's
lone xe validator with blocks of protocol-nonce transfers only hit it at its third block; the sealer now hashes its
blooms without the cache (imp_bm_skip).

Counters: the XP line's dfr=1 dfr_piped=<the block returned executed in the call before> dfr_wait_us=<its root's
wait> dfr_rseal_us=<its real seal> dfr_n=<its transactions> dfr_nt=<the next block's, 0 none pending>, then the
totals xdf_piped= xdf_fresh= xdf_pre= (next blocks kept) xdf_drop= xdf_seq= xdf_local= (rooted at once: a refused
post) xdf_lost= xdf_empty= xdf_reexec= xdf_r3post= (roots r3 computed while the leader went on: sr3_stat(13));
the builder's RESULT line the same totals. With it on the XP line's n=, sel_us and exe_us are the block executed
in this call, and the P line's t= the block returned, its root_us the wait (pr_pre=3 for a piped one).

Not done: the candidate journal before a proposal returns (node/pipe_cand.tl ppc_keep; the sequential xe path
keeps none either), disk3 (no sr3_* there: xn_dfr_ok 0). Under TL_XE=4 the provisional seal still waits for the
sealer's receipts root (x3_after's x4_take: the digest covers it, and the kept receipts' log lists the RPC copies
are the sealer's), which the root's wait used to hide.

Measured (dev Hand, 5 shared vCPUs: direction only), the offline builder XE_PIPE=1 XE=3 FULL_R3=1 at this
commit, TXG=1 VALID=25, 40,000 accounts x 4 (160,000 transactions), NB_MAXTX=20000 FEED=0 BMS=2000 (8 blocks),
TL_FULL_R3=1 TL_FULL_R3_STATS=1, blocks 3-8 (120,000 transactions), two interleaved rounds; r3's wait from the
"r3:" lines (w=, ms r3_root blocked, blocks 3-7), the leader's from the nb lines (prop_us: the whole propose call):

| | r3 wait us/tx, seq / dfr | close to root ms a block, seq / dfr | prop_us/tx, seq / dfr |
|---|---|---|---|
| W=2, round 1 | 0.35 / **0** | 7 / 472 | 24.77 / 21.20 |
| W=2, round 2 | 0.37 / **0** | 7 / 462 | 22.17 / 22.32 |
| W=4, round 1 | 0.34 / **0** | 7 / 429 | 23.01 / 21.07 |
| W=4, round 2 | 0.31 / **0** | 6 / 407 | 23.46 / 19.94 |

Every take found its root made (w=0): r3 had the next block's whole execution (~0.4-0.5 s here) to finish it. The
leader's call is 1.5-2.7 us/tx shorter in three of four pairs, more than the wait removed: the Hand's noise
(another agent's jobs ran beside it) is larger than the effect, so the box A/B (load.sh txgen 150k, bloat1gf, the
XP line's dfr_wait_us against x3_r3w_us, L's CPU from psamp) decides the default.

**Box A/B (TL_XE=4, the default stays off).** m4-metal-large FRA2 (EPYC 9254; the node on CPUs 0-7, L on CPU 0,
r3's 4 workers in 2-7, CPUs 0-5 one L3), scripts/engine/xe_box.sh run: txgen tip20 at 150k offered, bloat1gf,
MEM_CAP=24G TL_XE=4 TL_XE_SRC=1 TL_RPCW=8 TL_FULL_R3=1 TL_FULL_R3_W=4 TL_PAR=0 TL_WARM_BUILD=0 TL_BS_W=1
TL_RPC_HOLD=110000 TL_POOL_PENDING=120000, one STATE_FILES=xe FULL_R3=1 bundle per round run without (b) and
with TL_XE_DEFER=1 (t), interleaved after a warm-up; this change's code at 0ad72d82 (rounds 1-3) and 4d425f7f
(rounds 4-6: the block executed ahead stamped with the call's timestamp, no difference). Per landed transaction
(us) over the busy phase: L's CPU from psamp (breakdown.py serial_us_tx), the rest from the XP lines over blocks
of 5,000+ transactions; landed tx/s is breakdown.py's busy-phase rate.

| arm | landed tx/s | tx a block | L CPU | exec window (exe_us) | r3's wait | L waits for Z | real seal | pace wait |
|---|---|---|---|---|---|---|---|---|
| b, 5 runs | 113,993-116,031 | 27,749-28,421 | 5.18-5.29 | 4.99-5.14 | 2.84-2.99 | 0 | - | 0.70-1.09 |
| **t**, 6 runs | 99,795-105,924 | 27,364-29,193 | 5.81-6.06 | 3.61-3.85 | **0.03-0.10** | 1.11-1.32 | 0.23-0.25 | 3.16-3.47 |
| b, TL_XE_FULL=1, 2 runs | 111,652-114,272 | 27,079-27,433 | 5.28-5.29 | 5.01-5.14 | 2.85-3.02 | 0 | - | 0.99-1.02 |
| t, TL_XE_FULL=1, 2 runs | 95,977-96,994 | 25,744-26,422 | 6.05-6.08 | 3.55-3.80 | 0.01-0.02 | 1.05-1.16 | 0.23-0.24 | 3.24-3.68 |

r3's wait goes to ~0 (L's r3s_wait sleep, 29-30% of its time, is gone) but landed falls 10-12%: (1) the provisional
seal now waits for the sealer's receipts root (x4_wait, 1.1-1.3 us/tx, 10-12% of L's time), which the root's wait
hid; (2) L's CPU rises 0.6-0.8 us/tx: the real seal (0.24) and execution itself (exe_us less the sealer's wait,
2.5-2.7 against 2.1-2.2), with r3's workers now hashing beside it on L's L3 (CPUs 2-5 share CPU 0's); (3) at the
node's 400 ms cadence (node/val_glue.tl vg_pace_wait: the next call due at the parent's timestamp plus 400 less
the last call's length, capped at half) a shorter call buys a longer pace wait (3.2-3.5 against 0.7-1.1 us/tx),
so the time freed leaves as idle rather than throughput; blocks stay at ~28k (the byte cap: 31,890 at most), and
TL_XE_FULL=1 changes nothing here (blocks are not full). It stays off until the sealer's wait moves to the real
seal and r3's workers leave L's L3.

The backlog run (tests/node/pipe_devnet steps 1 and 2 on the box: the lone STATE_FILES=xe FULL_R3=1 validator,
TL_XE=4 TL_FULL_R3=1, 60,000 protocol and 1,000 expiring transfers fed 3,000 a step, a 20 ms build deadline,
VAL_K=20): with and without TL_XE_DEFER=1 every one of the 61,000 transfers is included (50 blocks with
transactions by height 54 sequential, 63 by height 67 deferred: xdf_piped=62 xdf_pre=62 xdf_empty=6, nothing
lost or struck), and the full validator (STATE_FILES=full, its roots inline: no r3) imports both chains over RPC
and from the block store with every root checked. An earlier run of this shape that stopped short of the
transfers was the sealer's bloom-cache crash above (the sequential arm died at its third block).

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

On every input the ring and seen fills read at most three values a
candidate (x3_rfill_n at most 3 x (x3_hot + x3_why's counts) + 2 x
x3_ring): no fill of the whole ring.

(*) The full validator refuses the builder's block 1 on the T15 genesis
with TL_XE unset too (tests/node/xe_m1 says the same), so there the chains
are the check. Canaries on mix, in both orders: TL_XE3_CANARY=1 skips the
refresh, TL_XE_CANARY=1 adds 1 to a balance the kernel writes; on rpl, in
both orders, TL_XE3_CANARY=2 skips the candidates' seen entries (c), so a
replay whose hash the cache never saw runs hot; each changes the chain.
Not covered: a revert in the hot segment (no input reverts; x3_rev counts
them). A transaction can repeat a replay hash only with the same
valid_before (the hash covers it), so a hash repeated after its expiry is
the ring's own (evt's hashes in two slots), not a later transaction.

The mix found the journal epoch (step 4): without the new epoch, exec's
batched write-back of a balance the hot segment had written in the same
epoch left no journal entry, the stale cell went into a later block, and
the validator refused it (E_STATE_ROOT).

## Measurements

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
