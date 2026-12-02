# State machines in the validator pipeline: follower import, voter and consensus tables, resolver

docs/STATE_MACHINES.md is the inventory of the node and xe (transactions, xe stage handoffs, blocks and consensus, roots and the state seam, xe modes); docs/engine/disk3_states.md is disk3's. This page covers what they leave out (the follower's block import, the voter's deferred seal and speculative build, the resolver's backfill, the run-phase flags) and summarizes the machines they share with it, with the conversions landed so far.

Every protocol the validator and the follower step through, the states it
holds, who moves it and what must hold. A machine is **explicit** when tl0c
rejects an illegal step (a session, a sealed or minted type, `@after`,
`@effect`, an enum's exhaustive match); it is **implicit** while its state is
a plain u64, a flag, a zero-means-none field, an env-var mode or an order the
code keeps by convention. docs/TYPESTATE.md lists the explicit ones and the
bug each keeps out; this document is the worklist for the rest, and each
section below says how it becomes explicit and at what cost.

Owners are the process or thread that runs the transition:

| owner | what it is |
|---|---|
| cons | the validator's consensus thread (drivers/sx_validator.tl, consensus/simplex.tl handlers) |
| voter | node/voter.tl and node/val_glue.tl hooks, called from cons |
| build | the build child (node/propose.tl pr_fork, FxChild) or the in-process builder |
| L / xe roles | xe's leader and role processes (src-tl/xe) |
| fol | the follower's main loop (drivers/node_follow.tl do_block) |
| worker | forked helpers: Y sender workers, TL_PAR/TL_PARX workers, vpx/fpx persistent workers, the async root verifier |
| net | the network poll (net/resolver.tl, net/dpeers.tl, net/p2p_fetch.tl) |

The target syntax is tl0c's `machine` declaration (tl0c/machine.tl): a
place typed by a machine holds only its variants (261), is moved only along a
declared edge (262, flow-sensitive), is read only by `==`, `!=` or `match`
(263), and a function can require a state at its call (`@state(place, M.A)`,
264). Checks are erased, so a conversion is byte-identical. Each machine below
is written in that syntax. machine.tl is on main: the conversions landed so
far are listed under "Machines landed", and the rest stays guarded by the
DST and run-time checks this document names.

## Summary

| # | machine | where | owner | status |
|---|---|---|---|---|
| 1 | follower block import | drivers/node_follow.tl do_block, node/import.tl | fol | **cursor `machine ImpReach`** (imp_exec_reached); verdict triples and the commit/abort range rule implicit |
| 2 | sender hints and facts | node/import.tl imp_hint*, node/handler.tl hd_hx_fill | fol, voter, worker | **`@after(recover_sender)` on hd_hx_fill**; the hint hand-off implicit |
| 3 | xe verify cache | xe/xe_x3.tl, xe/xe_x3v.tl | L, voter | **order explicit (`@after`: x3_arm_on, x3_sealed, xe_vfy_end); `machine X3Live`, `X3Arm`, `X3Jset`**; x3_valid still a flag |
| 4 | consensus certification | consensus/simplex.tl sv_certify | cons | implicit (0/1/2/3 table) |
| 5 | proposal verification | consensus/simplex.tl sp_ver | cons | implicit (0/1/2/3 table) |
| 6 | finalization report | consensus/simplex.tl sv_rep, sx_reported | cons | implicit (order by convention) |
| 7 | view certificates | consensus/simplex.tl sv_cnotar, sv_cnull, sv_cfin | cons | implicit (write-once by guard) |
| 8 | voter deferred seal | node/voter.tl vt_ds | voter | **`machine VtDs`** |
| 9 | verify context check | node/voter.tl vt_ctx_on | voter | implicit (set/clear pair) |
| 10 | speculative build | node/val_glue.tl vg_spec, vg_sp_pend | voter, build | implicit |
| 11 | pending finalization | node/val_glue.tl vg_pfin_on, vg_sy_later | voter | implicit |
| 12 | validator run phase | val_glue.tl vg_anchored, vg_inrun; sx_validator.tl vd_was_player, vd_gone | voter, cons | implicit (monotone flags) |
| 13 | backfill request | net/resolver.tl rv_bf_st | net | **`machine RvBf`** |
| 14 | mempool entry | node/mempool.tl mp_st (enum MpState) and side arrays | voter, build, worker | enum values only; transitions unchecked |
| 15 | deferred state root | node/import.tl imp_root_deferred, imp_root_every | fol, worker | DefRoot covers the bad path only |
| 16 | pipelined root (TL_PIPE) | node/state_disk3_pipe.tl d3p_*, node/pipe_st_full.tl ppf_num | voter, build | implicit (blk, have, stale) |
| 17 | async root verifier | store/trie_async.tl ta_on, ta_stale | fol, worker | implicit |
| 18 | pipelined verifier fork | drivers/node_follow.tl pipe_fork, pipe_child | fol | implicit |
| 19 | persistent workers | node/fpx.tl, node/vpx.tl, import.tl imp_px_on | fol, voter, worker | worker pids explicit (PxWorker); modes implicit |

disk3 and its xe seam (the stager, r3, the v2 store) have their own inventory, docs/engine/disk3_states.md; this one covers the rest of the pipeline.

Already explicit and not repeated here: BlockPipe, Build, FxChild, RcWorker,
PxWorker, YsWorker, DefRoot, RootOk/AllOkN, VtSlot, VtLink, SvNotar/SvNull/SvFin,
SxParentOk, RvWant, SyRun, DwPeer, PfPeer, TxJournal, SenderOk, TsOk, XqBatch,
XnChild, XnEpoch/XnBlock, X4Fin, GasReady, V2MJob (docs/TYPESTATE.md).

## 1. Follower block import (the reference conversion)

do_block runs one block through fixed stages; `imp_st_mark` names them for
tracing (import.tl ST_IO .. ST_SNAP) and `imp_exec_reached` (import.tl) is the
cursor the verdicts read.

    machine ImpReach { None, Senders = 1, Executed = 2, Rooted = 3;
        None -> Senders; Senders -> Executed; Executed -> Rooted;
        * -> None; }
    var imp_exec_reached: ImpReach;

| step | function | owner | effect |
|---|---|---|---|
| decode | dec_field (node_follow.tl do_block) | fol | a decode or length error prints w(22) and returns: no header, body, execution or commit |
| header | imp_header_alone, imp_header_parent (only when linked) | fol | `first` = first error |
| body | imp_body: tx root (imp_tx_root_checked 0 -> 1) | fol | |
| hand-off | fpx_hand, only when `first == 0` | fol -> worker | the persistent workers take the block |
| senders | imp_execute1's sender loop: None -> Senders | fol, worker | |
| execute | imp_execute1: Senders -> Executed | fol | executed even when the header or body failed (the verdicts print every stage) |
| roots | receipts, bloom, state root: Executed -> Rooted, or the root deferred (imp_root_deferred = 1) | fol | |
| commit | state_commit when e == 0 or e == UnavStateRoot; state_abort when e <= 100 or e >= 107; neither for 101..106 | fol | the same rule is copied in drivers/node_import.tl |
| ship | ta_stale = 1, then ta_ship | fol -> worker | only after the commit |
| advance | imp_advance, fol_ring_save | fol | after the commit or abort, never before |

Invariants: the cursor is monotone within a block and reset at imp_execute1's
entry (and by imp_execute when a late sender error from imp_px_senders
overrides e; voter.tl forces and restores it around a re-execution); Rooted
only when gas, receipts, bloom and (unless deferred) the state root matched;
commit never precedes the state-root verdict; ta_stale is set before every
ta_ship (#428); all_ok counts a block only through fol_all_ok with a checked
RootOk (explicit).

How it becomes explicit: `ImpReach` above for the cursor (its writers at
import.tl's six sites and voter.tl's restore are the only stores); the verdict
words (hdr_v .. state_v: 0 ok, 1 bad, 2 not reached) as `enum Verdict`; and
the commit rule as one sealed verdict, `sealed ImpCommit = imp_commit_ok;`,
which state_commit takes as a ghost (a code change unless the predicate is
inlined: needs the ELF compared, else an A/B).

## 2. Sender hints and recovery facts

`imp_hint`, `imp_hx` and their counts `imp_hint_n`, `imp_hx_n` hand a
block's recovered senders from whoever found them (Y workers through ys_take,
the N line, fpx_hand, the voter's vt_mempool_hints) to imp_execute1, which uses
them only when the count equals the block's transaction count, then clears
them (and do_block clears them again). Per transaction, byte 0 of a hint is
0 when 20 sender bytes follow.

recover_sender leaves the signature's parse in global scratch (sg_user,
sg_type, sh_recid, sh_r, sh_s, sh_hash, the key id); hd_hx_fill reads it,
so it is valid only right after a successful recover_sender of the same
transaction.

- **Explicit now:** hd_hx_fill is `@after(recover_sender)` (132 for a fill
  with no recovery before it on some path).
- Implicit: the hint's block (only the count is checked; the voter also
  compares vt_hint_d). A minted `unit HintsFor = imp_hint_take;` taken by
  imp_execute1 is the zero-cost form; a session token cannot live in the
  globals (122).

