# Where a 4-validator network spends its time: stage accounting

Tooling: scripts/netbench/stages.py, run on an AWS run download (scripts/netbench/aws.sh) or on a
local or bench-box run directory (scripts/bench-box/ab.sh landed, which now writes stages.txt and
stages.json for each run). For each validator it reports the window's us per included transaction
for intake, propose, propagate, verify, roots, vote, seal, persist and RPC. It also reports the busy
share of the consensus thread, the mempool process (in cores) and the link (payload Mbit/s from
TL_NETPROF's byte counters against --link-gbit, default 12.5). Then it splits the chain's critical
path per height:

    interval = build (leader) + send + propagate (send to the next leader's arrival)
             + queued + verify (on the next leader) + rest (vote and certificate rounds, cadence)

The split needs the next leader's "node: vx" lines (node input U 1: --tl.vxlog 1 in the harness,
VXLOG=1 for the mixnet launcher). Knobs that only harnesses passing node args can set go through
scripts/harness/tempo's --tl.env TL_A=1,TL_B=2 (aws.sh TL_ENV). aws.sh TL_ARGS adds tempolang node
args, and RUST_BR runs the Rust arm from another workflow branch.

The verdict calls a run network-bound only when a link is at 70% of its rate or more, or when
propagate is the largest critical-path term.

## Baseline, 2026-11-30

**Not network-bound.** On both rigs the largest term is the next leader's verify (45-50% of the
interval), then the leader's build (37-43%). Propagate is 6-7%, and the links carry under 1% of
12.5 Gbit/s. On AWS each validator's mempool process (its own RPC's transactions plus three peers'
gossip copies) is busy a whole core, at a cost that matches the included rate.

### AWS, xe over disk3 at e16c2469 (dev: N=1 run, two phases, not Rust-replayed)

4 x c6id.8xlarge in us-east-1, bloat 10 GiB, txgen tip20 at 50k offered, --max-pending 0, the
xe-d3 bundle's defaults (TL_XE_VERIFY off) with --tl.vxlog 1; run 46511974476. Rust 1.19.0 on the
same branch, untuned (run 46515631381): 13,173 / 12,856 tx/s.

| | baseline-1 | feature-1 |
|---|---|---|
| included tx/s | 29,758 (txgen) | 30,183 (its blocks over their wall time) |
| txs a block (mean) | 13,220 | 13,805 |
| interval (ms) | 440.8 | 459.9 |
| build / send | 162.2 / 0.8 | 171.2 / 0.9 |
| propagate / queued | 28.4 / 2.2 | 30.0 / 2.0 |
| verify (next leader) | 219.0 | 233.8 |
| rest (vote, certificate, cadence) | 31.5 | 25.8 |
| build per led tx / verify per verified tx (us) | 11.3-13.2 / 16.0-17.6 | 11.5-13.5 / 15.9-18.3 |
| mempool process (cores) | 1.00 (33.2-33.4 us per included tx) | 1.00 (33.1-33.5) |
| RPC front workers (cores) | 0.35-0.39 | 0.34-0.40 |

The mempool process sits at 1.00 cores, and 1e6 / 33.3 us gives 30.0k, the rate the run included.
The serial build + verify path costs 29 us/tx plus ~60 ms fixed, which would cap the run near 34k.
Propagate takes 28-30 ms for a ~2.6 MB block, ~2 ms of it at line rate, so most of that term is the
send and receive path, not the wire. An older AWS run with TL_NETPROF (46317721478, disk3 at
a6b29f5c, ~27k tx/s) put each validator's links at ~82 Mbit/s each way (0.7%, ~380 bytes per
included transaction: half the block channel, half transaction gossip), its mempool process at
0.98-1.00 cores and its consensus thread at 0.63-0.67 busy.

### Bench box, 4 STATE_FILES=xe validators at f37d377d (N=3, not Rust-replayed: the four agree on every finalized digest)

One m4-metal-large (EPYC 9254, FRA2), ab.sh landed (VAL_STATE=xe, 60k offered, validators on CPUs
0-39, load on 40-47), ENV VXLOG=1 TL_XE=3 TL_NETPROF=1 TL_STAGES=1, arm b adding TL_XE_VERIFY=1,
interleaved. Links are loopback, so this rig tests every stage except the wire.

| median of 3 | a: TL_XE_VERIFY off | b: TL_XE_VERIFY=1 |
|---|---|---|
| landed tx/s (landed.sh) | 32,409 [32,865, 32,409, 31,933] | **35,980** [35,980, 37,362, 35,768] (+11.0%) |
| txs a block | 23,269 | 23,596 |
| interval (ms) | 704.0 | 628.6 |
| build / propagate / queued | 258.6 / 48.2 / 3.5 | 267.6 / 44.4 / 4.2 |
| verify (next leader) | 356.7 | 279.9 |
| rest | 32.6 | 36.2 |
| build per led tx / verify per verified tx (us) | 11.07 / 15.50 | 11.22 / 12.04 |
| verify stages, us per verified tx (TL_STAGES): senders, exec, state root, receipts root, body | 2.0, 8.0-8.3, 3.1, 0.95, 0.87 | 3.3-3.5, 3.8-3.9, 2.8-3.2, 0.9, 0.85 |
| consensus thread busy / mempool cores / link | 0.60 / 0.36 / 0.44% | 0.58 / 0.40 / 0.45% |
| us per included tx: intake, RPC, vote, persist, roots, seal | 11.1, 8.7, 4.1, 2.0, 3.9, 0.26 | 10.9, 8.2, 4.6, 2.0, 3.7, 0.24 |

Propagate is 42-48 ms on loopback, so that term is the send and receive path's time (sealing,
queueing, the consensus thread's block handling), not bandwidth. Verify through xe's kernel
(TL_XE_VERIFY=1) halves verify's execution stage (8.0 to 3.9 us/tx) and adds +11% landed. Its
senders stage grows (2.0 to 3.4 us/tx): the kernel's prefix recovers senders that the generic path
took as hints.

## WIRE A/B: block parts version 2 with channel 3 off (TL_BP_V=2 TL_BP_CH3=0), 2026-12-01

