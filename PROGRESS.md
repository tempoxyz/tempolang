# PROGRESS (wip/l1-sites)

Call-site bounds in tl0c/cost.tl, on origin/main 1def5bc0 (step-aware trips landed).

- [x] 1 inlined body's parameter = its call's argument (ic_arg_res): constants/bounds and the caller's size (M q + A) through every inlined level; calls, inlined loops, @jit forms
- [x] 2 whole trips at numeric call sites (ic_ss*: exact form X + R p + up to 4 terms B floor((p + r) / K) beside the rounded one); cycle walks keep the cycle's form
- [x] 3 keccak256_many: its loop over cnt is bounded (cnt); what is unbounded is keccak256 at lengths read from memory. Fix: the report names that size (unbounded size n of keccak256), not the loop. A real bound needs a length cap (API change), not done
- [x] 4 ct_keccak_f_ref @event (k_use_ref set only by crypto/drivers/keccak.tl, crypto/drivers/keccak_many.tl, store/drivers/keccak_test.tl); cost_events 2 -> 3
- [x] tests/tl0 insns_site, insns_site_over, insns_whole, insns_whole_over, insns_lin_why; tests/safety copies; fuzz pins 0x3a850000, 0x3a860000
- [x] ptrace single-step: 3,212 generated call sites (w136, two loops, arms, loop around call, w64, inlined p + c / p * c / two-level / symbolic chains at 0..300): 0 over, least slack 0..2
- [x] seed fixed point 3ebc189b041c2bb2576cf08f2ac6af0164907c9a7f9adb78c2e4cc069ed83bdc, bootstrap ok
- [x] GROUP=core ONLY=tl0 381/381; tests/safety 765/765; tests/fuzz_tlc 46/46
- [x] check0 unproven 13 raw 5 violations 0 (main the same); scorecard ok; meter ok 95.2%; insns_mono ok (checked 5928/6571/6822/6400, violations 3/9/10/4)
- [x] @insns over every program carrying it + validator builds: verdicts unchanged, 30 bounds down, 0 up; all functions of nb/disk3/xe/full: only down or newly bounded
- [x] codegen byte-identical vs main's seed: nb, full, disk3 (PIPE_PROPOSE=1), xe

Before (main 1def5bc0) -> after:

| fn | build | before | after |
|---|---|---|---|
| hd_kc | disk3 | 298,972 | 55,319 |
| prl_job | disk3 | 9,097 | 9,097 (hd_kc at its @cost 9,000) |
| rcw_cls | disk3 | 1,466,195 | 561,037 |
| eb_nonce | disk3 | 1,169,997 | 267,015 |
| hd_is_tip20 | nb | 13,500,484 | 216 |
| hd_ftn_seen_slot | nb | 931,356,380 | 46,782 |
| hd_ftn_mark | nb | unbounded (loop) | unbounded (size n of keccak256, via keccak256_many) |
| hd_ftf_resolve | nb | 7.62e16 | 2.09e15 |
| hd_ftf_pre | nb | 1.81e17 | 4.62e15 |
| hd_ftf_post | nb | 3.62e16 | 9.24e14 |
| hd_ftt_call | nb | 1.90e17 | 5.19e15 |
| hd_ft_admit | nb | unbounded (hd_eq loop) | same |
| xq_cp | xe | 8,306 | 8,306 |
| xq_copy | xe | 2,140,077 | 2,140,077 |
| xk_intern | xe | 363,116 | 83,846 |

Left: hd_ftf_* / hd_ftt_call are dominated by hd_ent (hd_acct, sx_sfind_s ~1e14 each); hd_ft_admit by hd_eq's loop (two steps, +8 or +1, with a continue: no step shape).