## 3. xe verify cache

The cache is xe's arenas holding the post-state of block `x3_tag`
(`x3_valid` = 1). A proposal (L) or a peer block's verification (voter
vt_apply) keeps it only while `x3_live` = 1.

    machine X3Live { Off, Live = 1; Off -> Live; Live -> Off; }
    machine X3Arm  { Off, Armed = 1; Off -> Armed; Armed -> Off; }
    machine X3Jset { Off, Set = 1; Off -> Set; Set -> Off; }

| step | function | owner | effect |
|---|---|---|---|
| hot | x3_hot (proposal) or x3v_hot (verify) | L, voter | valid = 0 (the cache follows this block now), live = 1; a parent other than x3_tag drops the cache (new epoch) |
| arm | x3_arm_on (proposal), xe_vfy_begin's arm (verify) | L, voter | arm = live |
| write | xe_hot_put in the import | L, voter | arm 1 -> 0 (one-shot), jset = 1 (journal mark x3_jm); a verifier facts mismatch sets live = 0 |
| disarm | x3_arm_off | L | arm = 0 |
| follow | x3_after -> x3_after1 (proposal), xe_vfy_end -> x3_after1 (verify) | L, voter | needs live, ok and jset; else live = 0; the ring slots the block wrote are synced and their accounts invalidated |
| seal | x3_sealed (proposal), xe_vfy_end (verify) | L, voter | valid = 1 and tag = digest iff live and ok; live = 0 |