**A loss on both rigs: the short-id path rebuilds almost no block under load, and with channel 3 off
every block then waits on the resolver.** Arm a is main at aa6f9e12833513aae1d91f3b6d386cdacf05811b,
arm b the same build with TL_BP_V=2 TL_BP_CH3=0 (2f61d5dbf's flags).

Bench box (m4-metal-large, EPYC 9254, FRA), ab.sh landed, VAL_STATE=xe, 60k offered, ENV VXLOG=1 TL_XE=3
TL_NETPROF=1 TL_STAGES=1, N=3 interleaved; **all 6 chains replayed by Rust 1.19.0, all_ok** (350-409
blocks, 1.8-3.1M transactions each):

| | a: main | b: TL_BP_V=2 TL_BP_CH3=0 |
|---|---|---|
| landed tx/s (median of 3) | **46,891** [46,891, 46,665, 47,436] | **27,888** [27,888, 28,958, 27,648] (-40.1%, CI [-21,444, -16,222], loss) |
| interval (ms) | 544-561 | 1,002-1,037 |
| propagate (ms) | 40-42 | 494-524 |
| build / verify (ms) | 195-204 / 261-270 | 184-194 / 279-293 |
| bytes a tx in, channel 3 / channel 6 | 143-164 / 8-17 | 0 / 7-8 |

AWS (4 x c6id.8xlarge, 50k offered, --max-pending 0, --tl.vxlog 1, TL_NETPROF=1), aws.sh AB=1: both
arms as the two phases of one workflow run, order alternating; runs 46545381959 and 46545382000
(us-east-1), 46548397938 (us-west-2: no c6id.8xlarge capacity left in us-east-1 for the third),
scripts/netbench/ab_sum.py medians over the three rounds:

| median (rounds) | a: main | b: TL_BP_V=2 TL_BP_CH3=0 |
|---|---|---|
| included tx/s | 30,957 [30,895, 30,957, 31,008] | 20,301 [20,635, 20,301, 19,522] (-34%) |
| bytes a tx in, channel 3 (blocks) | 182.0 | 0 |
| bytes a tx in, channel 6 (gossip and parts) | 201.4 | 205.2 |
| busiest link | 0.80% | 0.56% |
| interval / build / propagate / verify (ms) | 438 / 159 / 28.4 / 218 | 1,135 / 213 / 482 / 351 |
| unresolved short ids (miss + ambiguous over ids) | - | 22.6% [22.0, 26.2, 22.6] |
| mempool process: cores, us per included tx | 1.00, 32.4 | 0.77, 38.0 |

On AWS txgen sends each transaction to one validator, so when a block's parts arrive a peer still
lacks ~23% of its transactions (gossip is behind by about a block); a block with any miss is not
rebuilt (1-2 of ~50 a validator built in the window, the rest unused), and with channel 3 off it
then comes through the resolver, ~450 ms later. Channel 6 barely changes: gossip is ~195 of its ~200
bytes a transaction, the parts ~10. Before TL_BP_CH3=0 can help, a miss has to be fetched (REQ/RSP of
the missing transactions, the grace period of bparts_shortid.md section 3) rather than dropping the
rebuild. Rust 1.19.0 re-executed both phases of all three runs block by block: all_ok (next section).

## TL_NRECV A/B: receiver processes, 2026-12-01

**Noise: the receive work leaves the consensus thread, but there is almost none to move.** Both arms
are 590afecae26429a42cd1a4b2f9958207a14a8f30 (TL_NRECV, off by default), and arm b adds TL_NRECV=1.
Bench box (m4-metal-large, EPYC 9254, FRA), ab.sh landed N=3 interleaved, VAL_STATE=xe, 60k offered,
ENV VXLOG=1 TL_XE=3 TL_XE_MULTI=1 TL_XE_VERIFY=1 TL_NETPROF=1 TL_STAGES=1. All 6 runs had
conflicts=0 and fail=0, and **Rust 1.19.0 replayed all 6 chains, all_ok** (423-429 blocks,
3.09-3.21M transactions each).

| | a: TL_NRECV off | b: TL_NRECV=1 |
|---|---|---|
| landed tx/s (median of 3) | 51,045 [50,169, 52,172, 51,045] | 51,667 [52,504, 51,667, 50,725] (+1.2%, the rounds overlap) |
| interval / build / verify (ms) | 492-501 / 216-219 / 203-212 | 484-504 / 216-227 / 202-214 |
| propagate (ms) | 29.3, 27.6, 27.7 | 29.7, 32.9, 27.7 |
| consensus thread rd / open (us per landed tx) | 0.044-0.045 / 0.059-0.061 | 0 / 0 |
| receiver processes rd / open (us per landed tx) | - | 0.047-0.050 / 0.056-0.064 |

(The netprof figures are the four validators' means: the last stat line's cumulative counters over
the run's landed transactions.) Reading and opening peers' records costs ~0.1 us per transaction.
At ~25k transactions a block that is ~2.5 ms of a ~500 ms interval, so moving it off the consensus
thread cannot change landed tx/s on this rig, and propagate (28-33 ms) is not that work.

## Replay, and the AWS runs of 2026-11-30 and 12-01

**Replay tooling.** Bench box: scripts/bench-box/ab.sh keeps validator 0's block store from every
landed and lone run and has Rust 1.19.0 re-execute each chain block by block once all runs end
(RR=1, the default; scripts/verify/rust_replay.sh with RR_INIT=genesis on the localnet genesis).
AWS: the workflow branch exports validator 0's raw blocks after every phase;
scripts/netbench/aws_replay.sh rebuilds the state the run started on and replays each phase, the
phases at once (RR_PAR=1).

**Runs 46537266192 and 46537284054 measured an unknown build.** They were dispatched with a
10-character sha (744d1fbce0). The workflow could not resolve it in its shallow clone, packed nothing
and ran whatever bundle sat at the empty-sha path (tempolang//xe-d3/tempo). Their rows below are kept
as DEV with that caveat; aws.sh now refuses anything but a full 40-hex sha.

**The AWS replay holds (2026-12-01).** Until then aws_replay.sh rejected every chain at block 1,
Rust's own included (the tuned run 46533732581: 0 of 394), because it built the state on the run's
own genesis.json. The benchmark does not. Its snapshot is built once, by the run its marker names
(chain-identity/block-snapshots_*_state-snapshot-cache.json, benchmark_id), and that run's builder
inits on a first genesis made before any validator exists, with placeholder addresses
(10.255.0.1-4:8000, the run log's first "Validators:" line), then imports the bloat. Every later run
restores that snapshot and regenesises it onto its own genesis (--sync-validator-config-v2). The
genesis that gives the snapshot's state is the source run's genesis.json with ValidatorConfigV2 as
the placeholders make it: 8 of that account's 40 slots differ from the run's own, because two
mappings are keyed by address. Rust's block 1 state root over the rebuilt state matches only that
history. scripts/netbench/aws_snapshot_src.sh fetches the source run's genesis, its placeholder
list and seed, and the state root its builder logged after the import. aws_replay.sh regenerates
ValidatorConfigV2 with tempo-xtask generate-devnet, inits on that genesis and dumps the bloat. It
refuses to replay unless its import root equals the builder's. Then it regenesises onto each phase's
genesis and imports.

| AWS run (snapshot source run, its builder's import root) | Rust 1.19.0's import root | phases replayed by Rust 1.19.0, block by block |
|---|---|---|
| 46533732581, tuned Rust (46110575078 Rust builder, 0xc6b48ea6...) | 0xc6b48ea6... (equal) | baseline-1 394 of 394 (1,674,701 txs), feature-1 378 of 378 (1,715,192): **all_ok** |
| 46545381959, WIRE A/B r1, xe-d3 (46105521955 tempolang builder, 0x46c898e6...) | 0x46c898e6... (equal) | 433 of 433 (2,979,377), 299 of 299 (2,003,187): **all_ok** |
| 46545382000, WIRE A/B r2, xe-d3 (same) | (same base) | 271 of 271 (2,022,966), 438 of 438 (2,927,050): **all_ok** |
| 46548397938, WIRE A/B r3, xe-d3, us-west-2 (same) | (same base) | 406 of 406 (3,008,196), 227 of 227 (1,989,161): **all_ok** |

The xe-d3 snapshot is tempolang's (block-snapshots/tempolang-v1/store-format-3), built by
tempolang's own import, and Rust's root over the same inputs equals the root tempolang logged. That
is an independent check of tempolang's bloat import. Each phase takes 15-22 minutes on an
m4-metal-large box, run at once. Most of that is block 1's history indexing over the 170M bloat
entries (about 8 minutes). So the WIRE A/B rows above (main 30,957 vs TL_BP_V=2 TL_BP_CH3=0 20,301
included tx/s) are replayed results, not DEV. The two runs below measured an unknown build
(above), so they stay DEV however they replay. The bench-box replay held throughout (all_ok on every chain above).

| AWS 4 x c6id.8xlarge, 50k offered, --max-pending 0, TL_NETPROF=1, --tl.vxlog 1 | tx/s (stages window) | interval = build + propagate + verify + rest (ms) | mempool process |
|---|---|---|---|
| 46537266192 us-east-1 baseline-1 / feature-1 | 29,108 / 31,219 | 394 = 127 + 22 + 182 + 61; 442 = 166 + 29 + 219 + 26 | 1.00 cores, 34.4 / 32.1 us/tx |
| 46537284054 us-west-2 baseline-1 / feature-1 | 30,746 / 32,362 | 435 = 156 + 27 + 215 + 38; 492 = 184 + 32 + 246 + 25 | 1.00 cores, 32.6 / 30.8 us/tx |

Rust 1.19.0 tuned (the verify/aws-tuned workflow branch: --consensus.verification-mode deferred
--engine.share-execution-cache-with-payload-builder), us-east-1, same harness: runs 46533732581,
46533734003, 46533905343, phases 16,868 / 17,373, 17,416 / 17,512, 16,833 / 17,003 tx/s (chain
tx/s); run means 17,121, 17,464, 16,918, median **17,121** (N=3).

### AWS: intake off the ceiling, 0784223ee against ea6864be3 (dev: one run, 3 interleaved pairs, not Rust-replayed)

Run 46541867715: 4 x c6id.8xlarge in us-west-2, xe-d3, bloat 10 GiB, txgen tip20 (every
transaction 0x76) at 50k offered, --max-pending 0, --tl.vxlog 1 --tl.env TL_NETPROF=1, baseline
ea6864be3 and feature 0784223ee (this change, before its rebase) on the same hosts, phases b1 f1 b2 f2 b3 f3.

Before, each validator's mempool process spent ~80% of its CPU admitting peers' transactions, at
~51 us each (validator 0, baseline-1: 1.55M admitted in 79.3 s). pl_rec_take refused every 0x76
recovery job, so admission recovered each gossiped sender again on the mempool thread, although a
recovery worker had already recovered it. The node's own RPC transactions came with their front
worker's sender. Peers' copies are not duplicates: each validator received each of the other
three validators' RPC transactions once (the stats line's intake dup is 0), so a hash filter has
nothing to drop. With the job's sender taken (0784223ee), a peer's transaction costs ~8.4 us
(validator 0, feature-1: 2.26M in 19.0 s; rjob take/wait/miss 2,273,863/0/0).

| per phase, b1 / b2 / b3 against f1 / f2 / f3 | ea6864be3 | 0784223ee |
|---|---|---|
| included tx/s | 31,180 / 31,158 / 28,396 | 30,945 / 31,410 / 31,306 |
| mempool process, us per included tx (v0-v3) | 31.9-35.2 | 15.9-17.1 |
| mempool process (cores) | 0.995-1.004 | 0.499-0.531 |
| interval = build + propagate + verify + rest (ms) | 440 = 165 + 28 + 214 + 25; 420; 338 | 372 = 97 + 24 + 187 + 62; 371; 371 |
| build per led tx / verify per verified tx (us) | 9.8-13.8 / 15.5-16.9 | 8.0-9.6 / 15.4-17.3 |

Included tx/s did not move: once intake has room (half a core), nothing is saturated, and the
interval is the serial path. The next leader's verify is 50% of it and the leader's build 26%.
Links stay under 0.9% of 12.5 Gbit/s.

## AWS 4-validator comparison against tuned Rust, 2026-12-01

**xe-d3 on main 3fa678cec07ad6d9957c4f19506702b5b3d3a3ba: 29,851 included tx/s against tuned Rust's
17,145 (medians of 3 runs each), 1.74x. That ratio is a floor: the xe-d3 arm measures the load
generator.** At 80k offered, txgen sent only 27.9-30.9k/s in each xe-d3 phase (2.51-2.78M in 90 s),
and the validators included 99.2-99.7% of what it sent. The xe-d3 bundle runs with its defaults plus --tl.vxlog 1 and
TL_NETPROF=1. The Rust arm is 1.19.0 on the verify/aws-tuned branch with
--consensus.verification-mode deferred --engine.share-execution-cache-with-payload-builder. Both
run on 4 x c6id.8xlarge in us-west-2, tip20, 80k offered, MCR 4000, --max-pending 0
--signing-workers 16, 90 s phases, 2 phases a run. Each set's 3 runs went out at once. Included
tx/s is txgen's: the window's transactions over its 90 s.

| | runs (phases) | run means | median | over Rust |
|---|---|---|---|---|
| xe-d3 at 3fa678cec (intake off the ceiling, above) | 46579263888 (29,656 / 30,045), 46579309371 (30,745 / 30,484), 46579354357 (27,997 / 27,725) | 29,851, 30,615, 27,861 | **29,851** | **1.74x** |
| xe-d3 at 322b0144b65110f4e0ee249e3e643b32584ed332 (before it) | 46573450126 (29,183 / 29,450), 46573450176 (24,269 / 24,410), 46573449582 (23,417 / 23,874) | 29,317, 24,340, 23,646 | 24,340 | 1.42x |
| Rust 1.19.0 tuned, ~10 minutes after the 322b0144b set | 46575248301 (17,209 / 17,251), 46575256646 (17,052 / 17,213), 46575263117 (17,160 / 17,129) | 17,230, 17,133, 17,145 | 17,145 | |

At 322b0144b every validator's mempool process was busy a whole core in every phase (the stages
verdict names mempool_cores on v0-v3). Two of the three runs then built only 8.2-8.5k transactions a
block: the interval was 345-349 ms = build 77-80 + propagate 15-16 + verify 137-143 + rest 107-119,
so ~110 ms of each interval waited for transactions. At 3fa678cec validator 0, the only validator whose
log was kept for these runs, is saturated nowhere in any phase. The runs build 10.9-13.9k
transactions a block, its link stays under 0.9%, and the run means spread 9% instead of 25%. The previous DEV figure (30,750 vs 17,314, 1.78x, on 32a3346a6) used
another offer and arms run at different times. The 3fa678cec set ran ~40 minutes after the Rust
set.

**All nine runs replay (2026-12-01): Rust 1.19.0 re-executed both phases of each, block by block,
all_ok** (scripts/netbench/aws_replay.sh, phases at once, on m4-metal-large boxes; Rust's import root
equals each snapshot builder's: 0x46c898e6... for the six xe-d3 runs, built by 46105521955, and
0xc6b48ea6... for the three Rust runs, built by 46110575078). So the 29,851 / 24,340 / 17,145 medians
above are replayed results; the ratio is still a floor (next paragraph).

| run | arm | baseline-1: blocks (txs) | feature-1: blocks (txs) |
|---|---|---|---|
| 46579263888 | xe-d3 3fa678cec | 432 of 432 (2,820,448) | 434 of 434 (2,851,078) |
| 46579309371 | xe-d3 3fa678cec | 424 of 424 (3,021,332) | 430 of 430 (2,999,255) |
| 46579354357 | xe-d3 3fa678cec | 447 of 447 (2,681,969) | 441 of 441 (2,645,836) |
| 46573450126 | xe-d3 322b0144b | 391 of 391 (2,790,344) | 430 of 430 (2,954,271) |
| 46573450176 | xe-d3 322b0144b | 504 of 504 (2,310,122) | 512 of 512 (2,379,931) |
| 46573449582 | xe-d3 322b0144b | 467 of 467 (2,218,813) | 496 of 496 (2,388,756) |
| 46575248301 | Rust 1.19.0 tuned | 368 of 368 (1,877,818) | 365 of 365 (1,776,355) |
| 46575256646 | Rust 1.19.0 tuned | 351 of 351 (1,741,076) | 368 of 368 (1,856,523) |
| 46575263117 | Rust 1.19.0 tuned | 342 of 342 (1,737,889) | 348 of 348 (1,744,981) |

Each phase took 16-23 minutes with up to 8 at once on a 377 GB box. 14 at once ran it out of memory
(the replay's block 1 history indexing over the 170M bloat entries peaks at ~27 GB a phase), so
aws_replay.sh's RR_PAR=1 wants at most ~4 runs a box.

**The load generator's ceiling.** txgen-tempo generate prepares each transaction on one thread
(template substitution and encoding), at ~31k/s, with signing_in_flight=1 in its progress lines. The
workflow test branch's --pregen (in bench-args, tempo-multi-region-benchmark c965575) generates
the whole workload as deferred-signing envelopes into a file before the clock starts: 9M envelopes
in 187 s, 48k/s. But one bench send, signing each transaction at dispatch, then sent 2.57M in 90 s
at a 60k target, 28.6k/s, all of them included (run 46588216714, xe-d3 at 3fa678cec; the workflow
failed afterwards, so the run is DEV). So a single bench send is a second ceiling at ~29-31k/s.
tip20's transactions are all 0x76 on expiring nonces, which do not depend on each other, so the
next step is K bench send processes over K shards of the pregenerated file, each at 1/K of the
offer. The tempolang rows here stay a floor until a phase leaves sends not included or the mempool
backs up.

**Sharded sends (2026-12-01).** The test branch's --send-shards K (bench-args, with --pregen;
tempo-multi-region-benchmark 57ad6fb, 878392c, 1003716 on tempolang-bench-test, the same three on
verify/aws-tuned-shards for the tuned Rust arm) splits the pregenerated file round-robin into K
files and runs K bench send processes at once, each at 1/K of --tps and --max-concurrent.
txgen-report.json is the shards' sum (counters and per-second throughput; blocks and run_stats are
shard 0's), and each shard's own report is kept. Three things had to hold for the sum to mean
anything:
- Only shard 0 warms up. The warmup ends by clearing every validator's pool (debug_clearTxpool) and
  polling until all four are empty, so with every shard warming up, a late shard's clear dropped
  what the others had already sent. That cut arm b of a first TL_D3_PW A/B to ~49% inclusion; those
  three runs are discarded. Shards 1..K-1 now wait for shard 0's "starting measurement" and run the
  measured duration.
- Only shard 0 collects receipt metrics. K shards each fetching every block's receipts after the
  send timed out on a loaded node and failed the phase.
- The file reaches bench send as a redirect, not through cat: bench send stops at --duration with
  the file unread, and the cat's SIGPIPE under pipefail had failed run 46588216714 after a complete
  send.

With the ceiling gone, the offer stops at the nodes' RPC. xe-d3 on 4 x c6id.8xlarge in us-west-2,
--max-pending 0, TL_NETPROF=1, --tl.vxlog 1 (DEV: one run each, before the warmup fix, so shard
clears overlapped):

| | offer, shards, max-concurrent | sent (90 s) | included | RPC latency p50 / p95 / mean (ms) | included tx/s (stages window) |
|---|---|---|---|---|---|
| 46602482548, b39029d46 | 100k, 4, 4,000 | 3,141,315 / 3,232,594 | 99.1% / 98.8% | 2.5 / 730 / 90 | 35,002 / 36,201 |
| 46612844702, 40c5040b9 | 160k, 8, 16,000 | 3,212,915 (baseline-1; feature-1 failed in receipt collection) | 93.6% | 16 / 2,040 / 396 | 33,780 |

At 100k offered each shard sent ~8.8k/s, not its 25k: the closed loop of max-concurrent requests
waits on an RPC whose p95 is ~730 ms (one interval), so the senders, not the generator, now set the
offer. Four times the concurrency moves the sent rate by 2% and the included rate not at all
(~34-36k/s), while RPC latency grows 4x and 6.4% of what was sent never lands. That is the node at
its limit, not the load: the included rate plateaus. stages.py names no saturated resource (links
0.9%, mempool process 0.31-0.43 cores, consensus thread 0.65-0.73), and the interval is the serial
path: 598 ms = build 190 + send 1 + propagate 44 + queued 6 + verify 341 + rest 17 at ~20k transactions a block (verify
57%). Rust 1.19.0 replayed the 160k run's baseline-1 block by block, all 2,202 blocks (3,302,497
txs), Rust's tip hash equal to the chain's.

## At real overload: xe-d3 against tuned Rust, 160k offered, 2026-12-01

**xe-d3 on main 801c9cb5a includes 34,510 tx/s against tuned Rust 1.19.0's 15,326 (medians of 3
runs), 2.25x, with both arms overloaded: xe-d3 includes 92.6-94.3% of what it accepted, Rust drops
87% of the offer at its full txpool.** Neither is network-bound: the busiest link carries under 1% of
12.5 Gbit/s on every validator. Same harness for both arms: 4 x c6id.8xlarge in us-west-2, bloat 10
GiB, tip20, 160k offered from 8 send shards over the pregenerated file (MCR 16,000), --max-pending 0,
90 s phases, 2 phases a run. xe-d3 runs its bundle's defaults plus --tl.vxlog 1 and TL_NETPROF=1;
Rust runs verify/aws-tuned-shards (verify/aws-tuned plus the three send commits) with
--consensus.verification-mode deferred --engine.share-execution-cache-with-payload-builder.
Included tx/s is txgen's: the window's transactions over its 90 s.

| | runs: included tx/s by phase | run means | median | sent, accepted, included (share of sent) |
|---|---|---|---|---|
| xe-d3 801c9cb5a | 46624165910: 35,495 / 34,233; 46632004110: 33,315 / 33,517; 46634693131: 35,187 / 33,833 | 34,864, 33,416, 34,510 | **34,510** | 3.20-3.41M sent a phase, all but <60 accepted; 92.6-94.3% included |
| Rust 1.19.0 tuned | 46627108945: 14,353 / 14,686; 46623752946: 15,480 / 15,440; 46630799620: 15,219 / 15,432 | 14,519, 15,460, 15,326 | **15,326** | 11.4-12.2M sent, 13.0-14.2% accepted (the rest "txpool is full"), 10.6-12.2% included |

A fourth xe-d3 run, 46620209514 (34,682 / 34,117, 92.7% included in baseline-1), is left out of the
median: its feature-1 failed after the send, in the shards' receipt collection (before 1003716). Rust's included
rate at this overload is 11% below its 17,145 at 80k offered (above): its pool fills and its RPC
spends the time refusing. xe-d3's is ~16% above its 29,851 at 80k offered, where the generator capped
it; from 100k to 160k offered it stays at 34-36k (the sharded sends above), so ~34k is xe-d3's
included ceiling on this rig.

Per validator (stages.py, the six xe-d3 phases): verify is the largest critical-path term in every
phase and nothing is saturated:

| xe-d3 phase | interval = build + propagate + verify + rest (ms) | txs a block | consensus thread | mempool process (cores) | link in/out per validator (Mbit/s, busiest share) |
|---|---|---|---|---|---|
| 46624165910 baseline-1 | 501 = 157 + 36 + 290 + 18 | 17,759 | 0.67-0.69 | 0.32-0.36 | 108-111 / 105-116 (0.93%) |
| 46624165910 feature-1 | 523 = 170 + 38 + 295 + 20 | 18,039 | 0.67-0.71 | 0.31-0.34 | 105-111 / 100-117 (0.94%) |
| 46632004110 baseline-1 | 551 = 175 + 46 + 315 + 17 | 18,459 | 0.64-0.76 | 0.30-0.35 | 101-106 / 98-113 (0.91%) |
| 46632004110 feature-1 | 542 = 174 + 40 + 299 + 29 | 18,397 | 0.65-0.75 | 0.32-0.34 | 103-113 / 103-116 (0.92%) |
| 46634693131 baseline-1 | 493 = 156 + 38 + 282 + 17 | 17,418 | 0.67-0.72 | 0.32-0.34 | 109-112 / 105-116 (0.93%) |
| 46634693131 feature-1 | 506 = 160 + 38 + 297 + 11 | 17,328 | 0.64-0.68 | 0.32-0.33 | 102-105 / 98-107 (0.85%) |

(rest here is send + queued + vote, certificate and cadence.) The answer for the network question:
at overload a validator moves ~110 Mbit/s each way, under 1% of its link, ~390 bytes a transaction
(blocks on channel 3, gossip on channel 6, half each), and propagate is 7-8% of the interval. The
interval is the serial path: the leader's build (~32%) then the next leader's verify (~57%), 16-19 us
per verified transaction. The way to more included tx/s is verify (and build) off the serial path,
not the wire.

**Rust 1.19.0 replayed every phase of all six runs, block by block: all_ok**, Rust's tip hash equal to
the chain's in each. xe-d3: 46624165910 2,264 and 2,271 blocks (3,484,409 and 3,362,882 txs),
46632004110 2,025 and 2,054 (3,266,900 and 3,326,575), 46634693131 2,022 and 2,016 (3,446,767 and
3,296,556), and the fourth run's exported phase, 46620209514 baseline-1, 2,295 (3,436,570). Rust:
46627108945 1,707 and 1,669 (1,552,271 and 1,639,988), 46623752946 1,716 and 1,736 (1,772,597 and
1,655,588), 46630799620 1,731 and 1,825 (1,617,896 and 1,634,876). These chains are 3-5x longer than
the 80k runs' (the warmup's blocks are in the export), and every first replay of them reported
first_bad at the last block, field block_hash, with all blocks accepted: rust_replay.sh's tip-hash
read opened the datadir under a 1,024 open-file soft limit, and a datadir after ~1,000 blocks holds
more RocksDB files than that ("Too many open files"), so the read came back empty. rust_replay.sh
now takes the hard limit and keeps that read's errors in OUT/hdr.err; every row here is from the
rerun.

