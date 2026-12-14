# BENCH: the standard single-validator A/B

`scripts/bench/ab.sh` is the one way to compare two node builds, or one build
on two settings, on a bench box (c7i.metal-48xl: 2 x Xeon 8488C, 48 cores
each, SMT2, 377 GB). It runs `scripts/engine/xe_box.sh run` with one fixed
recipe, interleaves the arms, cuts one steady-state window out of each run
with `scripts/bench/steady.py`, and prints a paired verdict with its 95%
interval. `scripts/bench-box/ab.sh` (docs/PERF.md) is a different bench: the
replay and lone-node runs on a localnet.

## Run it

    sudo -E bash scripts/engine/xe_box.sh setup          # once: tools, tempo-reth, the bloat1gf dataset
    sudo bash scripts/bench/ab.sh host                   # once per boot: host setup, prints its line
    bash scripts/bench/ab.sh pack main origin/main       # a bundle per arm ($SD/ab/bundle-LABEL)
    bash scripts/bench/ab.sh pack pr   my-branch
    sudo -E bash -c 'ulimit -n 1048576; bash scripts/bench/ab.sh ab "main=$SD/ab/bundle-main" "pr=$SD/ab/bundle-pr"'

An arm is `LABEL=BUNDLE` followed by any `VAR=value` words that override the
recipe for that arm only (`"x=$B TL_XE=2"`); `BENCH_ENV` overrides it for
every arm. The recipe runs TL_XE=4 (the leader orders, its sealer builds the
receipts); `"old=$B TL_XE=3"` or `BENCH_ENV=TL_XE=3` runs the mode it ran
before Dec 11 2026. Two arms on one bundle are an A/A, the noise floor. `N` (6)
rounds; the order flips every other round (A B, B A, ...); each run starts
after `drop_caches` and `REST` (15) idle seconds. One run takes ~2.5 min,
so N=6 with two arms is ~30 min. `VERIFY_LAST=1` adds one run of the first
arm with the Rust replay of the chain it built.

Results: `$SD/ab/RUNID/` holds `runs.tsv` (one row a run: round, arm, tag,
tps, eq_block_ms, p50, p90, gate MHz, valid, run MHz), `sum.txt`, `host.txt`
(host line, recipe, head) and each run's log and turbostat samples.
`ab.sh sum [RUNID]` re-prints a summary.

## What it reports

- **tps**, the primary number: the transfers of the window's blocks over
  its span. The window runs from the first block with a transfer + `WARM_S`
  (10 s) to the last one - `DRAIN_S` (5 s), so txgen's start, the ramp and
  the drain are outside it, whatever their length.
- **eq_block_ms**: `1000 * 32260 / tps`, the time one full block (32,260
  transfers) takes at that rate. 300k tps is 107.53 ms. It is tps restated,
  so empty or partial blocks in the window don't move it the way they move
  a raw block mean.
- block p50/p90 (raw intervals), the mean fill and the empty blocks of the
  window, the clock gate before the run and **run_mhz**, the median busy
  clock of the node's CPUs during the run (turbostat).
- Per arm: n, mean, sd, CV, the 95% interval (Student t). For two arms:
  B - A paired by round, with its interval and a verdict that says win or
  loss only when the interval excludes zero, otherwise noise. Rows that
  failed the clock gate or have no window are listed and left out.

## The recipe, and why

`DS=bloat1gf40k TPS=650000 TXGEN_PIPES=32 LOAD_ACCOUNTS=600 DURATION=27
CPUS=0-23 TXGEN_CPUS=48-95,144-191 TXGEN_VALID_SECS=4 TL_XE=4 TL_XE_SRC=1
TL_FULL_R3=1 MEM_CAP=64G GATE_MIN=3200 VERIFY=0`, on a tmpfs `$SD`, every
CPU's clock capped at 3.3 GHz by `host`. Stage bloat1gf40k once a box
(`sudo -E env DS=bloat1gf40k sh scripts/storage/stage100.sh data`, below).

The default (`PRESET=40k`, Dec 14 2026) offers more than any node takes.
On bloat1gf at 520k offered every arm measured the offered rate: 520-528k
for a whole sealing sweep whose seal times differed by up to 6 ms a block.
Main 2bf936ba9 on bloat1gf40k, c7i.metal-48xl, three rounds of two A/A arms
at each offered rate, interleaved:

