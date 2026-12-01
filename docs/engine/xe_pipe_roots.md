# xe: the leader's roots and seal as pipelined stages (Track A)

Status: 2026-12-01, TPC. Step 1 built behind `TL_XE_RSEAL=1` (default off, needs `TL_XE=4`): the
transactions root and the block's transactions list leave L for the sealer Z. Steps 2 and 3 built behind
`TL_PIPE=1` on a `STATE_FILES=xe PIPE_PROPOSE=1` build (src-tl/xe/xe_pp.tl, node/pipe.tl's xe build
provider): r3's roots and Z's answer leave L's critical path, and the provisional digest carries no root.
Step 4 is the design. Numbers marked (est.) are estimates; Hand numbers are direction only.

Terms are docs/engine/xe_shard_exec.md's: L the leader (the consensus process's thread that proposes), Z
the sealer process (src-tl/xe/xe_x4.tl), r3 the state-root workers (docs/engine/r3.md), the stage region
(src-tl/xe/xe_stage.tl, xsg_), the deferred-root path (src-tl/node/pipe.tl, TL_PIPE, the pp_st_* store
interface).

## 1. What L does per block today (TL_XE=4)

In order, all on L (src-tl/xe/xe_pipe.tl xg_propose1):

| step | reads | writes | needs N's state root |
|---|---|---|---|
| selection (xe_sel_take) | the ready ring's refs, the records' gas and length | the block's refs | no |
| hot segment (x3_hot, the kernel) | records, xe's arenas | result cells, arenas; the HOT post to Z | no |
| general segment (xpp_exec_once: imp_execute in build mode) | node state | node state, kept receipts; at its end the FIN post to Z (x4_leave) | no |
| roots (imp_execute's close: r3's stream at the root, then **the wait for r3's root**) | the block's writes | imp_root | it is it |
| Z's answer (x4_take): receipts root, hot bloom | Z's control page | imp_b_rroot, imp_bloom | no |
| seal (xe_seal_block): **transactions root** (xpp_txroot), **block bytes** (xpp_block: the header, then every transaction's item copied), digest (keccak of the header), candidate keep (vt_node_keep, a copy of the block), ovl_seal, vt_rx_save, vt_ad_built, vt_rewind_lazy | refs, raw bytes, roots | the block, the candidate table, the overlay | the header and digest only |
| finalization poll, broadcast | | | |

Z already builds the hot receipts, their bloom and the receipts root off L (stage 1,
docs/engine/xe_shard_exec.md section 6), and its FIN goes before the roots, so Z works while L waits for
r3. On the bench box (that section's table) L's roots are 1.16-1.38 us/tx, all of it r3's wait, and the
seal ~0.75 us/tx (section 1's table).

What consensus needs from block N before N + 1 is proposed: N + 1's header names N's digest, the keccak of
N's header, which holds N's state root, receipts root, transactions root, bloom and gas used. So N + 1 can
be *executed* before N is rooted (its execution reads N's post-state, not N's hash), but not *sealed*.
That is what pipe.tl's deferred root does: N is provisionally sealed under d'_N (a zero state root), N + 1
executes on d'_N, and N is sealed for real and returned to consensus once its root is attached. Every
block that leaves the node is sealed with its real root, byte for byte the sequential path's, so followers
verify as before (follower verification and the network overlap are the network pipeline lane's;
docs/engine/disk3.md section 10.1).

## 2. Stages

```mermaid
flowchart LR
  L[L: select, kernel, general segment, consensus] -- HOT, FIN posts --> Z[Z: receipts, receipts root, tx root, tx list]
  L -- r3 stream, close N --> R3[r3 workers: root N]
  R3 -- root N --> S[seal: header N, digest d_N]
  Z -- roots, list --> S
  S -- d_N --> L
```

- **Z, the sealer** (one process, built): per block the hot receipts at the HOT post; at the FIN post the
  general receipts, the receipts root and, with TL_XE_RSEAL=1, the transactions root and the transactions
  list's bytes (each item as xpp_item writes it, then the empty ommers and withdrawals lists) into a
  shared block buffer. Its inputs are the shared records and raw bytes; nothing it computes depends on
  timing.
- **roots** (r3, built; its deferral not built): L streams the block's writes to r3 from one producer
  (xe_r3.tl: r3_slot, r3_acct, r3_delacct, then r3_publish and r3_wake_all) and closes N. Today L waits for
  root N inside imp_execute. Deferred, L posts the close and goes on, and root N is read by whoever seals N.
- **seal** (on L today): the header needs every root, so it is the join of Z and r3. With step 1 L only
  writes the header (a few hundred bytes) in front of Z's list; steps 3 and 4 move the join to a stage.

## 3. Steps

1. **Built: TL_XE_RSEAL=1, Z takes the transactions root and the transactions list.** Z computes the root
   and writes the list at the FIN post, while L waits for r3. L takes the root from Z's answer (x4_rs_ok,
   x4_rs_txr) and writes the block's list header and the header in front of the list in Z's buffer
   (x4_rs_block; X4_BODY leaves 128 KiB in front, more than a header with 10 KiB of extra data needs), so
   the list is never walked or copied on L before the candidate keep. A block Z did not answer for (no hot
   segment, an error, a list of another block) is sealed on L as before. Z runs on the pool's CPUs of L's
   L3 (lib/layout.tl ly_child_l3), so the handoff stays in one CCD. The handoff is Z's control page (one
   writer per word, sequence numbers, a futex with a timeout backstop); the list's block serial (X4_C_BOK)
   must be the block's, so a stale list is never sealed.
   Measured on the Hand (shared 5 vCPU under other load, direction only): the offline builder
   (XE_PIPE=1, FULL_R3=1 with TL_FULL_R3=1), 48,000 txgen transfers (45% transfer, 55%
   transferWithMemo) of 4,000 senders holding only storage, blocks of 4,000, TL_XE=4 against TL_XE=4
   TL_XE_RSEAL=1 on one binary built on a8b25016 (cold blocks out of line), three interleaved rounds, us
   per transaction on L: the seal 4.70 / 5.97 / 3.91 -> 3.09 / 3.83 / 1.10 (of it the transactions root
   1.36 / 2.42 / 1.84 -> 0 and the block's bytes 0.72 / 1.30 / 0.13 -> 0.002 to 0.015); L's wait for Z
   0.001 / 0.25 / 0 -> 0.001 / 0 / 0. The Hand was under other load (the whole seal swings 2x between
   rounds); the two items the change removes are the measurement, the rest is noise. What is left of the seal
   on L is the candidate keep (a copy of the block), ovl_seal, vt_rx_save and the parent record. Bench
   box numbers are the lane lead's (scripts/engine/xe_rseal_ab.sh).
2. **Built: depth-2 buffers.** Z writes block serial b's list at (b & 1) * X4_BB + X4_BODY of a doubled
   block buffer (X4_BB2), so Z builds N + 1's list while N's bytes wait for N's real seal. With the
   pipeline (node/import.tl imp_b_xdr: xe_pp_build's builds) x4_take leaves Z's answer to the block's FIN for later; L copies
   it (receipts root, transactions root, hot bloom, the list's words) into one of two entries by block
   serial parity (x4_keep_ans) once Z answered: at the next block's HOT post, which already waits for it,
   or at the real seal when no block followed (x4_ans, which waits for it then). Z's control page and
   request protocol are unchanged (one post at a time); the answer entries are L's.
3. **Built: roots deferred, through pipe.tl.** src-tl/xe/xe_pp.tl is node/pipe.tl's build provider
   (pp_prov 1, PP_F_NOROOTS; PIPE_XE in node/pipe_xe_none.tl's place, linked by node/sources.sh in every
   STATE_FILES=xe PIPE_PROPOSE=1 build). pp_propose's steps run xe's: xe_pp_begin (the call's start, the
   finalization poll, the v0 feed, the state at the parent), xe_pp_build (xe_sel_take and xe_exec_run with
   node/import.tl's imp_b_xdr: no state root, and on the pending block's provisional digest a read of its
   hash fails the build; Z's answer deferred), xe_pp_seal (the provisional seal: a header with zero state,
   receipts and transactions roots and bloom and no transactions list, kept with its overlay, cache and
   finalization keep under d'), and at the real seal xe_pp_roots (r3's root came from pp_st_attach:
   node/pipe_st_r3.tl over store/state_r3.tl's sr3_post and sr3_take; Z's receipts root, its hot bloom ORed
   into the general segment's, Z's transactions root with TL_XE_RSEAL=1, else L's), xe_pp_block (the header
   in front of Z's list, else the block from its refs), xe_pp_sealed (the finalization keep and the pool's
   kept hashes under d, the parent record with the real root). What the pipeline leaves (a failure left in
   a block, extra data it does not carry, vt_self_check) goes to xg_propose (xe_pp_propose). A block
   executed ahead and dropped (the next call on another parent, a failed attach or seal) leaves xe's queue
   as it found it: its build's queue ops (cuts back to the head, failed transactions to the tail with a try
   counted) are logged (xe_pipe.tl xpp_lg) and made only once a block is built on it or it is sealed for
   real (xpb_commit), else its selection goes back whole (xpb_oback).
   Measured on the Hand (5 vCPU, shared, direction only), scripts/engine/xe_pp_hand.sh: the offline builder
   (XE_PIPE=1 PIPE_PROPOSE=1 FULL_R3=1, TL_FULL_R3=1, two r3 workers), 48,000 txgen transfers (45% transfer,
   55% transferWithMemo) of 4,000 senders holding only storage, blocks of 4,000, three interleaved rounds on
   one binary, TL_XE=4 / TL_XE=4 TL_XE_RSEAL=1 / both with TL_PIPE=1: L's wait for r3's root (the builder's
   root stage) 3.39 / 4.74 / 6.92, 4.13 / 4.31 / 7.18 and 0.001 / 0.001 / 0.001 us per transaction
   (pp_st_attach finds the root ready); L's main thread sampled every 10 ms (psamp's serial-thread method)
   in r3's wait 2.3 / 4.0 / 3.8%, 2.8 / 2.1 / 3.2% and 0.0 / 0.0 / 0.0%, on CPU 95.7-97.5%, 96.6-97.7% and
   100%, in Z's waits 0-0.2% in every arm; the real seal's wait for Z's kept answer 2 us in all (x4_dwus);
   the chains byte for byte. The builder runs its blocks back to back, so r3's share of L there is small
   next to the bench box's 24-26%; the box's rows are scripts/engine/xe_pp_ab.sh's (TL_XE=4 /
   TL_XE_RSEAL=1 / TL_XE_RSEAL=1 TL_PIPE=1, N=3 interleaved, the clock gate, every row verified).
   **The provisional seal waits for nothing (step 3's rework).** On the box (7b417797e, TL_XE=4
   TL_XE_RSEAL=1, TL_PIPE=1 against TL_PIPE=0, N=3) L's r3 wait went to 0 but landed tx/s moved +0.7%
   (150k), +2.2% (250k) and -6.6% (400k, two-box): the provisional seals cost 0.84-1.41 us/tx, of it a
   wait for Z of 0.6-1.0 us/tx. The cause: with the RPC on, pp_post's vt_rx_save copies the block's kept
   receipts, whose hot log lists Z writes, so the provisional seal waited for Z's whole answer to the
   block's FIN (x4_logs_wait, through x4_ans) right after the block's build: Z's receipts root,
   transactions root and list overlapped nothing. The rework:
   - the provisional seal saves the kept receipts but the hot log lists (node/voter.tl vt_rx_dhu: the
     senders, the rows and the general segment's logs, all L's) and leaves the entry pending;
     vt_rx_fill copies the hot log lists once Z wrote them (x4_rx_defer, x4_rx_fill);
   - Z says when it is done with the kept receipts' buffers (X4_C_KDONE: its hot log lists written and
     the general receipts read), before its roots, the transactions root and the list;
   - whatever writes those buffers first waits for that word, not for the answer, and fills the
     pending entry: the finalization's vt_rx_load (node/voter.tl vt_fin_ovl's xe_kept_own) and any
     import (xe_nb.tl xe_block_begin), through x4_kown; the next block's hot segment waits for the
     answer itself, as before (x4_drain, ahead of x4_hot), and the real seal fills the entry when no
     block followed (xe_pp_roots);
   - a dropped block's pending entry is dropped (vt_rx_unfill), so its receipts come from executing it
     again, as before.
   So Z's roots for block N run while L finishes N's post, returns, finalizes N - 1 and selects and
   executes N + 1's hot segment, and the real seal of N finds Z's answer kept. The waits that are
   left are in pp_zw_us (x4_l_dwus: x4_kown's for KDONE, x4_drain's for the answer, x4_ans's) and
   counted in RESULT x4_kw and x4_drw.
   The design's text as written before it was built follows.

   The design: xe plugs into pipe.tl's build-provider hook (xe_pp_build, W3's) as
   the build of pp_propose's steps b and c: xe_sel_take and xe_exec_run on the parent (b) or on d'_N (c),
   with imp_b_defer set so imp_execute posts r3's close (pp_st_defer) instead of waiting. The store half
   is the in-memory node's r3 deferral behind pp_st_* (disk3's is state_disk3_pipe.tl). pipe.tl keeps what
   it already does: the BLOCKHASH and EIP-2935 guards, the provisional digest and its rename, drops,
   restarts, typestate and the per-stage budgets. TL_XE_DEFER stays off until W3 moves the build off the
   validator thread; then the one switch is TL_PIPE=1 on a STATE_FILES=xe build.

   **The provisional seal takes no root.** The retired branch roots/xe-defer-x4 (27709e9f, its own copy
   of pp_propose's steps, Hand runs) took r3's wait to ~0 (L's r3 sleep had been 29-30% of its time), yet
   landed fell 10-12%: its provisional seal still waited for Z's receipts root (1.1-1.3 us/tx, 10-12% of
   L's time), which r3's wait had hidden, and a shorter call bought a longer cadence wait. So for xe the
   provisional digest d'_N is computed over a header with no state, receipts or transactions root (it is
   only a name for the candidate and overlay until the real seal), and every root joins at the real seal
   (step 4): r3's root N, Z's receipts root, bloom and kept receipts, and with TL_XE_RSEAL=1 Z's
   transactions root and list. pipe.tl's step b computes the receipts and transactions roots at once
   today; xe's provider needs a flag that leaves them to the real seal (W3's hook). Step 1's list in
   Z's buffer is what the real seal then wraps, double-buffered (step 2) because N's list stays there
   while Z builds N + 1's.

   What step 3 is for: on main at 150k (TL_XE=4, tip20, bench box, N=3) L is on CPU 55-57% of the time,
   waits for r3's roots 24-26% and is idle 15-16% (psamp's serial-thread samples). Step 1 leaves that
   wait as it is (it shortens L's CPU after the root); step 3 removes it. scripts/engine/xe_rseal_ab.sh
   show prints the same split per row (on_cpu, r3_wait, idle), so both steps are judged the same way.
4. **The seal as a stage.** With roots deferred, N's real seal (pp_attach and pp_seal: root N, Z's roots
   and list, the header, the digest) runs in the seal stage's process, which waits on the roots stage's
   done word for N (xsg_wait_done) while L executes N + 1; L reads d_N from the stage's output area at its
   next call. The candidate keep, ovl_seal, vt_rx_save and the overlay rename stay with the state owner
   (CONS's block store and consensus bookkeeping, SCHED's state owner S).

