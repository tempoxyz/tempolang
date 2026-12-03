# x3 emit instruction / time counters (measurement only, not for main)

Instrumentation SCHED used to split TL_XE=3's hot emit (xe_x3.tl xe_hot_put) on the offline builder.
Nothing here is meant for main: it prints extra `bwm<i>=` fields on the builder's RESULT line.

## Apply

    python3 -I scripts/engine/insns/inst_emit.py src-tl/xe/xe_x3.tl   # the second commit on this branch already did

Counters (totals over the run; divide by x3_hot for per hot tx):

- bwm0: inside xn_root_early (store/state_r3.tl sr3_early) from x3_r3_tick; bwm1 its calls
- bwm2: x3_put_bal's dirty-cell loop (r3 ticks included); bwm15 its cells
- bwm3: fee manager / collected fees
- bwm4: x3_put_nonce_at's evicted-seen zeroing loop
- bwm5: the new seen + ring loop; with TL_BWM_FINE=1, bwm6 seen inserts, bwm7 ring writes
- bwm8: ring pointer
- bwm9: sx_reset; bwm10: the final xn_root_early; bwm11: xn_jmark
- bwm12: hot txs; bwm13: the whole write part of emit (t0 to the jmark)

Units: ns (import.tl imp_fast_ns) by default; TL_BWM_INS=1 counts user instructions instead
(import.tl imp_ins_now: needs the builder's perf counter on, its 10th argument = 1).

Per streamed r3 record = bwm0 / (records streamed). With the default cadence the records streamed
are the segment's writes (x3_r3_tick's n): ~5.25 a hot tx on txgen's tip20 load (2.27 balance cells,
~0.98 evicted seen, 1 seen insert, 1 ring slot). SCHED's figure: 1,862 instructions a hot tx,
~355 a record, on fd84584a7.

## Input and run (what SCHED used)

    XE_PIPE=1 XE=3 FULL_R3=1 TXG=1 ACCOUNTS=200000 PER=4 VALID=25 sh scripts/node-build/bench.sh ...
    # keep the bench's built binary and its input (in-<key>), then:
    sh scripts/engine/insns/run.sh <binary> <tag> TL_BWM_INS=1      # NBC=1 for the perf counter

run.sh runs `<binary> 900 0 0 0 $NBC 0 0 1` with TL_XE=3 TL_FULL_R3=1 TL_NB_RING=3000000 over the input
(28 blocks, 753,664 hot txs, blocks of up to 32,768; ~3M ring slots, ~2.3M seen entries, 400k balances,
slot table 33.5M cells) and parse.py prints the per-hot-tx split. Edit run.sh's input path and cache dir.