| Offered | tps (6 runs) | sd | run_mhz | p50 / p90 ms | stalls |
|---|---|---|---|---|---|
| 650k, VALID_SECS=4 | 450.7k (448.2-452.1) | 1.4k (0.30%) | 3230-3238 | 70 / 75-83 | 0 |
| 800k, VALID_SECS=3 | 438.0k (436.3-439.7) | 1.2k (0.27%) | 3148-3185 | 71-72 / 84-86 | 0 |

650k keeps the node's clock (800k's txgen load costs it ~60 MHz) at the
same spread, so it is the default. `PRESET=520k` runs the recipe below on
bloat1gf (`DS=bloat1gf TPS=520000 TXGEN_PIPES=16 LOAD_ACCOUNTS=300`).

Each choice comes from a measurement on three boxes running the same
bundle (main 86da0b1, Dec 10 2026); Dec 12 2026 the offered rate went to
520k (DURATION 27, the same funds) once nodes at 420-430k (8a356b8) drained
the ready queue at 420k offered and paced, and `steady.py sum` drops a run
whose run_mhz is over 3% under the median (`MHZ_DROP`: a 3207 MHz run at
329k beside 3345-3423 MHz runs at 411-430k):

| Factor | Measured | Recipe |
|---|---|---|
| Offered rate | At TPS=300000 the steady tps was txgen's own rate: 300.6k, 300.6k and 289.8k on the three boxes (offered 298.8k vs 288.6k). About 20% of blocks then took 200-270 ms, each starting with less than one block of transfers in the pool, so the block mean measured the generator. At 360k and 420k offered all three boxes gave 303-312k. | Offer 420k, above node capacity. |
| txgen placement | txgen on CPUs 24-95,120-191 shares socket 0 with the node and drops the node's busy clock from ~3560 to ~2890 MHz (the 8-core gate still reads 3797). | txgen on socket 1 only. |
| C6 | With C6 off, the idle cores sit in C1E and use up the turbo budget: the 8-core gate drops from 3797 to 3200 MHz. | Every idle state on. |
| Clock gate | The 8488C's max is 3800 MHz, so the old 3900 gate never passes. | GATE_MIN 100 MHz under the cap (3200), plus run_mhz recorded. |
| Clock cap | At turbo the node's busy clock follows its own load: 3394-3443 MHz over 10 runs, lower in the busier runs (tps vs run_mhz correlation -0.4 to -0.7), and the tps CV was 0.32-0.34% (N=10, main 164f959, Dec 12 2026). Capped at 3.3 GHz every run sat at 3203-3211 MHz and the CV was 0.155% (N=10, 406.9k, sd 0.6k). | `host` caps scaling_max_freq at 3300000 (`BENCH_MAX_KHZ=0` lifts it). Absolute tps is ~4% under turbo's; compare arms, not boxes. |
| Offered rate (Dec 12 2026) | main 164f959 builds a full block in ~75 ms (~430k). At 420k offered the pool's ready queue drained to under one block every ~4 s and the proposer waited 140-270 ms for transactions (the P line's pace_ms): 1-3 stalls in every window, so txgen set part of the number (N=10: 421.8k, CV 0.17%, steady because txgen's rate is). At 480k the ready queue held ~90-110k all run and the stalls went away (one at most, in 3 of 10 runs). | Raised to 480k here, then to TPS=520000, DURATION=27 (440e753). steady.py counts stalls= and sum prints FEED-BOUND when an arm has any: then raise TPS. |
| txgen pipes (Dec 13 2026) | TPS=520000 with TXGEN_PIPES=12 LOAD_ACCOUNTS=400 offered only 418-446k (each pipe tops out near 34.5k/s, the run's jsonl offered_tps). Nodes at ~475k (main 79d6172) drained the backlog from warm-up and then ran dry: 1-3 stalls in every window, FEED-BOUND. Same box, one run each: 16 pipes x 300 accounts offered 516.8k with 0 stalls; 24 x 200 offered 486k. At 16 x 300, N=10 pairs (a4601a4 vs 79d6172) had 0 stalls in all 20 runs at 456-487k. | TXGEN_PIPES=16 LOAD_ACCOUNTS=300 (still 4,800 senders). Check offered_tps in the results jsonl when a node nears it. |
| Storage | An EBS-backed datadir ran slower than tmpfs (Dec 10 2026, main 8c2aee7); the boxes have no local NVMe. | `host` and `ab` refuse a non-tmpfs $SD. |
| Window | load_sum's whole-run tps includes ramp, drain and startup empty blocks; one figure reported as 121 ms was a p50 of such a window, against ~110.7 ms steady. | Time window, tps primary. |
| Expiring window | tip20's preset signs with `valid_for_secs: 10`, and the expiring-nonce ring (3,000,000 hashes) then admits at most 300k tx/s (docs/ENGINE.md section 10): at 10 s about one block a second came back empty with ~32k ring refusals (invalid 17) while 157-189k transfers sat ready in the pool. N=3 A/B on one box, main 30dca0727 (Dec 10 2026): 10 s gave 304.7k tps (105.9 ms/block, 7-10 empty blocks a window), 4 s gave 344.4k (93.7 ms, every block full), +13.0%, 95% [+12.3%, +13.8%]. | TXGEN_VALID_SECS=4: a 750k cap. |
| Mode | TL_XE=4 (the leader orders; its sealer Z builds the receipts and their root, the filer files the RPC store, the state and receipts roots are taken at the seal): ab.sh N=6 on one box, main e8bfb41 (Dec 11 2026): 375.1k with TL_XE=4 (sd 0.7k), 347.7k with TL_XE=3 (sd 1.2k); TL_XE=3 is -7.3%, 95% [-7.6%, -7.0%], every pair. | TL_XE=4 (the harness's default for an in-memory xe bundle too). |
| Senders | 2 x pipes x accounts may not exceed the dump's 10,000 funded senders, and their funds last ~15.4M transfers. | 12 x 400 = 9,600 senders; 27 s at 520k. |

Noise at this recipe (main 164f959, one box, Dec 12 2026): an N=8 A/A gave
408.2k and 408.7k (CV 0.17% and 0.30%; 16 runs pooled, sd 1.0k, CV 0.24%),
B - A +0.12%, 95% [-0.08%, +0.33%]: noise, every run stalls=0. The 420k
turbo recipe it replaces gave a ±0.58% interval on its N=6 A/A (and 1-3
feed stalls a run). So an N=8 pair resolves about 0.3%; quote a smaller
win only with more rounds.

With the batched sender (BENCH_RPC_BATCH=16, main 64dd3de, Dec 12 2026,
one c7i.metal-48xl, N=10 an arm) the per-run CV stays at 0.3-0.5% whatever
the harness does:

| Run | tps | CV |
|---|---|---|
| BENCH_RPC_BATCH=16 / 4 / 1, interleaved | 438.1k / 433.4k / 417.1k | 0.36% / 0.31% / 0.53% |
| A/A, ASLR off (randomize_va_space=0) | 436.9k vs 438.3k | 0.31% / 0.33% |
| A/A, clock capped at 3.0 GHz (run_mhz 2966-2972) | 422.0k vs 422.2k | 0.40% / 0.50% |
| A/A, 38 s on a richer dataset (BLOAT_BALANCE=2^40-1, a 23 s window) | 431.1k vs 431.7k | 0.65% / 0.48% |

What that rules out: the clock (pinned to +-3 MHz at 3.0 GHz, the CV did
not drop), address-space layout, feed stalls (stalls=0 in every run), and
window length (a longer run is worse: past ~22 s blocks slow down as the
state grows). Front workers are uneven (with 16-call batches the busiest
of 16 takes ~3x the mean's requests, 0.9-1.0 core against 0.07-0.14 for
the idlest), but the spread does not track tps run to run (correlations
-0.3 to +0.4, the sign changing between arms), and no worker saturates.
Inside a run the block interval wanders: 10-block means vary 2.4x more
than independent blocks would, so a ~165-block window carries ~0.4% of
noise by itself. Fixed block-count windows (blocks 100-280 after the first
transfer) gave 0.27-0.36%, no better than steady.py's.

So read an N=10 pair as resolving ~0.5%, not 0.3%: the batched-path A/A
above came out "win +0.30%, 95% [+0.04%, +0.55%]" between two arms on one
bundle. For a call under 0.5%, run N=20 or repeat the pair, and treat a
single N=10 interval that barely excludes zero as noise. Sources checked and ruled out on that box:
NUMA (the node's memory 99.97% on node 0), device interrupts (none on
CPUs 0-23 past the timer), THP (madvise), the page cache (drop_caches and
tmpfs before every run), txgen's own rate (393-415k offered over the run,
no correlation with tps once the pool stays full) and the window's
placement (WARM_S/DRAIN_S of 8-16/3-8 s gave no lower CV than 10/5).

The older noise figures below were measured at the 10 s window, so their
306.1k mean is the ring's cap, not the node's capacity; the node bundle at
main 30dca0727 does ~344k at 4 s (N=3 sd 1.2k, CV 0.34%).

Noise at the 10 s recipe: an N=6 A/A on each of three boxes (36 runs, main
67ff3ee, whose node bundle is 86da0b1's) gave a mean of 306.1k tps, sd 1.9k
(CV 0.63%), every run between -1.2% and +1.9% of the mean. The box means
were 305.4k, 306.0k and 306.8k (±0.2%), and all three A/As said noise, with
95% intervals of about ±0.8% on B - A. So an N=6 A/A resolves a change of
about 1%; resolving less needs more rounds. Single-core speed (openssl
sha256) and memcpy matched across boxes, and the datasets and bundles were
byte-identical: the earlier box-to-box gaps came from the generator and the
host setup, not the silicon.

`host` also sets the governor to performance, turbo on, THP madvise, NUMA
balancing off, and moves device interrupts off CPUs 0-23 and their SMT
siblings 96-119 (irqbalance stopped). The node is pinned with taskset only
(no membind); its memory was all on node 0 in every run we checked.

### Host drift

`ab` checks the host before it starts and again before every run, and
refuses to run (`host settings off`, `host settings drifted`) when
anything `host` sets up is no longer so: shared memory's THP
(`shmem_enabled` advise), THP madvise, NUMA balancing off, the performance
governor, every CPU's `scaling_max_freq` at the cap, irqbalance stopped, and
no process left from an earlier run. Run `host` again, then start a new
`ab`: runs on either side of a drift do not compare.

The leftover processes are what moved the numbers (Dec 13 2026, one box,
lone runs of one bundle): killing `ab.sh` or `xe_box.sh` mid-run leaves the
node (its ~74 processes, the leader busy at ~92% of a core on CPUs 0-23),
its `bench send` and txgen processes and the run's samplers (psamp.py every
10 ms, fwpd.py, turbostat) running. The next run's load then fails (its RPC
port is taken, `something already answers on http://127.0.0.1:18545`) or
shares the node's cores with them: 359-405k beside 452-462k on the same
bundle and box earlier the same session. `host` kills them; `ab` refuses
while any is there.

`shmem_enabled` is not a source: the node's wrapper (`scripts/harness/tempo`,
`TL_SHMEM_THP`, default advise) sets it to advise before every node starts,
so every run's node has always had advise, which is why it reads advise
after any run. Never measured the same: lone runs of main 79d6172
alternated, never 461.5k, 458.9k, 458.1k and advise 461.8k, 460.1k, 461.4k.
`host` sets advise too, so the checks before the first run see what the
later ones do.

