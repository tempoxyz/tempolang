# xe: the leader only orders (TL_XE=4): execution, state, receipts and roots off L

Status: 2026-11-30, SCHED. Design. The first stage (the sealer, section 5) is being built behind TL_XE=4. The
execution core itself (option A, one batch core, or option B, account shards: section 2) is not built: it waits
on the xe-tb lane's measurement of the two on the bench box (docs/engine/xe_tigerbeetle.md, section 4 here).
Everything here that is not cited to a run is marked (est.).

Goal context: 1M tx/s in memory on one bench box (m4-metal-large, EPYC 9254, 24 cores in four CCDs of six:
CPUs 0-5, 6-11, 12-17, 18-23; SMT siblings 24-47; one NUMA node), milestones 100k / 200k / 500k / 1M, every block
imported by a STATE_FILES=full validator with identical roots. At 1M tx/s a serial stage gets 1 us per
transaction at 100% busy, so the leader (L) must head to about 1 us/tx of serial work, from ~7.3 today.

## Terms

- **xe**: the in-memory execution engine (src-tl/xe/, docs/EXEC_ENGINE.md). **TL_XE** picks its mode: 3 runs each
  block's hot segment on xe's kernel on the leader (today, docs/engine/xe_x3.md); 4 is this design.
- **L**: the leader, the consensus process's thread that proposes blocks (selection, execution, seal) and runs
  consensus. "Off L" means in another process.
- **Hot shape, hot segment, general segment**: a hot transaction is a 0x76 (Tempo) TIP-20 transfer or
  transferWithMemo whose sender pays its fee, on the expiring nonce (docs/engine/xe_parallel.md lists every
  condition). A block is ordered [hot segment][general segment]; the general segment (everything else: mints,
  channel opens, zone and vault calls, sponsored transactions) runs on the node's generic execution path.
- **Admission, refs**: xe's intake decodes, hashes and recovers each transaction once into a 256-byte record
  (XR) in a shared slab; admission checks it and publishes its slot number (a ref, 4 bytes) on a ready ring that
  L pops.
- **Ring and seen table**: the expiring nonce's replay protection (NonceManager): 3,000,000 ring slots of replay
  hashes written in order (ring_ptr the next), and seen[hash] = the transaction's valid_before. Position j of a
  block's hot segment writes slot ring_ptr + j.
- **Arenas**: xe's struct-of-arrays state in shared memory (xe_kern.tl): balance columns by account index and
  token, account flags, the ring and seen table, the fee manager's cells. Under TL_XE=3 they are a cache of the
  node state, filled per block.
- **Node state**: store/state.tl's tables in the consensus process (accounts, storage slots, overlays for
  candidate blocks), which execution, the RPC and finalization read and write.
- **Result cell**: per block position, status | gas used << 8 in 8 bytes. **Write set**: one 40-byte entry per
  key a block wrote, with its final value (xe_st.tl), in a shared ring; a WSR is r3's record naming a range of it.
- **r3**: the state-root engine: forked workers that keep the tries resident and apply streamed writes
  (docs/engine/r3.md).
- **Flags**: transactions the conservative check refuses to run in parallel (Q5); flagged ones are deferred.
- **E, S, Z**: processes this design adds: E the batch executor (option A), S the node-state owner, Z the
  sealer (receipts and roots).

## 0. Summary

- **L orders, nothing else** (Q1): pop admitted refs, fix each position's ring slot (ptr + i, implicit), hand
  the block's ref list to execution and the sealer, and run consensus. ~0.05-0.1 us/tx (est.) once the stages
  below are off it.
- **Two ways to execute the hot segment**, kept as alternatives until the A/B: (A) one batch core runs the
  whole block's state machine, in the style of TigerBeetle's single-threaded state machine; (B) account shards
  run xe_parallel.md's conservative two-phase rule. For the hot shape alone A is cheaper per transaction (the
  serial kernel is 80-115 ns/tx; B's three passes cost 2.3-2.5x that); B (or A plus footprint workers) is what
  the general segment needs, whose transactions cost tens of us each on the generic path (est.).
- **What both need**, built first behind TL_XE=4: receipts, bloom and roots off L (a sealer process: stage 1),
  the hot segment's final values going to r3 as write-set ranges instead of through the node state
  (stage 3), the node state owned by a process other than L (stage 4), and the state root not waited on
  (stage 5).