## TL_D3_PW A/B: disk3's persistent build worker on AWS, 2026-12-01

**A loss: 26,438 against 32,410 included tx/s (-18.4%, every round), so the worker stays off.**
Arm a is main at b39029d4671d67b42e41c84f0897574ab7b35624, arm b pipe2/d3fx at
6ab34f4eb0226a393ac5507fea0c92795d240808 with TL_D3_PW=1 (the speculative build in a persistent
worker), both disk3 validators. The bench box cannot run this: ab.sh's devnet (scripts/mixnet/up.sh
and the validator launcher) starts full and xe validators only, and a disk3 validator there exits 89
with no datadir v2 to open, so the A/B ran on AWS: aws.sh AB=1, IMPL=disk3, 4 x c6id.8xlarge in
us-west-2, 100k offered over 4 send shards (MCR 4000), --max-pending 0, --tl.vxlog 1, TL_NETPROF=1
on both arms; runs 46613707824, 46613709935, 46618421239, order alternating; ab_sum.py medians:

| median (rounds) | a: main | b: 6ab34f4eb, TL_D3_PW=1 |
|---|---|---|
| included tx/s | 32,410 [32,410, 32,410, 33,068] | 26,438 [26,438, 26,618, 26,334] |
| sent / included (rounds' range) | 3.01-3.06M / 96.1-96.8% | 2.45-2.51M / 94.0-95.6% |
| interval (ms) | 442.6 | 532.4 |
| build / propagate / verify (ms) | 11.6 / 44.6 / 191.6 | 291.9 / 27.5 / 181.6 |
| txs a block | 14,553 | 16,769 |
| mempool process (cores) | 0.41 | 0.33 |

On main the leader's build on the critical path is ~12 ms: its speculative build has the block
ready when the view starts. With the worker the build costs ~290 ms on the path, which lengthens the
interval by 90 ms. Arm b is also an older base than main, so this measures the branch as it is, not
the flag alone. scripts/netbench/heights.py splits it per height on the next block's builder: on
main node_propose waits 5-9 ms for its block (the speculative child is built in the 208-230 ms
between the parent's verdict and the proposal); with the worker it waits 257-286 ms there, and the
interval (mean over full blocks) is 468-522 ms against 426-439 ms. Rust 1.19.0 replayed all six phases block by block, all_ok
(1,365-1,468 blocks, 2.51-3.17M transactions each).

## TL_XE_VERIFY A/B at 0561d0e76 (a replayed block decoded once), bench box, 2026-12-01

**TL_XE_VERIFY=1 wins: 41,060 against 35,680 landed tx/s (+15.1%, every round).** Both arms are
0561d0e76fb165c7ff12fe1cc6ad3b377426195b; arm b adds TL_XE_VERIFY=1. One m4-metal-large (EPYC 9254,
AMS), ab.sh landed N=3 interleaved, VAL_STATE=xe, 4 validators, 60k offered, ENV VXLOG=1 TL_XE=3
TL_XE_MULTI=1 TL_NETPROF=1 TL_STAGES=1. All 6 runs had conflicts=0 and fail=0, and Rust 1.19.0
replayed all 6 chains block by block, all_ok (479-497 blocks, 2.23-2.58M transactions each). ab.sh paired by round: +4,957 tx/s, 95% interval [3,331, 6,584], +13.8% on the means, win.

| | a: TL_XE_VERIFY off | b: TL_XE_VERIFY=1 |
|---|---|---|
| landed tx/s (median of 3) | 35,680 [35,439, 36,355, 35,680] | **41,060** [41,060, 41,293, 39,992] |
| interval (ms) | 718-744 | 617-633 |
| build / propagate / verify (ms) | 273-281 / 47 / 376-399 | 271-281 / 34-36 / 292-299 |
| verify per verified tx (us, v0) | 14.7-15.2 | 11.7-12.2 |
| txs a block | 25,702-26,330 | 25,105-25,498 |

The win is all verify: the next leader's verify drops ~90 ms a block (15 to 12 us per verified
transaction) and the interval with it; the leader's build is unchanged. This is the commit before the
xe swarm's SCHED landA (f465c9523), which changes the hot path, so it is not a number for main after it.

## Box A/Bs that stay off: TL_NRECV and TL_BP_V=2, 2026-12-01

Both stay off by default. TL_NRECV=1 (receiver processes) was noise, +1.2% (51,667 against 51,045,
the rounds overlap; the section above). Block parts version 2 on 2ed57ee08 (WIRE2's adaptive
sender) was a loss on the box both ways, N=3 with RR=1, VAL_STATE=xe, ENV VXLOG=1 TL_XE=3
TL_XE_MULTI=1 TL_XE_VERIFY=1 TL_NETPROF=1 TL_STAGES=1:

| arm b | landed tx/s, a against b (median of 3) | propagate (ms), b against a |
|---|---|---|
| TL_BP_V=2 (channel 3 kept) | 52,928 against 50,533 (-4.5%); Rust replay 6 of 6 all_ok | 29.7-32.6 against 26.7-29.2 |
| TL_BP_V=2 TL_BP_CH3=0 | 52,020 against 49,009 (-5.8%) | 43.8-77.0 against 24.4-29.1 |

The box has no gossip of the kind AWS has (there txgen sends each transaction to one validator, and
peers learn it only by gossip), so these say nothing for or against the AWS case short ids are for;
the AWS A/B (WIRE A/B above) was a loss too.

## AWS A/Bs at 9fada56a1: TL_SVER and TL_NRECV against the consensus thread's budget, 2026-12-08

**Both stay off. TL_NRECV takes the consensus thread to ~0.55 us/tx (the 300k budget, ENGINE.md 10.1, is
0.5) but cost the builder ~25%; TL_SVER moves ~1.2 us/tx onto that thread and doubles channel 6.**
scripts/netbench/aws.sh AB=1, IMPL=xe-d3, both arms 9fada56a182c8f774fb7db7219e8880facc76db2, 4 validators
in us-east-1, bloat 10 GiB, 50k tx/s offered for 90 s, 3 rounds with the arms' order alternating,
TL_ARGS "--tl.vxlog 1 --tl.rpc-ring 4294967296", SEND_ARGS "--max-pending 0", TL_NETPROF=1 in both arms.
Every arm landed 28-34k tx/s with intake at ~16 us/tx, so landed tx/s is intake-bound here and says
little either way. The consensus thread figure is netprof.py's window "sum excl (poll apart, enq in) +
own", per validator (4 per arm per round).

| | consensus thread (us/tx, window) | landed tx/s (median of 3) | build / propagate / verify (ms, median) | ch6 bytes in per tx |
|---|---|---|---|---|
| TL_SVER=0 | 0.90-1.04 | 32,945 [32,945, 34,020, 32,728] | 21.9 / 3.7 / 18.3 | 198 |
| TL_SVER=1 | 1.95-2.35 (bp own 1.03-1.19) | 34,222 [34,222, 34,270, 32,605] | 42.4 / 33.5 / 30.4 | 391 |
| TL_NRECV=0 | 0.87-1.09 | 32,673 [32,673, 32,919, 28,627] | 20.2 / 3.6 / 16.6 | 197 |
| TL_NRECV=1 | 0.53-0.63 | 30,216 [30,216, 33,289, 28,320] | 25.3 / 3.3 / 17.5 | 197 |

Runs (tempoxyz/tempo-multi-region-benchmark): TL_SVER 47965674480, 47967812615, 47969988612; TL_NRECV
47972127362, 47974099601, 47975900885.

- **The consensus thread at head is ~0.95 us/tx, not 1.9.** The senders (TL_NSEND, on by default)
  took seal and wr off it. What is left: ch3r own 0.39-0.53 (vt_node_block: the slot copy, the lazy
  decode and vt_vs_block's posts), open 0.23-0.36, rd 0.13-0.19, grecv 0.08, enq 0.05.
- **TL_NRECV=1** moves rd and open to the receivers (~0.15 and ~0.25 us/tx there), leaving ~0.55, ch3r
  most of it. build_ms rose (20.2 to 25.3 median, higher in all three rounds) and landed tx/s was lower
  in two of three (the rounds overlap). It stays off until the receivers stop costing the builder
  (~127k receiver sleeps per 100 s window).
- **TL_SVER=1** streams the leader's parts with full transaction bytes while it builds: ch6 doubles
  (198 to 391 B/tx), blocks get ~2.2x larger and intervals ~2.2x longer (51 to 113 ms), propagate goes
  3.7 to 33.5 ms, and the part flushes (NP_PF_BP) add 1.0-1.2 us/tx to the consensus thread. Landed
  +3.9% with overlapping rounds. Not a win at this load: it needs short ids in the parts and the flush
  off the consensus thread before it fits a 0.5 us/tx thread.
- **Next for 0.5:** ch3r (~0.4 us/tx): the receiver writing the block straight into a vt slot, so the
  thread neither copies nor walks it.

## TL_VTR: the follower's transactions root on a worker, 2026-12-08

**On by default since Dec 8 2026 (the bench-box A/B below; it was off until then). With it on, the tx root leaves the verify thread: st_body
76-78 to 25 ms per 200k-tx import (0.38 to 0.125 us/tx), and the worker's answer is ready when the
execution ends (no wait).** node/voter.tl vt_vtr_start forks one worker (TL_VTR=1); vt_apply copies the
block's bytes into its shared region (vtr_post) and imp_body leaves the root to it (import.tl
imp_txr_defer); the worker decodes the block and roots it with the same imp_list_root while this thread
recovers senders and executes; vtr_finish compares its root with the header's after imp_execute and
refuses a mismatch (ImpErr.TxRoot) before xe_vfy_end and the commit. A dead or failed worker leaves the
root to this thread. TL_VTR=2 roots it on both and refuses the block when they differ (vt_vtr_bad).

Measured on the hosted Hand (5 CPUs, a shared host: dev, N=2 per arm, alternating), ~/vb/imp.sh
replaying a 200k-tx chain, TL_XE=3 TL_XE_VERIFY=2 TL_FULL_R3=1:

- TL_VTR=0: st_body 76-78 ms (0.38 us/tx).
- TL_VTR=1: st_body 25 ms (0.125 us/tx); the worker's wait was ~0.
- Totals ran 8.1-9.8 us/tx in every arm, too noisy on this host to resolve the 0.26 us/tx moved.

Every run (TL_VTR=0, 1 and 2) caught up to the same
block 9 digest, including one whose worker was killed after the prewarm (the inline fallback).
For the single-box verified 300k milestone the follower is off the critical path (the frozen checker
imports offline); this is for the multi-validator one, where verify's budget is 3 us/tx (ENGINE.md 10.1).

TL_VTR's AWS A/B (6f0173b50 both arms, TL_VTR=1 vs 0, 4 validators, 50k tx/s offered, 3 rounds, runs
48028040930, 48028040804, 48028040862): verify 10.5/10.3/10.7 to 10.2/9.8/10.35 us/tx per round
(verify_ms over txs_block, medians), lower in all three and the ~0.3 us/tx the Hand predicted, but the
live-pool A/B's arms (the same verify code) differed by 0.1-0.3 us/tx too. At ~1.5k-tx blocks that is
within the noise; it stays off until a 300k-sized block (the bench box) resolves it.

