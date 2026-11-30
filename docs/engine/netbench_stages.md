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

## Commands

    # box: setup once, then N=3 interleaved, stages per run under ~/bench-box/runs/<id>/landed-*/stages.txt
    bash scripts/bench-box/setup.sh
    VAL_STATE=xe MODES=landed N=3 ENV_A="VXLOG=1 TL_XE=3 TL_NETPROF=1 TL_STAGES=1" \
      ENV_B="VXLOG=1 TL_XE=3 TL_NETPROF=1 TL_STAGES=1 TL_XE_VERIFY=1" bash scripts/bench-box/ab.sh origin/main origin/main
    # AWS: xe over disk3 against Rust 1.19.0, N=3 rounds, both orders
    GO=1 IMPL=xe-d3 ROUNDS=3 TL_ARGS="--tl.vxlog 1" TL_ENV=TL_NETPROF=1 SEND_ARGS="--max-pending 0" sh scripts/netbench/aws.sh
    python3 scripts/netbench/stages.py results/netbench-<utc>/r1-xe-d3
