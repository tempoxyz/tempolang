# The fixed part of an n4 height (Dec 11 2026, main ced7122)

A height is build + the part that does not shrink with block size: the block reaching the next leader,
its verify and vote, and the quorum before its build starts. This traces that part on n4
(scripts/netbench/n4.sh, c7i.metal-48xl, TL_XE=3, RATE 190000, every run replay OK unless said).

## Breakdown

stages.py's critical path over 190 heights (29,987 transactions a block):

| Term | ms | What it is |
|---|---|---|
| build | 87.4 | the leader's build (wait_us) |
| send | 1.6 | the broadcast on the leader's thread |
| propagate | 25.8 | the leader's P line to the next leader reading the channel 3 block |
| queued | 25.5 | the block's arrival to node_verify's verdict, less verify: mostly the stream's tail |
| verify | 18.9 | node_verify's finish (vt_at): receipts root 12.2, state root 3.8, the rest ~3 |
| rest | 12.7 | the vote round, the certificate and the next build's start |
| interval | 195.8 | |

One height (263, leader v1, next leader v0; t0 = v1's P line):

- **Delivery.** The followers read the channel 3 block at t0 + 20, 25 and 29 ms (medians over 174 heights: 19, 25,
  29). The v1 stream (TL_BP=1) had already carried every transaction during the build (part 0 at t0 - 31); its final
  part arrived within ~5 ms of the block, either side.
- **Verify on v0.** node_verify starts 2 ms after the block, runs the 11.8k of 29.2k transactions the stream had not
  run yet (tail_us 22 ms), then finishes (18.8 ms: receipts root 12.2, state root 3.8). Notarize vote at t0 + 63.
- **Quorum.** v2 and v3 vote at t0 + 67 and t0 + 70; v0 starts building 264 at t0 + 73 and proposes at t0 + 191.

Fixed part ~73 ms = delivery ~20 + verify-to-vote ~43 (2 queued + 22 tail + 19 finish) + quorum-to-build ~10.

## Why the stream falls behind: one busy thread

perf on a follower's consensus process over 8 s of steady load (scripts/prof.sh attach): 29,227 samples of a possible
32,000, so the thread is ~91% busy. Inclusive shares: the stream's chunks (vg_sv_pump, xe_sv_chunk) 26.6%,
node_verify (tail and finish) 17.7%, finalization (node_fin1) 15.6%, its own proposals 11.5%, intake (spv_pump_for)
10.8%, the receipts root (xsl_mpt_root) 5.8%. Inside the chunks, xe_hot_put 13.5% (x3_put_nonce_at 9.8%: the
expiring-nonce writes) and x3_prep 5.9%. A chunk runs at ~3.2 us/tx against the leader's ~1.95, so with the leader
producing ~0.5k tx/ms the follower is ~12k transactions behind when the block lands.

## What was tried

| Change (one run each unless said) | tx/s | Result |
|---|---|---|
| main | 154.0k, 157.8k | interval 195.8, propagate 25.8 |
| TL_SVER_K=2048 (bigger stream passes) | 139.4k | propagate 47.9: a pass holds the thread, so reads wait |
| TL_BP_V=2 TL_BP_CH3=0 (short ids, no channel 3) | 56.1k | 98 empty blocks, verify 107 ms: v2 parts leave only after the seal, so nothing overlaps the build |
| TL_NSEND_N=3 (a sender per peer) | 153.8k | arrivals 18 / 20.5 / 23.5 ms against 19 / 25 / 29: the first copy's ~18 ms is not the sender |
| verify's receipts root on TL_XE_SEALH's helpers (receipts posted, state rooted meanwhile, then taken) | 6 pairs below | receipts + state root 15.5 -> 11.2 ms on full blocks, but finish 20.4 -> 19.7 and no throughput gain: not landed |

The helper A/B (main against main plus the helper verify, 6 alternating pairs, every replay OK; a pair lost to a
full tmpfs was run again): main 144.3, 154.3, 155.9, 156.5, 156.3, 156.1k (mean 153.9k); with it 157.9, 153.5, 157.7,
153.0, 156.1, 155.6k (mean 155.6k), 2 wins and 4 losses, the mean carried by main's first run (144.3k, 2 empty
blocks). Within noise, so it is not on main; the finish moved the time rather than removing it.

## Next

- **Delivery (~18-20 ms).** The channel 3 block repeats 8 MiB the v1 stream already delivered, and the followers only
  finish once it is read. A v1 final part carrying the header and trailer bytes (as version 2's does) would let a
  tempolang follower rebuild the block from its stream and finish at the final part, with channel 3 kept for peers
  that do not stream (TL_BP_CH3's HELLO rule). Node-to-node only, no consensus change.
- **The thread.** Finalization (15.6%) and intake (10.8%) share the thread that runs the stream; any of it moved off
  lets the stream keep up with the leader and shrinks the tail (22 ms).

## Conflict counter (build_before_notarize.md, step 1)

TL_XE_CF=1 prints, on each XP line, the proposal's hot transactions (cf_n) and those whose sender (cf_s), recipient
(cf_r) or either (cf_a) the block before it wrote (xe_x3.tl x3_cf_*: marks per account index at each seal and verdict;
default off: it walks a block's records twice on the seal's and the verdict's path, and one run with it on gave
148.0k). On n4 (1,000 senders, ~30k
transactions a block) it is 100%: 5,505,645 of 5,505,645 transactions over 177 blocks. The pipelined build of that doc
would re-execute everything under this load, so it stops there for n4; real traffic's rate is what TL_XE_CF=1 is for.