**On by default since the bench box resolved it (Dec 8 2026).** c7i.metal-48xl (192 vCPU), the 1M
chain (49 blocks of 20k transfers) imported through the input catch-up with its sender workers (TL_CUVS,
d70ae06e5) and the worker started there too, val built FULL_R3=1, TL_XE=3 TL_XE_VERIFY=1 TL_PAR=0, 5
interleaved pairs: verify 5.47/5.36/4.99/5.00/5.05 us/tx with TL_VTR=0 (median 5.05) and
4.92/4.92/5.09/4.89/4.95 with TL_VTR=1 (median 4.92), lower in 4 of 5 pairs; 9 of 10 pairs over two sets
at the default 16 sender workers. imp_list_root (4.4% of the importing process's samples) leaves the
verifying thread; part of it comes back as its own sender recovery in vt_mp_hints (1.1% to 3.9%), since
execution now reaches the hints sooner. TL_VTR=0 keeps the root inline.

**Sender workers up to 32 (VS_MAXW, lib/layout.tl LY_VSW: n/2, 2 to 32), Dec 8 2026.** With the root on
its worker, verify's sender recovery is the next thing it waits on, and more workers pay on a big box.
Same box, chain and flags (TL_VTR=1), TL_VSW=32 against 16, interleaved: 4.82/4.92/4.82/6.18/4.80 vs
5.47/5.03/6.08/4.98/5.44 us/tx (lower in 4 of 5 pairs, medians 4.82 vs 5.44); an earlier set of 3
(with 48) ran 5.29/4.72/4.72 (32), 4.99/6.33/5.08 (16) and 4.88/4.74/4.90 (48): 6 of 8 pairs for 32
over 16 in all, 48 no better. Boxes with fewer than 64 CPUs keep n/2 as before.

**The keys cache (TL_XK, xe/xe_idx.tl xic_*), on by default since Dec 8 2026.** A first-seen
address's index record (xi_fill) costs four keccak256 calls (the bloom word and the balance, nonce and
user keys), ~5% of the verifying thread. The sender workers now make them ahead (xic_make) for each
sender they recover and for a transfer's or transferWithMemo's recipient (vs_recip_xk: selector
a9059cbb / 95777d59, address word), into the job; vs_take / vs_peek copy them into a direct-mapped
16 MiB cache (xic_put, lossy, an entry names its address) after prefetching the slots of the job 8
ahead (vs_xic_ahead), and xi_fill's two callers fill from it first (xic_fill). TL_XK=0 hashes inline
as before. Same box, chain and flags, 6 interleaved runs: TL_XK=1 4.33/4.54/4.64/4.29/4.28/4.33
us/tx (median 4.33) vs TL_XK=0 4.67/6.27/4.61/4.64/4.59/4.80 (median 4.655), lower in 5 of 6; the
cache without the prefetch ran 4.39/4.52/4.31/4.35/4.38/4.40 in the same set (median 4.385; its
xic_put was 2.1% of samples, misses into the table). xi_fill fell from 5.1% to 0.8% of the importing
process's samples, x3_prep from 12.6% to 9.3%.