Invariants: arm is never 1 while live is 0; jset implies the arm was consumed;
valid = 1 implies live = 0; x3_hot is never entered with live = 1; x3_after1
runs between the execution and the seal on every path; x3_vm (verifier) is 1
only without xe_x4, TL_PAR workers, imp_rq, imp_wb_tx, imp_build or imp_pa_on.

- **Explicit now (`@after`, no code):** x3_arm_on after x3_hot, x3_sealed
  after x3_after, xe_vfy_end after xe_vfy_begin.
- Implicit: the four flags. With machine.tl: the three machines above, and
  `@state(x3_live, X3Live.Off)` on x3_hot.

## 4. Consensus certification (sv_certify)

Per view slot: whether the application certified the view's notarized
proposal.

    machine SxCert { None, Ok = 1, Pending = 2, Refused = 3;
        None -> Ok | Pending | Refused; Pending -> Ok | Pending | Refused;
        * -> None; }
    var sv_certify: [SxCert; 256];

Owner cons: simplex.tl's round after a notarization asks sx_node_certify
(voter vt_node_certify) while None or Pending (1 = Ok, 0 = Refused, else
Pending); sx_slot_clear resets a reused slot. Reads: our finalize only at Ok,
with no own nullify and no equivocation; our nullify at Refused; leaving the
view waits while Pending and no finalization certificate. Passive instances
never write. Invariant: Ok and Refused are terminal until the slot is cleared
(262 for any other store).

## 5. Proposal verification (sp_ver)

Per proposal: the verify verdict, sp_ver[slot * SX_P + k].

    machine SxVer { None, Ok = 1, Pending = 2, Bad = 3;
        None -> Ok | Pending | Bad; Pending -> Ok | Pending | Bad;
        * -> None; }

Owner cons: sx_try_notarize asks sx_node_verify (after SxParentOk) while None
or Pending; sx_try_propose sets our own build to Ok without a verify (the one
site that skips it). Our notarize only at Ok; Bad is terminal.

## 6. Finalization report (sv_rep, sx_reported)

