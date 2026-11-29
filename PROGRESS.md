# wip/l1-rewind progress

Base: origin/main 06f463a4. Commits: fix(tl0c) t0_rewind/ic_rewind/ic_align, docs(tl0c), test(tl0c) insns_rewind, build(seed).
Seed sha256 10ea8eb1168aa1dff44985d5588f69b48890b90da0b23733670822812bbbdad7 (fixed point; main's seed builds the same bytes from this source).

- gen.tl: every code rewind (15 sites) goes through t0_rewind(l); events past l move to l (cost.tl ic_rewind). Code byte-identical.
- cost.tl: ic_align before each bound: events in order, inside [fp0, fp1], on instruction boundaries; else error 138.
- Bounds that change (all down, no verdict changes): vs_wake 70->69, rcw_cls 768311->768310, prl_job 9098->9097,
  prl_slot 9365->9362, xq_reserve 103/104->99, xq_aput 205/206->201, r3p_sum -32.
- Tests at 2eb3db3b: tl0 356/0, safety 729/0, fuzz_tlc 43/0, insns_mono ok, check0 0 violations, scorecard ok, meter ok, bootstrap ok.
