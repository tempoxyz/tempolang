# PROGRESS (wip/l1-step)

Step-aware trip counts for linear @insns forms (tl0c/cost.tl, safety.tl sf_iters).

- [x] fix: ic_lin_site cleared caller coefficients mid-walk (reordered sizes lost their coefficient)
- [x] fractions n / d as coefficients (ic_q*), parse/print K * p / D, exact stated comparison
- [x] (p + r) / K trips: x < p, x <= p, p - x >= C, x + C <= p, down-counters, tightest conjunct
- [x] tests/tl0 insns_step*, insns_lin_order; tests/safety ok_insns_step, reject_insns_step_over, reject_insns_lin_order; fuzz pin 0x3a840000
- [x] ptrace single-step of insns_step's functions at sizes 0..300: 0 over the form (least slack 1..6)
- [x] seed fixed point (sha256 bb5d4db91e9c7943401f13cd8542d67d50a23c338e57957760bafd0324870e4b), bootstrap ok
- [x] GROUP=core ONLY=tl0 376/376; drivers tests/safety 753/753; tests/fuzz_tlc 44/44
- [x] check0 over tlc.files: unproven 13 raw 5 violations 0 (main the same); scorecard ok; meter ok (95.2%)
- [x] insns_mono ok: checked 5828/6403/6653/6296 (main 5824/6401/6651/6292), violations 3/9/10/4 (all listed, unchanged)
- [x] @insns identity over 68 programs: verdicts unchanged, 21 bounds down, 0 up; validator codegen byte-identical
