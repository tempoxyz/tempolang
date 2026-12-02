# Building block n + 1 on block n's leader

Status: design proposal, 2026-12-02, for review before anything is built. Nothing here is implemented.

## The question

On a 4-validator network (4 x c6id.8xlarge, xe over disk3, ~31.4k transactions a block, 62,837 tx/s landed) a
height is serial on the next leader: n's delivery (~41 ms), its verify of n (~220 ms), the notarization round
(~15-27 ms), then its build of n + 1 (~220 ms): ~500 ms an interval. The next leader must execute n before it can
build on n's post-state. Pipelined verify (TL_PIPE_VERIFY, docs/engine/pipe_verify.md, PR #1088) already starts
that build at the earliest point the next leader can, and measured no win: a build thread would save ~3% at most.

Only the validator that built n holds n's post-state when n is sealed. The proposal: that validator also builds
n + 1 while the others verify n, and hands it to the next leader. This note says what that changes in consensus,
what it buys, and what else buys the same.

Notation, from the measurements above: P = delivery ~41 ms, V = verify ~220 ms (~7.0 us/tx), B = build ~220 ms,
Q = votes ~20 ms. Today's interval is P + V + Q + B ~ 500 ms.

## What consensus fixes today (from the code)

- **Leaders are random and known late.** src-tl/consensus/simplex.tl sx_leader runs commonware's
  elector::Random: the leader of view v + 1 is sha256(seed(v)) mod n (V1), where seed(v) is the threshold VRF
  signature of view v's round. Between tempolang validators the early seed (src-tl/drivers/sx_validator.tl
  vd_es_send, channel 6, TL_ES default on) sends each validator's seed partial as it enters view v, so the leader
  of v + 1 is known before v's block arrives. Rust tempo sends no early partials; with them alone the leader of
  v + 1 is known only from the votes on v, at about the time v is notarized.
- **A proposal is the leader's notarize vote.** sx_try_propose calls node_propose, marks the proposal verified
  (sp_ver = 1) and votes notarize on it at once. A proposal counts only if the view's leader voted for it
  (sx_proposed_by_leader). The digest is what is voted on; the bytes travel separately (channel 3, or block
  parts on channel 6 between tempolang peers, src-tl/node/pr_bp.tl).
- **View v + 1 opens only after v is notarized or nullified**, and its parent is the latest notarized view with
  every view in between nullified (sx_pick_parent). So no scheme can propose n + 1 before n is notarized, about
  P + V + Q ~ 281 ms after n's proposal, as long as validators execute a block before voting for it.
- **The block names its proposer.** node_verify checks the header's TempoConsensusContext (epoch, view, parent
  view, proposer key) against the voter's (src-tl/node/voter.tl vt_ctx_ok_at: the proposer key must be the view's
  leader), and from T14 the beneficiary must be the proposer's ValidatorConfigV2 fee recipient
  (src-tl/node/import.tl imp_benef_check). A block built for view v + 1 is bound to that view and that leader: it
  cannot be reused in another view.
- **Finalize needs execution.** A finalize vote follows node_certify, which answers 1 only for a verified block
  (src-tl/node/val_glue.tl, node_certify).

## 1. The protocol change and its variants