- **Authority** (Q2): xe's arenas and its write set are the tip's state for the hot shape; store/state.tl is a
  replica a state owner process (S) applies the write set to, off L, for the general segment, the RPC, proofs,
  finalization and restarts.
- **At 1M tx/s the node needs ~29 cores at today's per-transaction costs (est.)**, against 24: intake (front
  workers ~10, recovery 7.1) and r3 (~5) dominate, not L or execution (section 3, Q6).

```mermaid
flowchart LR
  F[front workers: decode, hash, recover] --> A[admission: dedup, seen, fee, debit check]
  A -- refs --> L[L: order, consensus]
  L -- block refs --> X{execution}
  X -- A: one batch core --> E[E: kernel over xe arenas]
  X -- B: P shards --> S1[shards: debit check, merge check, apply]
  E & S1 -- result cells --> Z[sealer Z: receipts, bloom, receipts root, tx root, body]
  E & S1 -- write set: final values --> WS[(write-set ring + key table)]
  WS -- WSR ranges --> R3[r3 workers: state root]
  WS -- apply --> S[state owner S: store/state.tl, general segment, RPC, overlays, finalize]
  R3 -- root N --> Z
  Z -- sealed block N --> L
```

## 1. Where L is today (TL_XE=3)

Bench box, txgen tip20 at 150k offered, bloat1gf, MEM_CAP=24G, TL_XE_SRC=1 (xe's intake, no mempool process),
TL_FULL_R3=1, per landed transaction, from docs/REAL_STATE.md (each row's own run and commit):

| L's item | us/tx | run |
|---|---|---|
| records prep (admitted records: index columns only) | 0.061 | "Admission's account indexes as the kernel's", fe2081d, N=3 |
| ring and seen fill (x3_ring_need: three node reads a transaction) | 0.52-0.53 | same |
| cold fills | ~0.1 | same (x3 fill 0.634 less the ring's) |
| kernel and the segment's keys | 0.23-0.24 | same |
| emit: node-state writes and the early r3 stream | 0.42-0.44 | same (0.69-0.72 less receipts) |
| emit: receipts (x3_tail, the receipts trie, kept receipts) | 0.27-0.28 | same |
| roots: receipts root, r3's stream at the root and wait | 3.10-3.16 at 2 r3 workers (wait 2.48-2.51); wait 0.67-0.71 at 4 | same; "the root wait", 4 workers, 24G |
| seal (tx root, block bytes, ovl_seal, keep, receipts save) | 0.75 | "the ring slots' record handles", 87be2ba |
| finalize (decode again, pool, ovl_commit) | 1.20 | "L split", d0cf3f7 |
| broadcast | 0.12 | same |
| **L's CPU (psamp, loadprof breakdown.py)** | **7.30-7.35** | fe2081d, N=3; ~37% busy at ~49.7k landed tx/s |

Landed tx/s is intake-bound at ~49-52k (L is ~37% busy). The kernel is 0.24 of 7.3: L's time is in moving
values into and out of the kernel's columns (fill, emit), the roots, the seal, finalize, consensus and intake's
pump on the same thread.

## 2. The two options for execution

Both run only the hot segment (docs/engine/xe_parallel.md's hot shape: a 0x76 TIP-20 transfer or
transferWithMemo paid by its sender on the expiring nonce). Both leave per position j a result cell (status |
gas << 8, 8 bytes: xe_par.tl XE_RES) and a write set (the final value of each key touched, once a block:
xe_st.tl's 40-byte entries, ~6 a transaction), which every later stage reads.

### Option A: one batch core (TigerBeetle-style)

TigerBeetle runs its whole state machine on one thread: a batch of up to 8,190 events is committed in one
call, after a prefetch phase has brought every object the batch touches into memory, so execution never waits
on IO; IO, replication and LSM compaction run asynchronously around that core, and all memory is allocated at
startup. Applied here: one pinned core E runs the block's hot segment as one batch (xe_kern.tl's xe_batch:
software prefetch 8 ahead, struct-of-arrays columns, no allocation; xe_mem.tl's startup allocator already
follows TigerBeetle's static allocation), over arenas that are authoritative (nothing is filled from the node
state: the ring and seen table loaded once at startup, the balances of every account admission indexes), and
emits result cells and the write set. Everything else (receipts, roots, the node state, the RPC) consumes those
asynchronously.

| item (option A, 1M tx/s) | us/tx | basis |
|---|---|---|
| kernel, one core, 20k / 1M accounts | 0.095 / 0.115 | EXEC_ENGINE.md table 3 with 8-byte seen cells (38f6267); 13034ada's codegen reports a further -15.6% / -18.8% |
| kernel at 10M accounts (balance columns past one CCD's 32 MiB L3) | 0.15-0.25 (est.) | DRAM-bound with prefetch; xe-tb measures it |
| result cell + write set (6 entries x 40 B, plain stores in-CCD) | ~0.05 (est.) | EXEC_ENGINE.md section 1 row "write-set emit" |
| **E total** | **~0.2-0.3 (est.)** | one core ~20-30% busy at 1M tx/s |
| general segment on E (public-mix: 9% of transactions at ~20-40 us each on the generic path, est.) | 1.8-3.6 averaged | **does not fit one core**: needs footprint workers or general kernels |

What A buys: the cheapest CPU per transaction (one pass, no routing, merge or barrier), byte-identical
semantics by construction (it is the serial kernel), no flags. What it risks: one core is the whole hot
segment's critical path (fine at ~0.25 us/tx), and the general segment cannot run there at public-mix's share.

### Option B: account shards

docs/engine/xe_parallel.md's design, built as xe_par_block (src-tl/xe/xe_par.tl): account idx belongs to shard
idx % P (or a contiguous range), a replay hash to the shard owning its home cell. Per block, separated by
barriers: route (each position to its sender's shard), debit check (xe_par.tl's phase A: each shard runs its own
senders' transactions in block order against committed balances less their own earlier debits, writing nothing),
merge check (credits and nonce exclusions), then apply (B1: balances and evictions, B2: ring slots and inserts).
The calling process only takes the first flagged position (a transaction the check refused) and the fee totals.

| item (option B, 1M tx/s) | us/tx of CPU | basis |
|---|---|---|
| xe_par_block, P=6 in CCD0, 20k / 1M accounts | 6 x 0.0545 / 6 x 0.0672 = 0.33 / 0.40 (wall 0.055 / 0.067) | xe_parallel.md "Measured", 4d0cbfa, N=3 |
| P=8 across two CCDs | 8 x 0.085 = 0.68 | same: barrier waits ~350 us a block |
| P=1 (the three passes alone) | 0.26 / 0.34 | same: 2.3-2.5x the serial kernel |
| result cells and write-set slices (in xe_par already) | included | xe_par.tl "Write set" |
| cross-CCD records, if shards span CCDs | 4.7 ns per 64 B line with NT stores, 25-35 plain | xe_topo.md section 1 |

What B buys: no single core on the execution path (it scales with P within a CCD), each shard's columns in its
own CCD's cache at large account counts, and the machinery the general segment needs (footprint scheduling,
xe_parallel.md's second half). What it costs: 2.8x the CPU of option A at P=6 for the hot shape, barriers per
block, and flags (Q5).

### The likely shape: A for the hot segment, B's footprint rule for the general one

At 1M tx/s the hot shape needs 0.1-0.25 core of execution either way, so the per-transaction CPU of A wins unless
xe-tb finds its single core above ~0.7 us/tx at the target account count. The general segment cannot run on
one core at public-mix's 9% (est. above); it needs xe_parallel.md's footprint scheduling (general ops in the
parallel segment when nothing else there can tell the order apart) on general workers, or fast kernels for its
common ops (mint, MPP channel open, zone deposit and withdrawal). The decision rule is in section 4.

## 3. What both options need: the six questions

### Q1. What L does per transaction

Pop the ref from admission's ready ring (4 bytes), write it into the block's ref list (4 bytes), and nothing
else: position j's ring slot is ptr + j (mod 3,000,000), fixed by the order; the block descriptor (refs, n,
ptr, block facts) goes once to execution and once to the sealer. Measured today: selection (a ring pop) 0.01
us/tx (L split, d0cf3f7). Per block, L keeps consensus (votes, view changes, finalization certificates: O(1) a
block), the finalization poll's ref list (O(n) at 4 bytes) and the seal's post. At 300k transactions a block
the per-block costs amortize to nothing, so L is ~0.05-0.1 us/tx (est.) once every item of section 1 has left
it. What has to leave, and to whom:

| item today on L | us/tx | goes to | stage |
|---|---|---|---|
| receipts, receipts root, bloom | ~0.55 | sealer Z | 1 |
| tx root, block bytes, header hash | ~0.3 of the seal (est.) | Z | 2 |
| emit's r3 stream | ~0.15 (est.) | write set + WSR (Q4) | 3 |
| emit's node-state writes, ring/seen and cold fills | ~1.1 | authoritative arenas + state owner S (Q2) | 4 |
| kernel and keys | 0.24 | E or shards | 6 |
| r3 wait | 0.7 | deferred root (pipelined propose) | 5 |
| finalize (second decode, ovl_commit) | 1.2 | S (commit), Z (the block it built needs no decode) | 4 |
| records prep | 0.06 | admission (already, TL_XE_SRC=1; the last part is index columns) | - |
| intake pump, admission | ~1.9 (est.) | admission's own core (ADMIT) | - |

### Q2. Who holds authoritative state

**Decision: xe's arenas and its write set are the tip's state for the hot shape; store/state.tl becomes a
replica owned by a state owner process S, never touched by L.**

- Hot state (balance columns by xai index and token column, flags, ring, seen, the fee manager's balances and
  collected fees, the ring pointer) lives in xe_mem.tl's shared regions and is exact, not a cache: the ring and
  seen table are loaded once at startup (or after a rewind past the undo window) instead of filled per block
  (x3_ring_need's 0.52 us/tx goes), balances on admission's first sight of an account (admission indexes every
  account before it can be in a block, xe_aix.tl). x3's invariants (docs/engine/xe_x3.md "The ring and the seen
  table": a slot the cache holds holds the node's hash; a seen cell holds the node's value or an expired one)
  then hold for every slot and hash, not only the ones a block filled.
- The block's write set (one entry per key with its final value, and the old value: xe_st.tl's ring and its
  parallel old-value ring) is what the other consumers read: r3 (Q4), S (to apply it) and a fork switch (old
  values, last first). The sealer reads result cells and records instead.
- S owns store/state.tl and everything that reads or writes it: it applies each block's hot write set (today's
  emit writes, 0.42-0.44 us/tx, now S's), runs the general segment on the generic path against a state with the
  hot segment applied (the order sequential execution has), keeps the overlays (ovl_seal, ovl_commit), answers
  the RPC's state reads, and catches up the mpt_mem tries for proofs (sr3_mm_cur). S is a serial stage too, so it
  must stay under ~1 us/tx at 1M tx/s; it does at ~0.5 for the hot write set (est.), not with the general segment
  on it at public-mix's share (option A's note).

What each consumer needs, and the cheapest way to give it:

| consumer | needs | how |
|---|---|---|
| general segment | the hot segment's values for the keys it touches, before it runs | S applies the hot write set first (all of it, or with footprints only the keys the general ops name, xe_fp.tl's kids, then the rest after) |
| RPC: eth_getBalance, getStorageAt, eth_call | state at the last block S applied | served by S; "latest" is S's applied block, at most the pipeline's depth behind the tip |
| RPC: receipts, logs | the block's receipts | the sealer writes them (stage 1 writes the hot segment's kept log lists) |
| finalize / commit | the finalized block's records | S's ovl_commit, as today, on records S's own writes journaled |
| rewinds, forks (candidates) | the state at another parent | S's overlays as today; xe's arenas hold the tip only, so a switch replays the write set's old values backwards to the common ancestor, then the other branch's ranges (xe_state_iface.md "Candidates and fork switches"); for a lone validator rare (decoys, nullified views) |
| restarts | the state | the in-memory node replays from the block store (S), then loads the arenas from state.tl once |

Rejected: a forked writer applying the write set into a state.tl shared with L. state.tl is a single-writer
structure whose record allocators, journal, dirty lists and r3 stream state are process-private variables (a new
seen record every transaction allocates a slot record, journals it and lists it dirty), so two processes cannot
share it without moving all of that into shared memory and serializing them. Keeping state.tl on L and running
the general segment there after the hot write set (today's TL_XE=3) cannot reach 1 us/tx.

### Q3. Receipts, bloom, cumulative gas, receipts root and tx root

A sealer process Z, forked once, builds them from the block's records (XR: sender, recipient, token, amount,
kind, the memo's offset in the raw bytes) and per-position result cells: cumulative gas is a prefix sum, each
hot receipt is 0x76 || rlp([1, cumulative gas, bloom, logs]) with two or three logs of fixed size (node
handler_ft.tl's lanes), the bloom an OR, and both roots ADMIT's ordered trie (src-tl/xe/xe_seal.tl xsl_shape and
xsl_hash: the trie's shape is a function of n, hashed bottom-up 8 messages at a time). General transactions'
receipts come to Z as the executor encoded them. Stage 1 builds this behind TL_XE=4: L then builds no
receipt, bloom or receipts trie for the hot segment. The box costs ~0.9 us/tx for receipts,
bloom and both roots on one core (docs/engine/exec_iface.md, W5's estimate); at 1M tx/s Z splits by trie (the
transactions trie on a second process: xsl_start's helper) and by levels (est. 0.5-1 core).

### Q4. r3: N producers or one merger

**One producer that posts ranges, no per-entry merger.** r3 has one producer (store/r3.tl "One producer":
R3Prod, a MADV_WIPEONFORK handle), and its WSR records (r3.md "Write-set ranges", xe_r3.tl) already let the
producer post a range of xe's shared write-set ring that every worker reads in place, routing each entry by its
hashed slot's first nibble (carried in bits 40-44). So the executors write their entries straight into
disjoint sub-ranges of the block's range (shard s at [off_s, off_s + n_s), or E all of it), with non-temporal
stores across CCDs (xe_topo.md rule 1), and the producer posts one WSR per sub-range per worker (r3_wsr_w), O(P x
R) a block. N producers as N x R SPSC rings would work since the shards' keys are disjoint, but they need an r3
change (ROOTS) and buy nothing over WSR. What the write set needs that it lacks in the in-memory node today:

- kids for every hot key: the 3,000,000 ring slots interned once at startup (~0.2 s per million), balances per
  (account, token) on first sight, and one new seen key per transaction. The seen key's kid needs keccak(seen
  slot) (r3's hashed slot): one 32-byte keccak, 63 ns batched 8-way. The front worker already hashes the seen
  slot (XR_SEEN) in its batch; it should hash its trie key too, and admission intern it (the key table's owner
  is the consensus process, admission's and L's today);
- r3's provider over state.tl (xe_r3p_mem.tl) and sr3_mm_cur's catch-up read state.tl's tries as r3's base;
  S's applied state must equal what r3 rooted at each catch-up (it does once S applied the block).

### Q5. Conflicts

The conservative rule (xe_parallel.md) flags a hot transaction when, on committed state less the sender's own
earlier debits in the block, its fee or amount does not fit, the sender's bound reaches 0, the recipient's
committed balance is not above all of its own debits (the zero rule), or its replay hash or ring slot meets
another position's (duplicates, an insert evicted later in the block, slot reuse past R = 3,000,000). The builder
defers a flagged transaction to the next block (xe_par_block returns 1 + its position and wrote nothing); a
verifier runs the block serially (option A has no flags at all).

Expected rates (est., to be counted by stage 6's shadow check on real blocks): on txgen's tip20, ~0: senders hold
far more than a block's debits (~14 transactions per sender per block at 18k a block and 1,250 senders), every
recipient is an existing holder with a nonzero balance, and no replay hash repeats. On public-mix the hot 91%
behave the same; a transfer to an account with no balance is flagged by the zero rule, but it is general under
TL_XE=3 too (0 -> x is a TIP-1060 credit, XE_SLOW 116-118); the general 9% are scheduled by footprint
(xe_parallel.md "Footprint scheduling": over 20,000 adversarial blocks the builder admitted 8,739 general ops to
the parallel segment and kept the rest serial, with no mismatch). The property tests (xe_prop, xe_pprop,
xe_fprop) are what any shard kernel must pass.

### Q6. Cost model at 1M tx/s

Per transaction, all roles, on the 24-core box; measured rows cite their run, the rest are estimates.

| stage | process | us/tx today | us/tx needed | cores at 1M | basis |
|---|---|---|---|---|---|
| front: HTTP, JSON, hex, decode, answer, syscalls | F | 12.5 user + ~10 system | 5 (est.) | 5 | xe_intake.md 1a, 8e72567f |
| sender recovery (8-lane IFMA, batch 256) | F | 7.1-7.3 | 4 (est.) | 4 | same; ENGINE.md 8 |
| admission | A | 1.8 | 0.5 | 0.5 | same |
| **L: order, consensus** | L | 7.3 | **<= 0.7** | 1 | section 1 |
| hot execution, option A / B | E / shards | 0.24 (on L) | 0.2-0.3 / 0.33-0.40 | 0.3 / 0.4 | section 2 |
| general segment (public-mix) | workers | tens of us a general tx (est.) | 1.8-3.6 averaged | 2-4 | section 2 |
| node state: hot write set applied, RPC, overlays | S | 0.42-0.44 (on L) | 0.5 | 0.5 | section 1 |
| r3 roots | R workers | 4.7-5.6 | 3 (est.) | 3-6 | r3.md, R=8, 40k tx a block |
| receipts, bloom, both roots, block bytes | Z | ~0.9 (est., W5) | 0.5-1 | 1 | exec_iface.md |
| finalize (S's commit, the pool's refs) | S, A | 1.2 (on L) | 0.2 | 0.2 | section 1 |
| block store writer | W | 0.36-0.38 | 0.4 | 0.4 | REAL_STATE.md "TL_BS_W=1", 88e77ad |
| **total** | | | | **~18-21 at the needed costs; ~29 at today's** | |

So the box carries 1M tx/s only with intake near half its cost and r3 near 3 us/tx, and txgen (signing 1M tx/s)
cannot share it. Blocks: at today's ~320-350 ms cadence a block holds ~300k transactions, past PR_MAXTX
(32,768), IMP_MAX_TX (65,536), XY_NMAX (32,768) and XSL_MAXN (131,072); those caps grow, or the cadence shrinks
to ~33 ms. Cross-CCD traffic: the hot path stays in CCD0 (L, E or the shards, admission, Z), front workers on the
far CCDs feed admission with NT stores (~9 lines a transaction, ~22 ns, xe_topo.md section 3), r3's workers read
the write-set ring the executors wrote with NT stores (~3.6 lines a transaction).

## 4. The deciding measurements

From the xe-tb lane (docs/engine/xe_tigerbeetle.md), on the bench box, N=3:

1. One core running a block's hot segment as one batch (option A: xe_batch over authoritative arenas, result
   cells and write set included) against the per-transaction loop, us/tx at 20k, 1M and 10M accounts.
2. xe_par_block at P = 2..6 within CCD0 against that core, on the same blocks and account counts, CPU and wall
   per transaction; and the per-block fixed cost (barriers, phase switches) at 20k, 50k and 100k transactions a
   block.

Rule: if option A's core stays under ~0.7 us/tx at the target account count, A runs the hot segment (one core,
no flags) and shards are only for the general segment's footprint-scheduled ops; otherwise B runs the hot
segment too. Independently of the A/B: (3) the general segment's cost per op on the generic path on the box
(stage 6's shadow numbers), which sizes the general workers, and (4) the flag rate on tip20 and public-mix
blocks (Q5).

## 5. Stages (each behind TL_XE=4; TL_XE=3 and below unchanged)

| stage | what | owner of the code | status |
|---|---|---|---|
| 1 | sealer Z: the hot segment's receipts, bloom and receipts root (and its kept log lists for the RPC) off L | SCHED: src-tl/xe/xe_x4.tl | building |
| 2 | Z's tx root and block bytes used by the seal (xe_seal_block takes them, no xpp_txroot on L); general receipts handed to Z by the import (no receipts trie on L) | ADMIT (xe_pipe.tl), node/import.tl | asked |
| 3 | the hot segment's final values into xe_st.tl's write-set ring with kids; r3 fed by WSR; no state.tl dirty stream for hot keys | SCHED, IFACE (xe_st.tl), ROOTS (r3's base and catch-up) | design |
| 4 | the state owner S: store/state.tl off L's process (hot write set applied, general segment, overlays, RPC state, finalize's commit); arenas authoritative (ring and seen loaded once) | SCHED with ADMIT (the pipeline) | design |
| 5 | deferred root: block N + 1 executes while r3 roots N (xe_x3.md "The state root off the leader") | ADMIT, ROOTS | design (store half built) |
| 6 | the execution core: option A (E) or B (shards: xe_par extended to the full fee + transfer + nonce shape, result cells, write-set slices), with xe_pprop against it and a shadow check counting flags on real blocks | SCHED | waits on section 4 |