## Limits

- Under overload the pool rejects the excess sends (~3.6M of 14M at 420k),
  which costs the node a little, so the number is the node's capacity
  while shedding load. At 4 s the window has no empty blocks; empty blocks
  in a window again mean a cap outside the node (the ring past 750k).
- bloat1gf's funds cap DURATION at 34 s at 420k, 27 s at 520k: a ~12 s
  window, ~155 blocks. A richer dataset (`BLOAT_BALANCE`) does not buy a longer one: with
  `BLOAT_BALANCE=1099511627775` (`stage100.sh data`, 7 s) a 36 s run gave
  the same CV (0.32% at turbo, 21 s window), and a 60 s run halted the
  in-memory node at ~18.9M transfers (fatal 99 in x3_put_nonce_at: the
  nonce store records ran out), so keep a run under ~18M transfers.
  Offered rates above ~520k need more senders than bloat1gf's 10,000:
  bloat1gf40k (below).
- Each run leaves a ~3.5 GB store in `$SD/results`; `ab` deletes it after
  the round (`KEEP_STORE=1` keeps it), since ~50 runs filled the 200G tmpfs.
- Compare arms only within one run of `ab` on one box. Numbers from
  different boxes or days differ by up to ~1%.

## Above 520k: bloat1gf40k

bloat1gf has 10,000 funded senders, and load.sh refuses a run whose
2 * TXGEN_PIPES * LOAD_ACCOUNTS passes them (the recipe's 16 x 300 x 2 =
9,600); their funds last ~23 s at 650k, so DURATION=27 cannot be offered
more than ~520k. bloat1gf40k is bloat1gf's 1 GiB dump with 40,000 signable
senders and `BLOAT_BALANCE=1099511627775` (2^40 - 1, ~210M transfers'
fees each), fixed by its name in scripts/storage/setup.sh (the env's
SIZE_MIB, BLOAT_BALANCE and SIGNABLE are ignored for it). bloat1gf is
unchanged. Stage it once a box (7 s, after `xe_box.sh setup`; the run
imports it on first use):

    sudo -E env DS=bloat1gf40k sh scripts/storage/stage100.sh data