**Verify's pass 5 prefetches its index lookups (xe/xe_x3.tl x3_prep5), Dec 8 2026.** The lanes' pass 5
started each slot's xi_get ahead (x3_p5pf: table slot 8 ahead, record 4 ahead) but the serial pass the
verifier runs did not; xi_get's own time (3.0% of samples, misses) was the largest left in x3_prep.
Same box, chain and flags, head 4e3ba10a8 against it with the prefetch, 6 interleaved pairs:
4.38/4.54/4.39/5.01/4.37/4.98 vs 4.17/4.24/4.18/4.21/4.29/4.50 us/tx (medians 4.465 vs 4.225), lower in
6 of 6 (4 of 6 in an earlier set on the cache's branch). State in memory (memfd, no datadir) in every
figure of this section.

**Verify's kernel fill prefetches its accounts and balances (xe/xe_x3.tl x3_fpf), Dec 8 2026.** x3v_hot's
fill loop (x3_acc and x3_bal per hot transaction) read each sender's and recipient's index record, kernel
row and cached balance records cold; with state in memory xn_pf_on() is 0, so x3_pf_block's batched
prefetch is skipped. x3_fpf starts them ahead (index records and kernel rows 8 ahead, the XA_HB handles'
records 4 ahead). Same box, chain and flags, 674600894 against it with the fill prefetch, 12 interleaved
pairs: 4.18/4.21/4.25/4.27/4.28/4.20/4.20/4.21/4.25/4.12/4.50/4.19 vs
4.12/4.26/4.41/4.15/4.18/4.14/4.10/4.16/4.18/4.15/4.30/4.17 us/tx (medians 4.21 vs 4.165), lower in 9 of
12. State in memory (memfd, no datadir).

**Verify's sender workers hand x3_prep its replay and seen keys (xe/xe_idx.tl xrc_*), Dec 8 2026.**
x3_prep's pass 4 hashed each transaction's replay key keccak(signing payload || sender) and seen key
keccak(replay || u256(1)) on the verify thread (keccak256_many, 1.8% of samples). The block-verify sender
workers (node/voter.tl vs_rc_keep, vs_rc_make) now compute both after recover_sender, only for a Tempo
transaction with a 65-byte signature whose keccak(wire bytes) is the signing hash, and put them in a
direct-mapped cache (XRC_N 65536 entries, 10 MiB, after XIC in xi_taball) keyed by signature r and
checked against r, s and sender. Pass 4 takes a hit (xrc_get) and skips both hashes; a miss hashes as
before. Slots are prefetched 8 ahead (xrc_spf). Same box, chain and flags, dccf96261 against it, 16
interleaved pairs: 4.43/4.16/4.21/4.18/4.19/4.28/4.43/4.25/4.74/4.35/4.15/4.22/4.32/4.15/4.62/4.11 vs
4.23/4.12/4.08/4.08/4.09/4.42/4.09/4.48/4.32/4.07/4.22/4.18/4.64/4.10/4.28/4.12 us/tx (medians 4.235 vs
4.15), lower in 11 of 16; every block accepted. Without the prefetch 6 pairs were a tie. State in memory
(memfd, no datadir).

**Verify's first balance lookups are prefetched (xe/xe_x3.tl x3_bpf), Dec 8 2026.** x3_bal reads an
account's balance in a token through its XA_HB record handle, but the first read of a pair (no handle yet,
cell not this epoch's) looked the slot up cold: state_hint_find's st_sget/st_sfind, 2.35% of samples under
x3_bal. x3_fpf now starts those lookups ahead through xn_spfb (the state table's cell 4 ahead, the records
it names 2 ahead). Same box, chain and flags, the replay cache against it with the prefetch, 16
interleaved pairs: 4.17/4.12/4.18/4.24/4.70/4.10/4.28/4.11/4.16/4.64/4.37/5.33/4.08/4.20/4.19/4.22 vs
4.03/4.23/4.15/4.57/4.39/4.01/4.02/4.10/4.14/4.07/4.12/4.04/4.06/4.31/4.11/4.59 us/tx (medians 4.195 vs
4.115), lower in 12 of 16; every block accepted. State in memory (memfd, no datadir).

## The live-pool fix (mp_live != 0) at c2918ebe1, AWS A/B, 2026-12-08

**Landed as a bug fix: the consensus thread 0.979 to 0.933 us/tx (window, median of 12
validator-windows), lower in all three rounds; landed tx/s unchanged.** node/voter.tl tested
`mp_live == 1` for a live pool, but mp_live is the pool's live entry count (since 41cd5e9be), so a fed
validator took vt_node_block_ahead's no-pool path on every block: every transaction hashed and posted
to the sender workers. Now a live pool is any nonzero count, and vt_vs_block posts only the senders
neither the pool nor the sender cache knows.

scripts/netbench/aws.sh AB=1, IMPL=xe-d3, a=6f0173b50, b=896fe843d (c2918ebe1 before its rebase), 4
validators in us-east-1, bloat 10 GiB, 50k tx/s for 90 s, 3 rounds alternating, TL_NETPROF=1 in both
arms; runs 48028803095, 48028803575, 48028803118.

| | consensus thread (us/tx, window, per-round mean) | ch3r (us/tx) | ch3_handle_us_tx (ab_sum) | posted / took per validator-phase | landed tx/s (median) |
|---|---|---|---|---|---|
| a (mp_live == 1) | 0.976 / 0.969 / 0.969 | 0.42-0.46 | 0.4489 [0.4541, 0.4466, 0.4489] | 2.24-2.41M / 95-116k | 33,339 |
| b (mp_live != 0) | 0.938 / 0.960 / 0.912 | 0.38-0.44 | 0.4203 [0.4203, 0.4271, 0.4049] | 112-151k / 93-104k | 33,380 |

- Posts fell ~17x, but vsw prep stayed ~0.9-1.0 s per phase per validator (~0.3 us/tx): the posts were
  not the cost. ch3r still hashes every arriving transaction on the consensus thread (mp_txh in
  vt_vs_block; keccak256_many in the old ahead path), plus mp_find and sc_get per hash.
- **Next for 0.5:** the arriving block's transaction hashes on the sender workers (they already read
  the bytes), leaving the consensus thread the pool lookups.

