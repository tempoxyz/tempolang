# xe: the leader's roots and seal as pipelined stages (Track A)

Status: 2026-12-01, the TPC lane (xe: the engine of pinned processes per core joined by rings). **TL_PIPE=1
on xe's leader is shelved** (the "Shelved" section below).

Track A takes the leader's state root and seal off its critical path in four steps: 1, the sealer
process takes the transactions root and list (`TL_XE_RSEAL=1`); 2, its buffers doubled so it can work a
block ahead; 3, the state root deferred, block N + 1 executing while N is rooted (`TL_PIPE=1`); 4, the
seal as a stage of its own process (designed, not built).

Terms are docs/engine/xe_shard_exec.md's:

- L: the leader, the consensus process's thread that proposes.
- Z: the sealer process (src-tl/xe/xe_x4.tl). It builds the receipts and the receipts root, and with
  step 1 the transactions root and list.
- r3: the state-root workers, processes that hash the state tries (docs/engine/r3.md).
- overlay: a block's writes kept as records over the committed state, applied to or unapplied from the
  state's tables to move the state between blocks (node/state_full.tl); a block's candidate is its bytes
  kept for consensus.
- A: `TL_XE=4 TL_XE_RSEAL=1 TL_PIPE=0`, the sequential leader (TL_XE=4: xe with the sealer process).
  TL_PIPE=0 is set explicitly in every A run.
- B: the same with `TL_PIPE=1`.
- the Hand: the shared development VM the lane's agents build and profile on; its numbers are
  direction only, and results count only from the m4-metal-large bench boxes.

Step 1 (`TL_XE_RSEAL=1`, default off) is on main; its Hand numbers are the last section. The rest
of Track A stays on two branches, default off:

- wip/tpc-pipe4 (5b788e8eb). Step 1, `TL_XE_RSEAL=1`: the sealer process Z takes the transactions root
  and the block's transactions list. Step 3, `TL_PIPE=1` on a `STATE_FILES=xe PIPE_PROPOSE=1` build
  (src-tl/xe/xe_pp.tl, node/pipe.tl's xe build provider): the state root and Z's answer leave the
  leader's critical path. The branch also has the full design text of this document (steps 1 to 4,
  handoff, failure, toggles, tests), its tests (tests/node/xe_pp) and the bench box A/B script
  scripts/engine/xe_pp_ab.sh.
- wip/tpc-pipe5 (ab847cebf). wip/tpc-pipe4 plus the two cuts of the leader's per-block pipeline cost
  measured below: 25d87e7d6 and ab847cebf.

## What TL_PIPE=1 does

In A, L waits inside block N's execution for r3's state root N. Then it waits for Z's receipts root,
seals N (header, digest, candidate keep, overlay seal, receipts save) and returns N to consensus.

In B, L does not wait. It streams N's writes to r3, seals N provisionally (a digest over a header with
zero roots, a name for N's candidate and overlay only), and executes block N + 1 on N's provisional
post-state while r3 roots N and Z builds N's receipts root. At the next call it attaches r3's root,
seals N for real (renaming the candidate and the overlay to the real digest) and returns it. The
provisional digest never leaves the node: every block consensus gets is byte for byte the block A builds.

So B trades L's wait for r3 and Z for L working while they run. That pays off only if the time L waited
is time L can use, and if L's extra pipeline work per block stays small. The lane's bar for the extra
work was under ~0.3 us per transaction on L against A.

## Shelved

### Bench box A/B (m4-metal-large, N=3 interleaved, every row verified)