and run `ab` with

    BENCH_ENV="DS=bloat1gf40k TXGEN_PIPES=32 LOAD_ACCOUNTS=600 TXGEN_VALID_SECS=3 TPS=800000"

(19,200 senders a phase, 38,400 of the 40,000 for load.sh's two-phase
check: funds for millions of seconds at any rate; at 1M tps for 60 s each
sender signs ~3,100). TXGEN_VALID_SECS=3 keeps the expiring-nonce ring's
cap (below) at 1M; at 4 s it is 750k. The node's nonce store, not the
funds, still bounds a run at ~18M transfers (Limits).

Measured Dec 14 2026, main cb9548411, c7i.metal-48xl, one arm, N=2,
DURATION=27, the rest the recipe. Offered: txgen's prepared transactions
from 10 s to 25 s into the phase, summed over its pipelines.

| TPS | offered (10-25 s) | tps | p50 / p90 / p99 ms | stalls | run_mhz | valid |
|---|---|---|---|---|---|---|
| 650000, VALID_SECS=4 | 650.1k | 455.6k, 449.9k | 70 / 74-77 / 90-91 | 0 | 3235-3237 | 1, 1 |
| 800000, VALID_SECS=3 | 759.7k, 758.9k | 436.4k, 432.8k | 72 / 86 / 95-99 | 0 | 3098-3174 | 1, 1 |