## 4. Handoff, depth and determinism

- **Block-level handoff**: the stage region (xsg_post, xsg_close, xsg_sealed, xsg_drop; epoch E in slot
  E % 8). Inside a block, anything streamed goes on xq_ rings (xe_ring.tl). Step 1 keeps Z's own control
  page, the same protocol for one stage; Z moves onto an xsg_ slot in step 2.
- **Depth bound**: 2 blocks in flight past the committed head, N rooting and sealing while N + 1
  executes. L waits only when it would post N + 2 with N not sealed (xsg_wait_free at depth 2, not the
  region's 8). pipe.tl itself holds one pending block, which is depth 2.
- **Deterministic**: a block's bytes depend only on its refs (L's selection, in order), the raw bytes and
  the parent; Z and r3 compute functions of those alone. No stage decides anything from timing; a late
  stage only makes L wait. The differential test is the chain with the toggle against the chain without
  it, byte for byte.
- **Placement**: L, Z and r3's producer on L's L3 (r3's workers measured best on L's core or its SMT
  sibling for the inline close: off-core -3.65%, off-CCD -5.5%). With the bench box's CPUS=0-7, CCD0 has L,
  admission and four more cores; Z needs ~0.6 us of CPU a transaction (stage 1's box runs), 0.06 of a core
  at 100k tx/s (est.), so it shares the pool's.

## 5. Failure and fork switch

- Z dies with L (xo_pdeath); L halts (exit 91) when Z died or refused a block, rather than seal a root it
  does not have. With TL_XE_RSEAL=1 a missing list only makes L build the block itself.
- A proposal on another parent, a decoy, a re-proposal: Z's answer and list are per block serial, and a
  list whose serial is not the block's is never used. With deferral, pipe.tl's drop path (pp_st_drop, the
  overlay and the candidate) runs and the dropped block's refs go back to the head of xe's queue
  (xpp_back_all); r3 needs nothing more than the old values streamed again (its tries are canonical).
- Restarts: provisional blocks are never sent, journaled or finalized (pipe.tl), so a kill loses only the
  pending block.

## 6. Toggles

| toggle | default | what |
|---|---|---|
| TL_XE=4 | 3 | Z builds the receipts and the receipts root (stage 1) |
| TL_XE_RSEAL=1 | off | with TL_XE=4: Z's transactions root and list are the seal's; Z on L's L3 |
| TL_XE4_TXR=1 | off | tests: Z's transactions root must equal the seal's (halts otherwise); TL_XE_RSEAL computes it |
| TL_XE4_CANARY=3 | - | test builds: Z flips a bit of the list's first byte, so the chain must differ |
| TL_PIPE=1 | off | with TL_XE >= 3 on a STATE_FILES=xe PIPE_PROPOSE=1 build: xe's leader through node/pipe.tl (step 3), the provisional digest with no root |
| TL_XE_PP_CHECK=1 | off | tests: every provisional header checked rootless (the provisional seal refused otherwise, counted in xpb_bad) |
| TL_XE_PP_CANARY=1, 2, 3 | - | test builds: the real seal's receipts root flipped; the provisional header carries a receipts root; the third state root taken is the one before |
| TL_XE_DEFER | off | stays off; not the path |

## 7. Tests

tests/node/xe_pp/run.sh (step 3; groups xe and val_full), tests/node/xe_x3's inputs but gsn (txg, mix,
memo, decoy, cut, t15, t15mix, cap, noacct, evt, evf, evm, rpl, gcl, gpf, r3, r3mix) on the builder with
node/pipe.tl and r3's roots (FULL_R3=1, TL_FULL_R3=1): the pipelined TL_XE=4 chain, built with the input's
arrivals, imported by the full validator with every root checked; with the whole pool in before the first
block, the chain with TL_PIPE=1 TL_XE_PP_CHECK=1 byte for byte TL_XE=4's without it, in both orders, and
with TL_XE_RSEAL=1 (Z's list used at the real seal, xpb_zrs > 0); on mix with Z 3 ms late; decoys drop
pending blocks (pp_drop > 0) with the chains still identical; on txg and mix the canaries TL_XE_PP_CANARY=1
and 3 change the chain and 2 is refused by TL_XE_PP_CHECK=1 (xpb_bad > 0). With arrivals block by block the chains differ
by design (a block executed ahead takes what arrived by the call before), each still imported.

tests/node/xe_x3/run.sh, every input (txg, mix, memo, decoy, cut, t15, t15mix, cap, noacct, evt, evf, evm,
rpl, r3, r3mix): the chain with TL_XE=4 TL_XE_RSEAL=1 byte for byte TL_XE=4's, so TL_XE=3's, which the
full validator imports with every root checked, with Z's list used (x4_rs > 0); in arrival order too; on
mix with Z 3 ms late on every request; the canary TL_XE4_CANARY=3 changes the chain on txg and mix.

## 8. What other lanes must do

- **W3**: the build-provider hook in pipe.tl (xe_pp_build) and the build off the validator thread; step 3
  is then xe's provider plus the in-memory r3 store half.
- **CONS**: the candidate keep, the overlay's seal and rename, and the receipts' RPC store as the state
  owner's (step 4 takes them off L only once they leave L's process).
- **ROOTS / SCHED**: the write set as r3's one feed from one producer (xr3_), which step 3's deferred
  close posts.
- **Network pipeline lane**: follower verification with a posted root (TL_PIPE_NET's design) for more
  than one validator; until then the pipeline is a lone validator's.
