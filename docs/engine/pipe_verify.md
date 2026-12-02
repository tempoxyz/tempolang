# Pipelined verify on the next leader (TL_PIPE_VERIFY)

Status: built, tested and measured locally, 2026-12-02; off by default. Code: src-tl/xe/xe_glue.tl
(vgl_verify_want, vgl_verify_root, xpv_take_held), src-tl/xe/xe_pipe.tl (xpv_take, the check at the top
of xe_seal_block), src-tl/xe/xe_pv_mem.tl and xe_pv_d3.tl (the store side), node/import.tl (imp_v_post),
node/voter.tl (vt_vr_want, the pending verdict vt_pv), node/propose.tl (pr_at_parent),
node/state_disk3_pipe.tl (the deferral on with TL_PIPE_VERIFY), node/val_glue.tl (node_verify).
Tests: tests/xe/pipe_verify.sh (scripts/test.sh GROUP=xe: xe_pipe_verify, xe_pipe_verify_all,
xe_pipe_verify_neg).

**Result: no win on the bench box, so it stays off.** It works as designed: about two thirds of the
proposals were built under their parent's verify, every one built was proposed, and the parent's root
was already rooted when the build compared it (2 us). But the build now runs on the consensus thread
inside the verify, so the next block's build time moves from the leader's build into the next leader's
verify, and the interval does not fall: landed tx/s -3.3% (noise), per-tx path cost within a few
percent either way. That is what TL_PIPE_NET found on plain disk3 (below). An AWS A/B would show
whether the notarization round it overlaps is worth more there.

## The question

On AWS (4 x c6id.8xlarge, xe over disk3, ~31k transactions a block) a height is serial on the next
leader: the block's delivery (~40 ms), then its verify (~220 ms), then the notarization round, then the
build of the child (~225 ms), which starts only at node_propose, after the notarization. The ideal
overlap, build(n+1) beside verify(n) on two cores, would put the interval near deliver + max(verify,
build) + votes. This note picks the split the code allows today and says what the rest would need.

## What the code allows

1. **The build stays on L.** Admission's pool and ready ring are shared memory under TL_XE_SRC=1
   (xe_src_adm.tl, xe_adm.tl), and a forked build is slow: the PIPE2 lane's forked child built at
   22-23 us/tx against 12.7-13.1 inline, and disk3's persistent build worker (TL_D3_PW) lost 18.4% on
   AWS (netbench_stages.md).