## TL_MP_BK: a byte-keyed mempool index, not landed, 2026-12-08

The idea: on block arrival, vt_vs_block's mp_txh hashes every transaction (keccak256_many over its raw
bytes, ~0.3 us/tx of the consensus thread at 50k offered). A second index over the pool's live entries,
keyed by each entry's raw bytes (last 8 bytes, a signature's, folded with 8 from 40 before the end and
the length; every hit checked byte for byte), would copy the hash the pool keeps instead.

Built on wip/mp-bk (5cb23fd4b, off by default, tests/node/mempool checks mp_bfind against mp_find,
meter and scorecard green). AWS A/B, IMPL=xe-d3, 4 validators us-east-1, 50k tx/s offered, same commit
both arms, TL_NETPROF=1 with TL_MP_BK=0 / 1 (run 48072025630, N=1):

| arm | byte-index hits (all 4 validators) | vsw prep per phase | tps | ch3_handle us/tx |
|---|---|---|---|---|
| a (TL_MP_BK=0) | - | 0.88-1.08 s | 33,607 | 0.4406 |
| b (TL_MP_BK=1) | 0 | 0.90-1.04 s | 32,824 | 0.4331 |

- Zero hits. Under STATE_FILES=xe the hot RPC path goes through admission (xe/xe_in.tl: no mp_add),
  whose records and bytes live in admission's slab, so the node mempool the index covers holds only the
  general tier. And with TL_XE_GOSSIP off a follower never saw most of a peer leader's transactions,
  so no local copy exists to look up. Rounds 2-3 were not run: with no hits the arms run the same code.
