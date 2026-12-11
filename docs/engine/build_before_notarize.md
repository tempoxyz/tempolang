# Building block n + 1 before n is notarized (every leader)

Status: design, 2026-12-11, not implemented. Follows docs/engine/leader_builds_next.md (Dec 2), whose numbers
predate the fast verify: verify is now ~43 ms, not ~220, so the build is the long pole.

## Where a height goes today (n4, c7i.metal-48xl, 8 MiB blocks, 32,392 txs, TL_TRACE)

Different-leader height, measured from n's proposal at t0 (medians, p->p ~202 ms):

| Step | ms | Ends at |
|---|---:|---:|
| P: n's parts reach L(n+1) | 27 | t0 + 27 |
| V: L(n+1) verifies n | 43 | t0 + 70 |
| Q: notarize quorum | 11 | t0 + 81 |
| B: L(n+1) builds n+1 (feed 17, select 3, execute 63, root 4, seal 14 + glue) | ~118 | t0 + 199 |

Fixed part P + V + Q is ~81 ms. The build is ~59% of the height and starts only at t0 + 81. Repeat-leader
heights (~25% at n = 4) already build early (TL_SLEAD). TL_SLFD, an experiment not on main (the parent's
finalization commit deferred past a repeat leader's early proposal), cut those heights from ~195 to ~135 ms
but did not raise throughput: on the fixed n4 bench (scripts/netbench/n4.sh at 190k offered, 6 alternating
pairs, replay OK) it gave 145.2k against 147.3k tx/s off (2 wins, 4 losses) and 22 empty blocks in the
windows against 2. Shorter repeat-leader heights alone do not pay; what follows targets every height.

## The design: build on n's pre-state while n is verified, then repair

L(n+1) knows it leads view n+1 from the early seed (vd_es_send) before n arrives. It runs the build of n+1
concurrently with its verify of n, on a second execution context, and proposes when n is notarized as today.

1. **Before n arrives (idle):** feed and classify the pool (the 17 ms feed). TL_XE_IFEED did this on the
   consensus thread's idle steps and lost ~5% by stealing those steps; here it runs on the build context's
   own core.
2. **At n's body (t0 + 27):** take n's transaction hashes out of the candidate set (they are in n), select
   n+1 and execute it on S(n-1) overlaid with nothing yet, recording each transaction's read set (xe's x3
   marks already key every transaction's state cells).
3. **At n's verdict (t0 + 70):** the verifier hands over n's write set (the cells x3 wrote for n). Every
   n+1 transaction whose read set meets that write set, and every transaction after it on the same sender
   or cell, is executed again on S(n), in block order. Nonces and balances of n's senders are the usual
   conflicts; plain transfers between distinct accounts are not. The fee recipient's credit commutes and is
   applied once at the end.
4. **At notarization (t0 + 81):** compute n+1's roots on S(n) + writes(n+1), seal, propose. If n is
   nullified or another block is notarized at its view, drop the build and its transactions go back to the
   pool (as a held TL_SLEAD build does today).

The proposed block is exactly the block a serial build would produce from the same selection: every
transaction's result is either from S(n) directly or proven independent of n. Nothing changes on the wire,
in the header or for Rust peers; it is node-local.

## Expected height

Interval = max(P + V + Q, P + B + repair + seal tail). With B ~118 starting at t0 + 27 and a small repair
fraction: ~150 ms (est.) against ~200 today, ~32.4k / 0.15 = ~215k tx/s at 8 MiB (est., +35-50%), and repeat
leaders at ~139 ms already. Once the build fits under the fixed ~81 ms, blocks should grow (16 MiB; see the
16 MiB A/B in this lane): at that point throughput = block size / ~81 ms and the next lever is P and V.

## What has to be true / risks

- **Exact conflict detection.** Repair is only correct if the read set covers every cell an n+1 transaction
  reads, including the fee token balance, nonce and any precompile state. x3's marks cover what xe executes;
  anything outside xe's fast path must count as conflicting with everything (re-execute).
- **A second execution context.** Verify of n and build of n+1 run at once: two xe states (S(n-1) shared
  read-only, n's and n+1's write overlays). xe's x3 tables are single-instance today (static arrays such
  as x3_vrecs, X3_MKA mapping); the build needs its own set, ~0.5-1 GiB at 8 MiB blocks.
- **Repair cost.** If many n+1 transactions touch n's writes (same senders sending every block), repair
  approaches a second execute (~63 ms) and the gain shrinks toward Q. The load generator's sender reuse
  across adjacent blocks decides this; measure the conflict fraction from the trace first (one counter).
- **Finalization commit.** node_finalized's commit (27-50 ms) must stay off the build's critical path for
  every leader, as TL_SLFD tried for repeat leaders (above: shorter heights, no throughput, more empty
  blocks, so the deferral must not leave the next build without classified transactions).
- **No protocol change, no Rust change, no ordering-power change.** Proposals still wait for n's
  notarization; the leader still executes everything it proposes.

## Steps (when it is built)

1. Counter: per height, the fraction of n+1's selected transactions whose sender or cells n wrote (from the
   existing traces). If it is high, stop here. Built as TL_XE_CF=1 (xe_x3.tl x3_cf_*, the XP line's cf_n,
   cf_s, cf_r, cf_a; docs/engine/fixed_height.md): on n4 (1,000 senders, ~30k transactions a block) it is
   100% (5,505,645 of 5,505,645 over 177 blocks), so for n4's load this stops here.
2. Second x3 instance behind TL_PBUILD (default off), build at n's body on S(n-1), repair at verdict.
3. A/B on n4 with 6 alternating pairs, replay OK, then default on.