The builder (B_n: n's leader, which built n) knows the leader of view n + 1 from the early seed when it seals n.
It builds n + 1 on its own post-state of n, with the context (epoch, view n + 1, parent view n, L_{n+1}'s key) and
L_{n+1}'s fee recipient, streams it as block parts while it executes, and keeps it until view n + 1 opens. What
happens next is the variant:

- **A. The same leader proposes twice.** The elector is changed so one leader holds views 2k and 2k + 1. B_n
  proposes n + 1 itself when n is notarized. Simple locally, but the elector is consensus: Rust tempo must change
  with it, and a mixed network forks on who leads odd views.
- **B. The next leader re-executes, then proposes.** L_{n+1} takes the handed block but executes n and n + 1
  before it votes. Its path is P + V(n) + V(n + 1) ~ 481 ms against ~500: it trades its build for a verify of the
  same size. Not worth building.
- **C. The next leader proposes without executing it.** L_{n+1} proposes the handed block's digest when view
  n + 1 opens, executing it only afterwards (before its finalize vote, as today). The other validators execute
  n + 1 as its parts arrive, before the proposal, and vote when the proposal's digest matches. Nothing new goes on
  the wire to Rust peers: the block, the context, the beneficiary and the votes are what L_{n+1} would have made
  from the same transactions.

The catch common to all three: the gain repeats only while one validator keeps building. Whoever builds n + 2 must
hold n + 1's post-state; if that is L_{n+1}, which did not build n + 1, it must first verify n and n + 1 and the
serial step comes back. So the real parameter is **k, the most consecutive blocks one validator builds** before
the elected leader builds its own: k = 1 is today, k = 2 is pairs (A, or C with a run of two), k unbounded is a
sticky builder. Under C the rule can be local to tempolang validators: a leader proposes a handed block only if
its builder's run is under k, and otherwise builds its own.

## 2. Consensus and safety

- **A proposer proposing a block it has not executed (C).** Today every honest notarize vote, the leader's
  included, means the voter executed the block and its roots matched. Under C the leader's vote does not. An
  invalid block still cannot be notarized: notarization needs 2f + 1 votes, and a faulty builder (at most f
  faulty) plus one unexecuted honest leader give at most f + 1, while every executing honest validator refuses it.
  With n = 4: at most 2 of the 3 needed. Finalization is unchanged, since node_certify still requires the
  leader's own verify. What is lost is margin: the leader's vote stops being an independent check, and a bad
  handed block costs the view (it times out and is nullified) instead of never being proposed.
- **Equivocation.** The builder signs no vote, so building two candidates for one view is not consensus
  equivocation; L_{n+1} proposes one digest per view and journals it as today (JOURNAL.cand), so it cannot
  equivocate by taking two handoffs. A builder whose handed block fails verification should be refused for the
  rest of the epoch, as a bad early partial is (vd_es_ban).
- **View changes.** A handed block names view n + 1 and parent view n. If n is nullified, or view n + 1 times out,
  it is dropped and its transactions go back to the pool, as a held pipelined-verify build is (pipe_verify.md
  step 5). The builder keeps n's post-state until n + 1 is notarized so it can rebuild n + 2 on n if n + 1 is
  nullified.
- **Leader rotation and fees.** Under C the elector, the proposer key and the beneficiary are unchanged, so
  rewards rotate as today. The builder earns nothing for blocks it builds for others. Under A each leader holds
  two views at a time: the same expected share, twice the variance, and a leader known two views ahead.
- **Ordering power.** The builder orders k consecutive blocks: it can order across a block boundary (multi-block
  MEV) and leave transactions out for k blocks. With k = 2 that is twice today's window; a sticky builder orders
  everything until it fails. The escape hatch under C is that an elected leader can always build its own block,
  at the cost of one serial height.
- **Mixed networks.** C is compatible: Rust validators verify a normal block after its proposal (at their ~22
  us/tx, docs/engine/netbench_gap.md) and, as leaders, always build their own, which ends the builder's run. The
  proposer must send the block on channel 3 itself, because Rust peers take no channel 6. With 3 tempolang
  validators of 4 the early seed is still recovered (3 = 2f + 1 partials). A is not compatible.

## 3. Failure cases

- **The builder crashes or is slow after n.** No handoff arrives. L_{n+1} builds itself once its own verify of n
  is done: the serial path. The rule that keeps this free is that L_{n+1} never waits for a handoff past the point
  its own build would have started.
- **n is invalid.** The executing validators refuse n; n is never notarized and the handed n + 1 is dropped with it.
- **n is notarized, n + 1 is not** (L_{n+1} down, or the handed block invalid). View n + 1 times out and is
  nullified; the leader of n + 2 extends n (sx_pick_parent). Under C with a faulty builder this costs one view
  timeout, which today costs nothing; the per-epoch refusal above bounds it to once.
- **Partitions.** Builder cut off from L_{n+1}: fallback to the serial path. Builder cut off from the rest: n is not
  notarized anyway. L_{n+1} cut off from the others while holding a handoff: as today, its view times out.
- **The next leader's view times out.** It must never time out waiting for a handoff (rule above). It can time out
  because it proposed a bad one (C), handled by the refusal.
- **Restarts and epoch boundaries.** A handoff is not a vote and needs no journal. Skip handoffs near an epoch
  boundary or a dealer log, as pipelined verify does.

## 4. Expected interval

Steady state, ~31.4k transactions a block, numbers from the measurements above (all est.). In a run of k blocks the
executing validators verify back to back from P after the first seal, so block j is notarized at about
P + (j + 1) V + Q, and the next builder can start only after verifying all k: a run takes P + k V + B.

| Scheme | Interval | tx/s at 31.4k | Change |
|---|---:|---:|---|
| Today, and pipelined verify (#1088) | ~500 ms (measured) | 62.8k | none |
| B: next leader re-executes | P + 2V ~ 481 ms | ~65k | tempolang only |
| k = 2 (A, or C with runs of two) | V + (P + B)/2 ~ 350 ms | ~90k | A: elector (Rust); C: tempolang only |
| k = 4 (C) | V + (P + B)/4 ~ 285 ms | ~110k | tempolang only |
| Sticky builder (C, k unbounded) | ~ max(V, B) + a few ms ~ 225-240 ms | ~130-140k | tempolang only |

Two limits hold for every row. A proposal cannot come sooner than P + V + Q ~ 281 ms after its parent's, and no
interval falls under V: every validator still executes every block at ~7 us/tx, so ~143k tx/s at this block size
is the ceiling for any scheme that executes before voting. Beyond it the lever is faster execution (parallel
verify and build, docs/engine/par_build.md), not the protocol.

**Delivery.** The executing validators finish verifying n at P + V ~ 261 ms after n's seal. n + 1's bytes must be
there by then, and the builder finishes n + 1 at B ~ 220 ms: only ~40 ms of slack, so n + 1 must stream as it
executes (block parts, pr_bp.tl), not leave as one channel 3 block after its seal. If B grows past V, the interval
follows B. Bandwidth: one 8 MiB block every ~230 ms to three peers is ~0.9 Gbps from the builder with v1 parts,
far less with short ids (docs/engine/bparts_shortid.md).

## 5. Alternatives

- **Speculative (streamed) verify on the next leader, node-local.** Every validator executes n as its parts
  arrive, while n's leader is still building it, and checks the roots at the final part. The next leader then holds
  n's post-state about P plus a short tail after n's seal and builds n + 1 at once: interval ~ P + tail + B ~ 280-300
  ms (est.), ~105-112k tx/s, with no protocol change, no builder concentration, the leader still executing what it
  proposes, and Rust peers unaffected. It needs the stream in execution order (pr_bp.tl already emits executed
  batches) and a verifier as fast as the builder: the forked streamed-verify child measured 22-27 us/tx on AWS
  (docs/engine/disk3.md), so it has to run in-process, interleaved with the consensus thread's message handling.
- **Same-leader shortcut, node-local.** At n = 4 the elector repeats a leader on ~1/4 of heights (23% measured,
  docs/engine/block_interval.md). Knowing from the early seed that it leads n + 1, n's leader can build n + 1 at
  n's seal rather than at n's notarization: those heights fall to max(B, P + V + Q) ~ 281 ms, ~445 ms on average,
  ~70k tx/s (+12%, est.). It is variant A where the elector already allows it.
- **Write-set handoff, node-local.** n's leader sends n's write set; the next leader builds n + 1 on it on a second
  core while it verifies n, and votes only on its own verdict (pipe_verify.md, the last section). max(P + V + Q,
  P + adopt + B): ~350 ms with today's ovl_load (~3 us/tx, ~90 ms a block) and ~290 ms under 1 us/tx. It keeps every invariant but
  needs a fast adopt and a second execution core, neither of which holds today.
- **Deferred execution (execute after ordering).** Consensus orders blocks without executing them, and a block
  commits to an earlier block's state root. Votes need only cheap checks, so the interval falls toward P + Q +
  selection (~60-80 ms, est.) and blocks shrink with it; throughput is bounded by execution (~143k tx/s here) but
  leader rotation, ordering power and the leader's own checks are as today. It changes what a header means, needs
  rules for included transactions that fail at execution (fees, nonces), and needs Rust tempo and the RPC to
  change with it: no mixed network.

## 6. Recommendation and open questions

Recommendation: do not change the protocol yet. Build the speculative streamed verify on the next leader first,
with the same-leader shortcut beside it: both are node-local, keep every invariant (the leader executes what it
proposes, ordering rotates, Rust peers see nothing new) and reach ~105-112k tx/s (est.) of the ~140k a sticky
builder would. Measure them on AWS. If more is needed before execution gets faster, the next step is variant C
with runs of two (k = 2) between tempolang validators, opportunistic and refusable by any leader. Variant A and
deferred execution need Rust tempo; deferred execution is the one worth a protocol discussion once parallel
execution makes the vote, not execution, the bottleneck.

Open questions:

1. May a leader's notarize vote stand for a block it has not executed (variant C)? It keeps notarization and
   finalization safe for n >= 4 but removes one independent check per view.
2. How many consecutive blocks may one validator order (k)? k = 2 doubles today's window; anything larger moves
   ordering toward one builder.
3. Must tempolang stay a drop-in validator in a network with Rust tempo validators? This note assumes yes, which
   rules out A and deferred execution.
4. Is the target the ~143k tx/s single-core execution ceiling at this block size, or past it? Past it, the work is
   parallel verify and build, and deferred execution becomes the protocol question.
5. Does the streamed verify's in-process execution fit on the consensus thread without delaying vote handling, or
   does it need its own thread?
