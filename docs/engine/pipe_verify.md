# Pipelined verify on the next leader (TL_PIPE_VERIFY)

Status: design and first build, 2026-12-02, branch wip/pipe-verify. Off by default.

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
2. The glue posts r3's close of n (pp_st_defer: no wait) and seals n's overlay under n's digest
   (vt_settle). n is now a pending verdict: vt_pv names it, and until the verdict
   - vt_node_verify answers 2 (pending) for it, never 1, so the overlay shortcut (ovl_has == 1 means
     executed) cannot make it verified;
   - pr_at_parent accepts it as the parent of the build in progress, and only that build.
3. xe builds n + 1 on n for view v + 1 (xg_propose: selection, the hot segment on the kernel, the
   rest, receipts and roots) while r3's workers root n. Between n + 1's execution and its seal the
   build takes n's root (pp_st_attach) and compares it with n's header. Equal: n + 1 is sealed and
   held for view v + 1. Not equal: n + 1 is not sealed (its refs go back to xe's queue, the state
   rewinds, the x3 cache is dropped).
4. The verdict: equal roots mark n verified and node_verify returns 1 (the notarize vote goes out);
   otherwise n is invalid (code 27, E_STATE_ROOT, its overlay dropped) and node_verify returns 0, with
   the X line and an XV line as the plain path prints. A build that failed before the compare takes
   the root and compares it after; a deferral the store refuses roots n at once, as today.
5. node_propose(parent n, view v + 1) returns the held block (kept in JOURNAL.cand first, as every
   proposal). Any other parent or view drops it, and its refs come back at the next finalization poll
   as for any block that never finalizes.

Safety: n + 1 is proposed only after this validator's own valid verdict on n and after n's
notarization (node_propose runs only then). Nothing new goes on the wire: the vote, the digest and the
block bytes are the ones the serial path makes from the same transactions, so Rust peers see nothing
different, and with the switch off no code path changes.

What it overlaps: r3's root of n and the notarization round with n + 1's selection and execution. What
it costs: this validator's vote for n leaves after n + 1's execution, not after n's root (the leader
and the other two validators still make the quorum of three).

## What would give the two-core overlap

The leader's write set shipped to the next leader (tl-to-tl) and adopted at well under 1 us/tx, plus
a verifier as fast as the in-process one (a persistent forked reader with warm page tables and its own
x3 cache, or the verify spread over several workers). Neither holds today (items 2 and 3).

## Checks

- tests/xe/multi.sh plain, VERIFY=1 and NEG=1 with TL_PIPE_VERIFY=1 in VAL_ENV; NEG=1 is the faulty
  leader: its block's state root is wrong, so the next leader drops its n + 1 and refuses n, and the
  chain checks hold.
- With the switch off: the same chains byte for byte (the offline builder's chain and the follower's
  replay of it, cmp against main).
- Local: ab.sh landed, 4 validators, the switch off against on, N=3, same box and commit.
