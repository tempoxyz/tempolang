# lane 3 part B handover: machine model check

Branch wip/lane3-model-check (base: wip/a145-insns, 44729730 + 6b1a1b73).

- scripts/bench-box/model-check.sh <ref>: builds the replay follower as ab.sh does,
  keeps its program for tlc build0 syms / insns, replays the synth chain under perf stat
  and perf record (cycles:u, instructions:u, branch-misses:u, L1-dcache-load-misses:u),
  classes every sampled instruction with target_zen4.tl's TZ_K_* map and prices it with
  TZ_C_*: per-function and per-class model vs measured cycles. Tested offline on a Hand
  with synthetic samples (classifier, joins, report); not yet run on a box.

State:
- [ ] run on the bench box (EPYC 9254): bash scripts/bench-box/model-check.sh <ref>
      (needs perf: linux-tools for the box kernel, kernel.perf_event_paranoid <= 1)
- [ ] docs/PERF.md model check row + target_zen4.tl value proposals from counters
- [ ] A/B wip/lane3-ab-tripweight (rc_use loop weight from sf_iters trip bounds)
- [ ] A/B prefetch distance from TZ_DRAM_LAT (par_ahead.tl, import.tl)