2. **A forked verifier is as slow.** A forked reader (disk3.md sections 12, 14, 15: the build child,
   the verifier workers d3w, the streamed verify's child) executes at 22-27 us/tx of CPU on AWS
   against the validator's 9.5-10.9 us/tx, plus 45-300 ms of claim and dump a block. A verifier that
   takes ~2.3x the in-process verify (~500 ms against ~220 at 31k) gates the proposal later than the
   serial path does, whatever the build does meanwhile.
3. **A claimed write set is not free either.** Building n+1 before n is executed needs n's write set
   from the leader (~400 B/tx, ~12 MB a block, a new tl-to-tl message) and its adoption on L: ovl_load
   took 31-47 ms for 11-15k transactions with the fold (~3 us/tx, disk3.md section 15), ~90 ms at 31k,
   on the critical path. With item 2 that design does not beat the serial path today.
4. **Pending blocks are disk3 overlays.** In the node, d3_xe_attach is never called (only tests call
   it), so xe over disk3 runs its phase 1: xe reads and writes through disk3's journal, and a pending
   block is an overlay slot, not a range of xe's write-set ring. The store already defers a root:
   node/state_disk3_pipe.tl's pp_st_defer posts r3's close of the open block without waiting and
   pp_st_attach takes it later, while the next block executes on the sealed slot (r3 queues the next
   block's writes behind the close).
5. **The in-thread reorder was tried on plain disk3** (TL_PIPE_NET, branch wip/w3-pipe-net, not
   landed): execute N with its state root posted, execute N + 1 on it, then compare N's root and vote.
   It lost 12-13% on AWS against TL_PIPE=1, whose speculative child already built N + 1 after the
   verdict, beside the notarization round, and it built when the next leader was not known yet
   (~1/3 of its builds were never proposed). xe on more than one validator has no speculative build
   at all (xgg_nospec_multi): its build starts at node_propose.

## The split: execute n, build n+1 on it while r3 roots n, then the verdict

On the next leader only, with TL_PIPE_VERIFY=1, when this validator is the known leader of view v + 1
(the early seed elected it: consensus sx_leader), the cadence allows a build, no epoch boundary or
dealer log is near, and n's parent is verified:

1. node_verify(n) runs vt_node_verify as today, except that the import of n (node/import.tl, the
   last block of the verification only) checks everything but the state root: transactions root,
   senders, every transaction, gas used, receipts root and bloom. Its state root is left posted
   (imp_v_post), and the block is not marked verified (vt_at leaves it VtSt.Have).
2. The glue posts r3's close of n (xpv_st_defer: disk3's pp_st_defer, no wait; the in-memory state
   roots it at once) and seals n's overlay under n's digest (vt_settle). n is now a pending verdict:
   vt_pv names it, and until the verdict
   - vt_node_verify answers 2 (pending) for it, never 1, so the overlay shortcut (ovl_has == 1 means
     executed) cannot make it verified;
   - pr_at_parent accepts it as the parent of the build in progress, and only that build.
3. xe builds n + 1 on n for view v + 1 (xg_propose: selection, the hot segment on the kernel, the
   rest, receipts and roots) while r3's workers root n. At the top of n + 1's seal the build takes n's
   root (xpv_take) and compares it with n's header. Equal: n + 1 is sealed and held for view v + 1.
   Not equal: n + 1 is never sealed (its refs go back to xe's queue, the state rewinds).
4. The verdict: equal roots mark n verified and node_verify returns 1 (the notarize vote goes out);
   otherwise n is invalid (code 27, E_STATE_ROOT, its overlay dropped, the x3 cache unkept) and
   node_verify returns 0, with the X line and the XV line the plain path prints (x3v_late_refuse). A
   build that stopped before its seal takes the root and compares it after; a deferral the store
   refuses roots n at once, as today.
5. node_propose(parent n, view v + 1) returns the held block (kept in JOURNAL.cand first, as every
   proposal). Any other parent or view drops it, and its refs come back at the next finalization poll
   as for any block that never finalizes.

Each pipelined verify prints `PV <view> <number> go= ok= nt= pre_ms= wait_us= v_us=` and running
totals (go_n, now_n, built, used, bad, drop); the XP line adds pv=1 for a held block proposed (only
with the switch on). TL_PIPE_VERIFY=2, for tests, builds under every peer block's verify whoever leads
and whatever the cadence; a validator running the faulty-leader canary (TL_XE_CANARY=1, a CANARIES=1
build) never builds under a verify, so its faulty block is the one it proposes.

Safety: n + 1 is proposed only after this validator's own valid verdict on n and after n's
notarization (node_propose runs only then). Nothing new goes on the wire: the vote, the digest and the
block bytes are the ones the serial path makes from the same transactions, so Rust peers see nothing
different, and with the switch off no code path changes.

## Checks

- tests/xe/pipe_verify.sh over tests/xe/multi.sh's network, all of multi.sh's checks holding (one
  digest per height, the same chain over the four RPCs, every transfer included, the full validator
  importing the chain with every root checked): TL_PIPE_VERIFY=1 with xe's verify (32 blocks built
  under a verify, 28 proposed, none refused); =2 through the generic import (375 built, 100 proposed);
  =2 with NEG=1, the faulty leader (a wrong state root): each of the other three built its next block
  on the faulty block, refused it at the compare and dropped what it built (PV go=1 ok=0 nt=0, XV code
  27, X code 27), and the chain checks hold.
- Switch off, byte-identical: the offline builder's chain through xe's pipeline (scripts/node-build/
  bench.sh XE_PIPE=1 XE=3 TXG=1 TS0=1796000000, 32,000 transactions in 3 blocks) is the same bytes
  (chain.hashes and chain.raw, cmp) built from main and from this branch, and each tree's xe validator
  imports it all_ok.

## Measured, bench box

One m4-metal-large (EPYC 9254, AMS), ab.sh landed, N=3 interleaved, both arms the same commit
(a22e283a6, this change rebased on main 99ef35108), STATE_FILES=xe XE_COLD=disk3, 4 validators on CPUs
0-39, blast on 40-47, MIX "0 0 0 0 1" with FEE_TOKEN 0x20c0..00 at 80k offered (~48-50k sent), genesis
gas limit 1.7e9, ENV TL_XE=3 TL_XE_SRC=0 TL_PIPE=0 TL_D3_XE=1 VXLOG=1, arm b adding TL_PIPE_VERIFY=1. All
six runs conflicts=0 fail=0. The box is intake-bound (each mempool process ~0.95 cores), so blocks
are small and landed tx/s follows intake; the per-height split is what this change moves.

| run | landed tx/s | txs a block | interval | build | propagate | queued | verify | rest |
|---|---|---|---|---|---|---|---|---|
| a0 (off) | 40,939 | 4,224 | 103.1 | 40.4 | 11.3 | 9.9 | 27.4 | 18.5 |
| a1 (off) | 42,047 | 5,090 | 121.7 | 51.2 | 14.7 | 8.3 | 31.3 | 17.4 |
| a2 (off) | 38,865 | 4,003 | 103.5 | 37.6 | 12.4 | 8.3 | 26.2 | 19.5 |
| b0 (on) | 42,098 | 4,698 | 111.0 | 18.5 | 11.4 | 39.3 | 26.7 | 19.8 |
| b1 (on) | 38,038 | 3,409 | 89.5 | 12.8 | 12.9 | 33.0 | 22.2 | 19.4 |
| b2 (on) | 37,750 | 3,445 | 91.0 | 12.8 | 9.0 | 30.0 | 20.3 | 22.3 |

(ms, means over the window's heights, scripts/netbench/stages.py's critical path: interval = build +
send + propagate + queued + verify + rest; with the switch on the build under the parent's verify
counts in the next leader's queued, since its vx line follows the verdict.) Landed tx/s: 40,617 against
39,295 (-3.3%, 95% interval [-7,757, 5,113], noise). Interval per 1,000 transactions a block: 24.4 /
23.9 / 25.9 ms off, 23.6 / 26.3 / 26.4 on. With the switch on, 378 / 453 / 448 verifies a run built
the next block (of 566 / 705 / 677 proposals), every one with the root deferred (go=1) and every one
built proposed; the build under the verify took 32-40 ms on 4.6-5.9k transactions, and the parent's
root waited 2.0-2.1 us at the compare: r3 had rooted it during the build.

So the leader's build leaves its own path (40-51 -> 13-19 ms) and lands in the next leader's verify
(queued 8-10 -> 30-39 ms): the build still runs on the consensus thread, after the execution of the
parent, and the only wait it overlaps (the parent's root) was already short. The notarization round
(rest) does not shrink either: it is the consensus thread's own message handling after the verdict,
not a wait for the other validators.

## What would give the two-core overlap

The leader's write set shipped to the next leader (tl-to-tl) and adopted at well under 1 us/tx, plus
a verifier as fast as the in-process one (a persistent forked reader with warm page tables and its own
x3 cache, or the verify spread over several workers). Neither holds today (items 2 and 3). On AWS the
notarization round and the parent's root wait are larger than on loopback; the A/B there is
--tl.env TL_PIPE_VERIFY=0 against --tl.env TL_PIPE_VERIFY=1.