- Not landed: an index nothing hits is code to delete.
- **Next for 0.5:** the hashes still have to be computed on arrival, so take them off the consensus
  thread: mp_txh's batches on the sender workers (vsw), which read the same bytes, leaving ch3r the
  pool lookups.

## TL_VSH: the arriving block's hashes on the sender workers, not landed, 2026-12-08

The idea (the "Next for 0.5" above): vt_vs_block copies the block's transaction list into a shared
region, bumps a request word and wakes the sender workers (vsw). Each worker walks the list with rlp_hdr,
hashes every nw-th batch of 128 with keccak256_many and stores its count. The consensus thread spin-waits
for all of them (5 ms deadline, else inline mp_txh) and copies the hashes into mp_hx.

Built on wip/vsh (087a7b645, off by default; TL_VSH=2 also hashes inline and counts differences; vsw
gains hus = hash wall us and hw = 0 inline / 1 workers / 2 workers with a difference). meter --check and
scorecard green, GROUP=node senders and mempool pass. AWS, IMPL=xe-d3, 4 validators us-east-1, 50k tx/s
offered, same commit both arms, TL_NETPROF=1:

- Correctness (run 48101656529, TL_VSH=2 vs 1): 5,490 blocks / 8.8M txs on the workers, hw=1 on every
  one: no difference, no late or bad answer.
- Timing (run 48112337945, TL_VSH=0 vs 1, N=1):