0 not reported, 1 reported; sx_report walks a stack so ancestors are
reported before descendants, once per slot, only with a finalization
certificate (sv_cfin != 0). Owner cons. Explicit form: `machine SxRep { No,
Yes = 1; No -> Yes; * -> No; }` with `@state(sv_cfin, ..)` not expressible
(a value, not a machine): the ancestor order stays a DST property
(simplex_dst, sx_mc).

## 7. View certificates (sv_cnotar, sv_cnull, sv_cfin)

cnotar and cfin: 0 none, k + 1 the proposal; cnull 0/1. Write-once (each
store is under `== 0`), and cfin set implies cnotar set for the same k.
Owner cons (sx_on_vote tallies, sx_on_cert). machine.tl v1 has no
"k + 1" payload variant; until then a value-carrying machine is a gap
(below).

## 8. Voter deferred seal (vt_ds)

0 nothing open, 1 a verified block executed on the state and not sealed yet
(the seal runs after our vote, at the next hook). 0 -> 1 in vt_at when the
last link verifies and vt_ds_want; 1 -> 0 in vt_settle, which every reader of
the state calls first (vt_node_verify, the val_glue hooks through vg_dl_run
and its VtSite reasons, vt_at, vt_node_finalized). Invariants: at most one
open block; no state read, execution or rewind while open except through
vt_settle; a slot gone at settle counts vt_n_dsfail and seals nothing.

    machine VtDs { None, Open = 1; None -> Open; Open -> None; }
    @state(vt_ds, VtDs.None) on every state reader

This is seal-after-vote (the cross-machine order machine.tl v1 leaves to
`@state` contracts).

## 9. Verify context check (vt_ctx_on)

val_glue's node_verify sets vt_ctx_on and the context (epoch, view, parent
view, leader) around one vt_node_verify and clears it after; the verify reads
it in check_ctx. Invariant: cleared on every return. A session with a ghost
token (`-> CtxOn by vt_ctx_set; CtxOn -> by vt_ctx_clear;`) makes a missed
clear 124 at no cost once the set and clear are functions.

## 10. Speculative build (vg_spec, vg_sp_pend)

vg_spec is a mode (0 off, 1 in-process, 2 forked child). vg_sp_pend 0 -> 1
in vg_spec_want (after a verify == 1 or our own build, skipped for a view at
or below vg_sp_pview in the same epoch); 1 -> 0 at vg_spec_run (back to 1 if
the cadence is not due); vg_spec_cut reaps the child (FxChild, explicit).
Invariants: wanted only for a verified digest; vg_sp_par not overwritten while
a child reads it; none near the epoch's end.

## 11. Pending finalization (vg_pfin_on, vg_sy_later)