| build | 150k tx/s offered | 250k | 400k (two boxes: load from a second one) |
|---|---|---|---|
| 7b417797e (an earlier build of step 3: the provisional seal waited for Z) | +0.7% | +2.2% | -6.6% |
| 5b788e8eb (the provisional seal waits for nothing; Z's "done with the kept receipts" word, KDONE) | +1.1% | - | -4.1% (153,458 -> 147,084) |

Landed tx/s (transactions in finalized blocks per second), B against A.

- 7b417797e: the provisional seals cost 0.84 to 1.41 us/tx. Of that, 0.6 to 1.0 us/tx was a wait for
  Z: with the RPC on, the receipts save copied lists Z writes.
- 5b788e8eb removed that wait. On L, the r3 wait went from 23-42% of samples to 1-4%, and the wait for
  Z to 0.
- At 5b788e8eb, B still added ~1.1 us/tx of CPU to L: the provisional seal (pp_pseal) 0.3 to 0.47,
  the real seal 0.24 -> 0.42, plus pipeline bookkeeping. At 400k, L was on CPU 91-96% of the time.

### L's cost per transaction: what B adds, before and after the cuts

Measured on the Hand, direction only: 5 vCPUs, one 16 MiB L3, other jobs running. The offline builder
(scripts/node-build/bench.sh `XE_PIPE=1 PIPE_PROPOSE=1 FULL_R3=1`, `TL_FULL_R3=1`) ran with the receipts
kept, as on the RPC's path: 48,000 txgen transfers (45% transfer, 55% transferWithMemo) in blocks of
4,000. One profiling binary ran every arm, interleaved, and every arm's chain matched A's byte for byte.

**5b788e8eb -> 25d87e7d6** (three interleaved rounds). B's call ended with vt_rewind, which returns the state to
the finalized tip: it unapplied every sealed overlay's records (the overlay home) and decoded the tip's
block whole for its header. That cost 1.87 us/tx (overlay home 0.78, tip
decode 1.09) and now costs 0.001: xe's provider ends with vt_rewind_lazy, as xe_seal_block does. The
real seal decoded the block's transactions for its header checks (0.10 -> 0.003) and copied the block a
second time (0.063 -> 0). The provisional seal already hashed only a zero-roots header and kept only its
overlay key (0.003 us/tx). The candidate keep was already done once, renamed at the real seal.

**25d87e7d6 -> ab847cebf** (four interleaved rounds, medians). The finalization is where the rest of the
extra sat. B's pending block N + 1 is sealed on the block N being finalized, so every finalization did
three things A never does:

1. It positioned the state at N, unapplying N + 1's overlay records.
2. It compacted the pool, copying N + 1's records to the front.
3. It left the next proposal to apply those records again.

ab847cebf commits N where it stands and leaves N + 1 applied over the new head (ovl_commit;
ovl_at_or_above in node/state_full.tl). It compacts the pool only once its dead records are four times
the live ones.

All figures are us per transaction on L.

| stage on L | A | B, 25d87e7d6 | B, ab847cebf |
|---|---|---|---|
| overlay seal, CPU (same records in every arm: 3.50 a transaction) | 0.87 | 1.35 | 1.48 |
| overlay seal, wall | 1.23 | 1.88 | 1.69 |
| receipts save (vt_rx_save) | 0.50 | 0.38 | 0.36 |
| candidate keep (A: vt_node_keep; B: header-only keep plus the real seal's vt_keep_slot) | 0.14 | 0.25 | 0.55 |
| the rest of the seals (headers, digests, xe_pp_sealed, finalization keep) | 0.06 | 0.09 | 0.20 |
| the finalization's positioning (vt_fin_ovl's vt_at) | 0.002 | 1.02 | 0.02 |
| the commit (ovl_commit), CPU | 0.69 | 2.09 | 1.34 |
| the next proposal's positioning (pr_at_parent, n = 1) | 0 | 0.30 | 0.001 |
| bookkeeping (pp_keep, attach, done, reparent, bh_chain) | - | 0.01 | 0.01 |
| **pipeline-side total, wall** | **3.95** | **7.02** | **5.38** |
| records unapplied plus applied (counted) | 0 | 7.00 | 0.58 |
| records copied by compaction (counted) | 0 | 3.21 | 0.58 |
| r3 stream close, also in A but inside its execution | (in exec) | 1.45 | 1.46 |

The previous measurement of 25d87e7d6 put B's extra at 0.44 to 0.64 us/tx. It left out the
finalization (the positioning and the commit), which is where the work in steps 1-3 above sat.

So after ab847cebf, B adds ~1.4 us/tx on L on the Hand (5.38 - 3.95). Hand figures run ~2-4x the box's
for the same stages, so that is about 0.4-0.7 us/tx on the box (est.).

- About 1.1 of the 1.4 is the overlay seal (+0.5 to 0.6) and the commit (+0.65). Both do the same work
  as in A: the same records, journal entries and history. In B they run while r3 roots block N + 1 and
  Z builds its receipts root, on the same cores' L3 and memory, so they run slower. Under A they run
  after r3 has finished.
- The rest is the candidate keep and the real seal's header, digest and keeps (~0.3 to 0.5 of wall
  time on this Hand, swinging 2x between rounds).

None of this can be cut on L without a second seal pass or doing the overlay or candidate keep twice.
The structural extras are gone already (the rewind, the decode, the second copy, the repositioning,
the compaction copy). What is left is the cost of overlapping L with r3 and Z. So the Hand profile shows
no path to under ~0.3 us/tx of extra work on L against A, and TL_PIPE=1 stays off for xe.

### Why r3's wait was not the bound

- At 400k, L is the bound. With the wait gone, L is on CPU 91-96% of the time in B, so every us/tx B
  adds to L costs landed tx/s directly. At 150k, L has idle time to absorb it, and the shorter call gains
  +0.7 to +1.1%.
- The wait was partly free overlap. In A, the r3 workers run on L's core and L3 while L waits. B gives
  r3 that same time while L runs, so r3 and L now compete: L's memory-bound stages (the overlay seal,
  the commit) slow down, and the r3 time that was hidden behind the wait is now added to L's own time.
  Removing a wait of 23-42% of L's samples therefore bought back far less than that share in landed
  tx/s.
- An earlier attempt (the retired branch roots/xe-defer-x4, 27709e9f) showed the same thing from
  another side: the r3 wait went to ~0 and landed tx/s fell 10-12%, because its provisional seal waited
  for Z's receipts root, a cost the r3 wait had hidden.

### What would change the answer

- **r3 and Z off L's core and L3**, for example in another CCD, with A measured under the same
  placement. If B's overlay seal and commit then cost what A's do, B's extra on L falls to the seals'
  bookkeeping (~0.1-0.2 us/tx, est.), under the bar. Measure first: scripts/engine/xe_pp_ab.sh AB=1 on
  wip/tpc-pipe5, with TL_PIPE=0 given explicitly for A, at 150k on one box and 400k on two.
- **The overlay seal and commit off L** (step 4: the seal in a process of its own, with the overlay
  and candidate work in the process that owns the state). Then B's overlap no longer lands on L.
- **A finalization that lags a proposal in A too.** If consensus finalizes N after N + 1 was built, A
  repositions the same way. ab847cebf's in-place commit would then help A as well. That needs a box
  measurement of A with and without it, independent of TL_PIPE.

## Step 1 on the Hand (TL_XE_RSEAL=1)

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
