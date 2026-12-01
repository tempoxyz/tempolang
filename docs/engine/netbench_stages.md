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
set. These six xe-d3 runs and three Rust runs are not yet Rust-replayed (scripts/netbench/
aws_replay.sh; the WIRE runs above are).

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