None, Pending (a finalized digest whose bytes are not read yet), Later (a
later epoch's finalization seen). Pending -> None in vg_try_fin once the tip
covers it; a newer finalization replaces an older pending one.

## 12. Validator run phase

vg_anchored (set once the anchor is applied) before vg_inrun (serving);
vd_was_player before vd_gone (removed from the committee). All monotone:
never back to 0. `machine VgPhase { Boot, Anchored = 1, Running = 2; Boot ->
Anchored; Anchored -> Running; }` replaces two flags only if the readers'
tests are rewritten (a code change), so the zero-cost form is one machine
per flag with no edge back.

## 13. Backfill request (rv_bf_st)

0 idle or scanning, 1 a height wanted, 2 request sent, 3 response cert-checked.
0 -> 1 rv_bf_next_req; 1 -> 2 after rv_send (rv_bf_dl set); 2 -> 1 rv_bf_fail
(timeout, error answer, bad certificate); 1 -> 0 when every peer was tried;
2 -> 3 in rv_on_msg for the matching request id and peer; 3 -> 0 rv_bf_store;
3 -> 1 rv_bf_reject. Owner net. Store and reject need 3 (run-time guards today).

    machine RvBf { Idle, Want = 1, Sent = 2, Checked = 3;
        Idle -> Want; Want -> Sent | Idle; Sent -> Want | Checked;
        Checked -> Idle | Want; }

## 14. Mempool entry (mp_st)

`enum MpState { Free, New, Ok }`: Free -> New in mp_add, New -> Ok in
admission (admok.tl) and classification (propose.tl), any -> Free on removal.
Side arrays carry more state: pr_hf (classified under fork + 1, 0 none),
pr_hs (a sender hint), pr_eln (lane + 1), rcw_jp / rcw_state (0 none, 1 done, 2
with a recovery worker). Invariants: Ok implies decoded and pr_hf set; an
entry with a worker (rcw_state 2) is not touched by the builder; Ok under an
old fork is reclassified. The enum checks values; machine.tl adds the edges
(Ok never back to New).

## 15. Deferred state root (imp_root_deferred, imp_root_every)

every: 0 or 1 checks each block, N > 1 only blocks with number % N == 0.
deferred: 1 when a block committed with no state-root compare (then
imp_p_state_root is not real). Set in imp_execute1's tail; cleared by a full
compare and by root_settle; the persistent workers force it to 1 and restore
it; the pipelined verifier's child sets every = 0. Invariants: no reader of
imp_p_state_root while deferred; root_settle before a snapshot, EOF or
shipping; a worker's forced value restored. DefRoot covers only the bad path.

## 16. Pipelined root under TL_PIPE (d3p, ppf_num)

(d3p_blk, d3p_have, d3p_stale): None -> Deferred (pp_st_defer: in a block,
nothing pending, the root not computed) -> Collected (d3p_take, have = 1) ->
attached and cleared (pp_st_attach, which must name exactly the pending
block, else 9); Deferred or Collected -> Stale when the block is written after
its close (d3p_wrote), cleared with 9; any -> None by pp_st_drop or d3p_gone.
ppf_num (the in-memory store) is the same with number + 1. Invariants: a stale
close's root is never used; one pending at a time; settled before an r3
restart or 32 closes past (r3 keeps 64). The BlockPipe session's Posted
token is the caller's side; the store's side is implicit.

## 17. Async root verifier (ta_*)

ta_on 0 -> 1 ta_start, 1 -> 0 ta_finish; ta_stale 0 -> 1 before the first
ta_ship, never cleared (the executor's own tries are not read again);
ta_bad 0 ok, 1 count mismatch, 2 receipts mismatch, else the verifier's code.
Invariant: ta_finish only after ta_flush.

## 18. Pipelined verifier fork (pipe_fork)

The executor (pipe_every != 0) forks a verifier at a block that is all ok
with its root checked; the child (pipe_child = 1) never forks again and zeroes
every per-run counter; pipe_reap and pipe_end end it. A parked-child session
like YsWorker (`-> PvLive by pipe_fork; ... parks; drain; outlives;`) is the
zero-cost form.

## 19. Persistent workers (fpx, vpx, imp_px_on)

imp_px_on: 0 serial, 1 per-block or persistent workers, 2 TL_PARX. fpx_hand
moves the follower's workers between not ready, serial (hot == 2), stopped
with a cool-down of 8 blocks, restarted after a mirror mismatch, and started.
Per transaction, PX_HDR (0 pending, 1 record, 2 run here, 3 sender failed) is
published through shared memory: machine.tl v1 has no shared mapping words,
so it stays a DST and run-time property.

## Machines landed

Each conversion keeps the place a u64 and its states the old numbers.
Where tl0c could not follow the code as it was, a guard was added (the
code column), so the ELFs changed and the change was measured with an A/B.

| machine | place | edges as declared | code | bugrev |
|---|---|---|---|---|
| ImpReach | node/import.tl imp_exec_reached | None -> Senders -> Executed -> Rooted, * -> None | the Executed and Rooted steps are guarded (state_begin_block's and the execution's calls may store it as far as tl0c sees); copies go through imp_reach_word, restores through imp_reach_set (val_rpc.tl's shared copy, voter.tl's receipts ring and re-execution) | machine_imp_reach_skip |
| NpHs | net/peers.tl np_hst (a pending peer slot's handshake stage) | Key -> Syn -> Ack, * -> Key | np_hwant inlined (it took the stage as a copy: 263) | machine_np_hs_skip_syn |
| RvBf | net/resolver.tl rv_bf_st | as section 13, plus Want -> Want (the scan's loop) | Sent only from Want (rv_send's calls may store it); `@state(rv_bf_st, RvBf.Sent \| RvBf.Checked)` on rv_bf_fail | machine_rv_bf_store_sent |
| VtDs | node/voter.tl vt_ds | None -> Open -> None | vt_at opens a block only with none open | machine_vt_ds_reopen |
| X3Live | xe/xe_x3.tl x3_live | Off -> Live, * -> Off | x3v_hot keeps only an unkept cache; `@state(x3_live, X3Live.Off)` on x3_keep0 and x3v_begin | machine_x3_live_rekeep |
| X3Arm | xe/xe_x3.tl x3_arm | Off -> Armed, Armed -> Armed (a retried execution), * -> Off | x3_arm_on branches on x3_live (it was a copy: 263) | machine_x3_arm_copy (261: every edge is legal) |
| X3Jset | xe/xe_x3.tl x3_jset | Off -> Set, * -> Off | xe_hot_put marks once | machine_x3_jset_twice |
| XsaGos | xe/xe_src_adm.tl xsa_gos (TL_XE_GOSSIP, read once) | Unread -> Off -> On | none: byte-identical | machine_xsa_gos_reread |
| XinRole | xe/xe_in.tl xin_role (this process's intake role) | None -> Lead \| Worker, * -> Adm (admission's own process, whatever its parent held), * -> None (refck_xein's reset, which plays every role in one process) | none: byte-identical; refck_xein's rfxi_role stores through an if chain | machine_xin_role_retake |
| X3vOn | xe/xe_x3v.tl x3v_on (xe's verify switch, read once) | Unread -> Off -> On | none: byte-identical | machine_x3v_on_reread |
| X3vLz | xe/xe_x3v.tl x3v_lz (peer blocks kept as their bytes, read once) | Unread -> Off -> On | none: byte-identical | machine_x3v_lz_reread |

Not converted: the verdict words (hdr_v .. state_v in do_block) are values,
computed with arithmetic and passed to verdict(), not a place's state.
SxCert (sv_certify) and SxVer (sp_ver): the node hooks (sx_node_certify,
sx_node_verify) reach simplex's slot stores in tl0c's call graph, so the
verdict stored after a hook may follow any state, which is 262 for every
edge the tables above leave out. The fix is a guard after the hook, a
behaviour choice for consensus that is left to its owner.

## Fusion candidates

Where adjacent transitions touch the same record separately (each walk is a
candidate to fuse once its machine is explicit):

1. **Decode and sender lookup: mostly done.** imp_body's imp_list_root
   still re-encodes every transaction for the tx root, but the sender loop
   no longer decodes the records again: a block's transactions stay their
   bytes (FieldKind.TxL, node/codec.tl dec_lazy) until dec_txl reads one,
   and the senders come recovered from the Y sender workers (ys_take) or
   the voter's mempool hints, so imp_execute1 recovers only those missing.
   What is left is the tx root's walk and hd_hx_fill's second parse of a
   signature recover_sender read.
2. **Verify execution and root: not on the default path.** The default
   validator compares the state root once, in imp_execute1's tail; the
   deferred seal (8) saves the receipts and seals the overlay at the next
   hook without computing a root again. The second collection is the
   TL_PIPE store's settle (16), only in PIPE_PROPOSE=1 builds run with
   TL_PIPE=1.
3. **Seal and vote: under 1 us a block.** pp_propose's provisional seal,
   pp_st_attach, the real seal, the digest rename and the candidate append
   each copy the header and digest, and the round's certify does a second
   vt_find for the digest sx_try_notarize verified: per-block copies and
   one lookup, under 1 us together, so fusing them buys nothing measurable.

## Compiler gaps

What the conversions above need that tl0c does not have yet:

- **Value-carrying variants**: a place holding "none or proposal k + 1"
  (sv_cnotar, sv_cfin, d3p_blk, ppf_num, pr_eln) is a machine whose
  non-zero states carry a number.
- **Machines over shared mapping words**: PX_HDR, the pool's command and done
  words, imp_px_need: state another process writes.
- **Per-role writers**: only the owner (cons, fol, a worker role) may move a
  machine; today an `@effect` per machine approximates it.
- **Cross-machine order**: seal only after vote (8), commit only after the
  root verdict (1), ship only after ta_stale (17): `@state` contracts on the
  steps, which v1 checks per call, not per path across calls.
- **Tokens in globals**: a session's token cannot live in a global (122), so a
  machine whose state is process-wide (vt_ds, x3_live, imp_root_deferred)
  needs the machine form rather than a session.