| arm | hash wall us/tx (4 validators) | vsw prep us/tx | tps | ch3_handle us/tx |
|---|---|---|---|---|
| a (TL_VSH=0, inline) | 0.177-0.212 | 0.357-0.423 | 34,115 | 0.4154 |
| b (TL_VSH=1, workers) | 0.198-0.216 | 0.374-0.423 | 34,072 | 0.4247 |

- Slower on every validator. Inline keccak256_many is already ~0.19 us/tx (the ~0.3 us/tx above was
  before the batched path), and the copy, wake and wait for the slowest worker cost as much as the hashing
  they take away. Rounds 2-3 were cancelled: a per-validator loss on all 4 leaves nothing for N=3 to flip.
- Not landed: a synchronous hand-off cannot beat a 0.19 us/tx inline hash. Only overlap would help
  (hashing started at arrival while the thread does other work, collected at vt_vs_block).
- **Next for 0.5:** AEAD decrypt (open, 0.23-0.36 us/tx) off the consensus thread.

## Commands

    # box: setup once, then N=3 interleaved, stages per run under ~/bench-box/runs/<id>/landed-*/stages.txt
    bash scripts/bench-box/setup.sh
    VAL_STATE=xe MODES=landed N=3 ENV_A="VXLOG=1 TL_XE=3 TL_NETPROF=1 TL_STAGES=1" \
      ENV_B="VXLOG=1 TL_XE=3 TL_NETPROF=1 TL_STAGES=1 TL_XE_VERIFY=1" bash scripts/bench-box/ab.sh origin/main origin/main
    # AWS: xe over disk3 against Rust 1.19.0, N=3 rounds, both orders
    GO=1 IMPL=xe-d3 ROUNDS=3 TL_ARGS="--tl.vxlog 1" TL_ENV=TL_NETPROF=1 SEND_ARGS="--max-pending 0" sh scripts/netbench/aws.sh
    python3 scripts/netbench/stages.py results/netbench-<utc>/r1-xe-d3
    # WIRE-style A/B on AWS: both arms in each workflow run, then the arms side by side
    AB=1 GO=1 IMPL=xe-d3 TL_ARGS="--tl.vxlog 1" TL_ENV_A=TL_NETPROF=1 TL_ENV_B=TL_NETPROF=1,TL_BP_V=2,TL_BP_CH3=0 \
      SEND_ARGS="--max-pending 0" OUT=results/ab-wire sh scripts/netbench/aws.sh
    python3 scripts/netbench/ab_sum.py results/ab-wire
    # Rust 1.19.0 replays every phase validator 0 exported (on a box: builds tempo-xtask, makes the bloat once)
    bash scripts/netbench/aws_replay.sh results/ab-wire/r1-ab
    # at overload: 160k offered from 8 send shards over the pregenerated file, tuned Rust on its own branch
    GO=1 IMPL=xe-d3 REGIONS=us-west-2 TPS=160000 MCR=16000 RUST_BR=verify/aws-tuned-shards \
      RUST_ARGS="--consensus.verification-mode deferred --engine.share-execution-cache-with-payload-builder" \
      TL_ARGS="--tl.vxlog 1" TL_ENV=TL_NETPROF=1 SEND_ARGS="--max-pending 0 --pregen --send-shards 8" sh scripts/netbench/aws.sh
    # per-height timeline on the next block's builder
    python3 scripts/netbench/heights.py results/netbench-<utc>/r1-xe-d3

## c7i.metal-48xl A/Bs at c1195c218: TL_SV_HELD and TL_NRECV on by default, 2026-12-09

**Both go on by default.** Four validators on one c7i.metal-48xl over loopback
(each pinned to 24 cores, the load on cores 96+), 4G gas limit, 280k tx/s
offered for 30 s, N=3 interleaved, one FULL_R3=1 binary for every arm (mean
finalized tx/s; the runs in brackets):

| A/B | a | b | b/a |
|---|---|---|---|
| main vs TL_SV_HELD=1 | 52,866 [50,090, 56,373, 52,134] | 55,324 [54,751, 53,706, 57,514] | +4.6% |
| main vs TL_NRECV=1 TL_SV_HELD=1 | 47,368 [47,696, 46,857, 47,551] | 78,622 [81,954, 76,789, 77,123] | +66% |
| TL_SV_HELD=1 vs TL_NRECV=1 TL_SV_HELD=1 | 53,811 [43,468, 54,643, 63,322] | 80,831 [81,299, 80,684, 80,511] | +50% |

- TL_SV_HELD=1 roughly doubles the transactions per block (~12k to ~26k): a
  builder on a streamed parent no longer reselects the parent's entries.
- Every TL_NRECV=1 run finalized the whole 3M-transaction run (the
  expiring-nonce ring's cap), with no failed submissions, so 80k is a floor
  for that arm, not its ceiling.
- Replays (STATE_FILES=full FULL_R3=0 verifier over validator 0's store,
  finalized heights only) matched every block hash: 295/295 (NRECV+held),
  290/290 (NRECV+held), 242/242 (held).
- The default-on build with no flags (receivers logged, `node: nrecv 1`):
  78,261 tx/s, 28,665 transactions a block, replay 277/277.
- The AWS multi-region cost of TL_NRECV (above, 2026-12-08) was measured
  without TL_SV_HELD on smaller instances; TL_NRECV=0 restores the old path.

## The four-validator loopback number: no regression since 8c335afba, and runs without the ring cap, 2026-12-09

**Nothing between 8c335afba and f2aeae6d1 lowered four-validator loopback
throughput; with the defaults now on it is 84.5k tx/s uncapped.** Same box
class and shape as above (c7i.metal-48xl, scripts/netbench/n4.sh, 280k tx/s
offered for 30 s, 4G gas limit, TL_SLEAD=1 TL_SVER=1 TL_RX3=1 TL_FULL_R3=1).

- **Bimodal, not a regression.** With TL_SV_HELD=0 TL_NRECV=0 every commit in
  the range runs either near 80k (3M-capped, 1-2 failed proposals) or at
  43-55k, where one validator fails 10-18 proposals and blocks come every
  250-370 ms. One run each of the twelve commits after 8c335afba: ten near
  80k, two (f2a636ae5, afb1616a2) in the slow mode; the next commits back
  near 80k. 8c335afba itself, interleaved with f2aeae6d1 (defaults off):
  79.7k / 54.9k / 46.5k against 50.9k / 46.3k / 79.8k.
- **The defaults avoid the slow mode.** Every run with TL_SV_HELD and
  TL_NRECV on (this section and the one above, 11 runs) had no failed
  proposal.
- **The 3M cap.** The expiring-nonce ring (adm_fast.tl AF_RING_CAP, the
  precompile's 3M slots) frees a slot only once its valid_before has
  passed; signed valid 90 s from signing, a run stops including at 3M
  transfers. n4.sh now signs each transfer valid VW s (20) from the moment
  it is fed (VW=0: the old way), so no run here reached the cap.

Uncapped (VW=20), N=3 interleaved, finalized tx/s:

| arm | runs | mean | failed proposals |
|---|---|---|---|
| f2aeae6d1, defaults (TL_SV_HELD, TL_NRECV on) | 81,449 / 95,960 / 75,994 | 84,468 | 0 / 0 / 0 |
| f2aeae6d1, TL_SV_HELD=0 TL_NRECV=0 | 52,233 / 44,131 / 77,325 | 57,896 | 12 / 8 / 1 |
| 8c335afba | 45,456 / 43,211 / 44,136 | 44,268 | 10 / 8 / 10 |

Replay (scripts/netbench/n4_replay.sh, STATE_FILES=full FULL_R3=0 REF over
validator 0's store, finalized heights only): 324/324 and 323/323 on
f2aeae6d1 defaults with VW=20.

Head 59b11eae3 with the defaults, VW=20, N=3: 79,287 / 92,198 / 81,353,
mean 84,279, no failed proposal, about 28.5k transactions a block; replay
321/321.

The 121.3k recorded at 8c335afba on an earlier box of the same class was not
reproduced: 8c335afba here peaks at 3M over ~37 s (80k) in its fast mode.