(The first 800k run had a pinned Rust replay on CPUs 40-47 beside it.)
At 800k txgen offers ~760k (32 pipelines of 3 signers on socket 1's 96
CPUs; 48 pipelines x 400 senders offered 745.6k, the node 436.9k), so
socket 1 alone cannot offer 1M; the node does less than at 650k, at a
lower clock. Some of
txgen's 32 pipelines exit 1 after their phase ("failed to fetch block N
... operation timed out" in their metrics scrape): the load and its
window are complete, so the run stays valid.

## What the chain allows: the expiring-nonce cap

A bench tps is the node's, on a workload whose transactions expire 4 s
after signing. The chain itself admits expiring-nonce transactions (TIP-1106,
every tip20 preset's) at no more than 3,000,000 / W per second, where W is
the longest validity window among the last 3,000,000 of them: the ring
(TIP-1093, a consensus constant from T11) holds 3,000,000 hashes and
refuses a transaction while the slot at its pointer holds one not yet
expired (docs/ENGINE.md section 10). That is 300k tx/s at tip20's own 10 s,
750k at 4 s, 1.5M at 2 s, and 10k for any mix once a single 300 s window is
in the ring; transactions on 2D nonces do not use the ring. So quote a bench
number above 300k only with its window, and never as the chain's
throughput for 10 s clients: this recipe's ~344k (main 30dca0727) is above
what tip20's default window allows on a real chain. Raising the cap takes
a larger ring or a ring filed by expiry, each a hard fork (ENGINE.md's
options table).
