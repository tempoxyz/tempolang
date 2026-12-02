# IFACE search log

Rule (Georgios, Dec 1 18:45 PST): on a <~1% plateau, switch optimizer kind (model, strategy or context); stop only when every kind plateaus from the same best.

| date | metric | before | after | commit/box | optimizer (model, strategy, context) |
|---|---|---|---|---|---|

## x3_imp on public-mix (Dec 1)
- E1 profile (ae0524e70, 8,998 tx/s, PROV=3, no callchains): v2l_slo 21.6% of L.
- x3_imp_us = x3_l_ius = imp_execute of the general segment, not a state import.
- v2l_slo callers: v2l_*_scan (non-owner readers only), v2l_it_slots via d3_any_stored/d3_stored_left (unknown stored root), v2q_scan via d3h_build/d3h_tokchk, d3e_rebuild.
- Next: callchain on L over the cold window with counters d3_n_unk, d3_n_kpops, v2lu_rebuilds; then A/B N=3 vs default disk3.

## x3_imp callchain (Dec 1, box pyramid-prd-x3imp-0dcc AMS, 9d9d53b87 = ae0524e70 + IFP counters, bloat1gf public-mix 40k, cold 60 s, N=1)
- Default (TL_XE_SRC=1 so TL_D3X_VSCAN=1): 8,119 cold tx/s; ifp_rscan=1, union merges 0. v2l_slo 15.0% self, under v2l_slot_scan 18.6% <- v2l_slot <- v2_slot_k <- sd2r_slot <- tp_miss_slot <- d3_slot 28.6% <- bk_state_sload <- imp_execute (general segment).
- TL_D3X_VSCAN=0: 9,807 cold tx/s (+20.8%); union on (218 merges); v2l_slo gone, v2lu_slo 3.0%; d3_slot still 19.7% incl.
- Not d3_any_stored: ifp_unk=0 in every run.
- Cause: TL_D3X_VSCAN defaults on with TL_XE_SRC=1 (44da217aa, Nov 30), which assumes L's misses are rare; public-mix is 79% general.

## VSCAN auto (Dec 1, box x3imp-0dcc)
| date | metric | before | after | commit/box | optimizer |
|---|---|---|---|---|---|
| Dec 1 | public-mix cold tx/s, xd3 SRC=1 | 8,338 (VSCAN=1, N=3) | 9,953 (auto EMA 1/8 @2048, N=2) | 9aa46b1d9 / x3imp-0dcc | claude opus, reflective edits from the callchain + per-block counters (data-driven threshold), same context |
Rules tried: single view >256 (fired on tip20 startup burst), 8 in a row >256 (fired late on public-mix: 1.37M scans), EMA 1/8 >2048 (clean split).

## The remaining public-mix gap (Dec 1, from node logs)
- SRC=1: hot 151k, gen 675k; x3_why 67 (account index or token ids full) 597k. SRC=0: hot 1.28M, gen 365k (67: 219k).
- TL_V3_PF defaults to 0: no block-begin prefetch in either.
- Suspect: xin_acap's default of 131,072 without TL_XE_ACCTS (the REAL_STATE rows set 262144). Next: an A/B of TL_XE_ACCTS=262144 and 1048576 with SRC=1.

## xin-acap A/B (Dec 2 00:13 PST, box xinacap-920d)
- ACCTS=262144: 10,684/11,031, 67 ~520k. ACCTS=1048576: 15,886/15,702, 67 ~0. SRC=0: 17,409/17,431.
- The E1 gap is config: xin_acap's default of 131,072 plus VSCAN=1. Left: ~9% SRC=1 vs SRC=0 (hot 1.20M vs 1.50M).
- VSCAN=2 switched late in b1 (753k searches).

## Intake knobs (Dec 2 00:38 PST, box x9pct-975e), all arms ACCTS=1M
- p SRC=1: 15,655/15,446 (sent 21.8k). q plus RPCW=8 HOLD=110000 PENDING=120000: 15,870/15,691 (noise). r SRC=0: 16,366/16,564 (sent 27.3k).
- SRC=1 is intake-bound (admission in the consensus process). ACCTS=1M also caps xi, which hurts SRC=0 (67 ~215k).

