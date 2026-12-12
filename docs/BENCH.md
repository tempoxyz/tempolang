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

`DS=bloat1gf TPS=520000 DURATION=27 CPUS=0-23 TXGEN_CPUS=48-95,144-191
TXGEN_PIPES=12 LOAD_ACCOUNTS=400 TXGEN_VALID_SECS=4 TL_XE=4 TL_XE_SRC=1
TL_FULL_R3=1 MEM_CAP=64G GATE_MIN=3700 VERIFY=0`, on a tmpfs `$SD`.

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
| Clock gate | The 8488C's max is 3800 MHz, so the old 3900 gate never passes. | GATE_MIN=3700, plus run_mhz recorded. |
| Storage | An EBS-backed datadir ran slower than tmpfs (Dec 10 2026, main 8c2aee7); the boxes have no local NVMe. | `host` and `ab` refuse a non-tmpfs $SD. |
| Window | load_sum's whole-run tps includes ramp, drain and startup empty blocks; one figure reported as 121 ms was a p50 of such a window, against ~110.7 ms steady. | Time window, tps primary. |
| Expiring window | tip20's preset signs with `valid_for_secs: 10`, and the expiring-nonce ring (3,000,000 hashes) then admits at most 300k tx/s (docs/ENGINE.md section 10): at 10 s about one block a second came back empty with ~32k ring refusals (invalid 17) while 157-189k transfers sat ready in the pool. N=3 A/B on one box, main 30dca0727 (Dec 10 2026): 10 s gave 304.7k tps (105.9 ms/block, 7-10 empty blocks a window), 4 s gave 344.4k (93.7 ms, every block full), +13.0%, 95% [+12.3%, +13.8%]. | TXGEN_VALID_SECS=4: a 750k cap. |
| Mode | TL_XE=4 (the leader orders; its sealer Z builds the receipts and their root, the filer files the RPC store, the state and receipts roots are taken at the seal): ab.sh N=6 on one box, main e8bfb41 (Dec 11 2026): 375.1k with TL_XE=4 (sd 0.7k), 347.7k with TL_XE=3 (sd 1.2k); TL_XE=3 is -7.3%, 95% [-7.6%, -7.0%], every pair. | TL_XE=4 (the harness's default for an in-memory xe bundle too). |
| Senders | 2 x pipes x accounts may not exceed the dump's 10,000 funded senders, and their funds last ~15.4M transfers. | 12 x 400 = 9,600 senders; 34 s at 420k. |

The noise figures below were measured at the 10 s window, so their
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

## Limits

- Under overload the pool rejects the excess sends (~3.6M of 14M at 420k),
  which costs the node a little, so the number is the node's capacity
  while shedding load. At 4 s the window has no empty blocks; empty blocks
  in a window again mean a cap outside the node (the ring past 750k).
- bloat1gf's funds cap DURATION at 34 s at 420k, 27 s at 520k: a ~12 s
  window, ~155 blocks. A richer dataset (`BLOAT_BALANCE`) would allow longer runs.
- Compare arms only within one run of `ab` on one box. Numbers from
  different boxes or days differ by up to ~1%.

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