## fix 1, TL_XE_BT0 (Dec 2 02:01 PST, box xebt0-c32a), main 81effe384 + fix 1, VSCAN=1 base
- public-mix 1M: off 11,418/11,388, on 11,460/11,488 (+0.6%, noise). tip20 proxy CPUS 0-15: off 76.0k/76.5k, on 75.8k/76.0k.
- Not shipped. Ready at selection ~4k, 3.7 ms after xin_lstep: drain timing isn't the limit.

## Optimizer switch on the remaining ~9% (Dec 2 02:05 PST)
- Two of my own hypotheses came back flat (time cap after the finalize poll, drain timing): plateau. Switched kind: a fresh agent, gemini-4-neon (antigravity harness), fresh context, asked to find the cause from the traces.
- For the rerun once the VSCAN=2 and ACCTS PRs land (from SCHED): per capped block, log xpp_xns against x3_pf_block's prefetch time. If the learned cost carries the prefetch, the fix is in xpp_xns's sampling (xe_pipe.tl).

| Dec 2 | remaining ~9% (SRC=1 vs 0) | 2 own hypotheses flat | cause found: general txs admitted on L via rfr/pl_admit, txgen's 500-concurrency stall, plus vr_fr_drain's 16-request deadline check | traces in ~/w/*-box | gemini-4-neon (antigravity), trace analysis, fresh context: this kind found it, try it first next time |

| Dec 2 03:29 PST | public-mix SRC=1 1M cold tx/s | 15,524 (GDRAIN=0, median of 3) | 18,033 (GDRAIN=1, median of 3, +16.2%) | 06633db0b / xegd-5926 | cause from gemini-4-neon trace analysis (fresh context); fix from me with ALLOC's review |
- p99 block interval rises (~600 to ~935 ms): look before the default goes on. The GADM (#1067) arm crashed over disk3 (a forked reader without a reader slot). The 4,000-concurrency arm failed (bench send flag).

| Dec 2 04:18 PST | public-mix SRC=1 1M cold tx/s (xe_box d3run) | 15,569 (GDRAIN=0, median of 3) | 18,615 (GDRAIN=1, median of 3, +19.6%; g1 Rust-replayed all_ok, 376 blocks) | 07937d423 / gdflip-0379 | same as above |
- GDMAX=128: 16,465 (cap kills most of the gain). ahead=0 everywhere (the chain-clock theory is out). The p99 tail is periodic, every ~43 blocks, and mostly not pace: store-side?

## RDCH and GADM (Dec 2 04:58 PST, box xerdch-3ba6)
- p99 confirmed: every >800 ms interval is a 600-1,050 ms re-read view advance (radv). TL_V2_RDCH=1 doesn't shorten them. W1 owns it (advance between blocks next).
- 2nd replayed GDRAIN=1 chain: gv 18,500, Rust all_ok 375 blocks.
- GADM alone (#1067): 17,156, sent 35k, 95% of blocks cap-bound: L-bound. GDRAIN alone is higher (18.5-18.8k).

## TL_V2LU_KEEP (Dec 2 07:19 PST, box xeluk-e0f3), N=3
- KEEP=0 18,531/18,697/18,635; KEEP=1 18,648/18,460/18,649. Advances 683-1,031 ms against 614-1,014 ms. Only the second post-adoption advance goes (430 → 55 ms). VSCAN=1 14,628, with no advances.
- The bulk of the advance cost is elsewhere (v2_rd_load index reload?). Asked W1 for v2lu counters on the stx line.

## Post-adoption advance profile (Dec 2 07:36 PST, box xeadv-ee5c)
- sd2r_advance 11.8% of L (KEEP=0), 9.9% (KEEP=1); v2lu_add → v2lu_before → v2l_scmp is ~80% of it. Memcpy is negligible.
- ~15-20 ms per layer appended (40-64 layers an advance). The fix is W1's (a): the stager publishes its union.
