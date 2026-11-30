# wip/lane3-inline: inlining later-defined callees

## What the xe_tx call class is
xe_cg (scripts/engine/xe_cg.sh) at main 0d54265d1: 1,170.2 instructions an iteration
(xe_tx 729, xe_batch 190, xe_seen_kfind 106.4, kdel 73.4, kput 71.4); call class 102.

Every call class instruction on the xe_tx path belongs to five real calls:
xe_batch -> xe_tx (1 + xe_tx's own entry and exit, 28 with its 4 call
instructions), xe_tx -> xe_seen_kfind x2 (18 each), xe_seen_kdel (16),
xe_seen_kput (21). Statically xe_tx calls only those three probes
(objdump of the kernel bench: xe_seen_kdel x1, xe_seen_kfind x2,
xe_seen_kput x1). xe_spend, xe_sst_gas, xe_cfg_gas, xe_out, xe_res_fee,
xe_count, xe_none, xe_slow, xe_ws4, xe_ws_bal and xe_eq32 are already
inlined: they come before xe_tx in xe_kern.tl and are under IL_SMALL.

The probes stay calls because of il_can's size rule: expanded token costs
(approximate) kfind 127 + xe_eq32 60 = 187, kput 171 + 60 = 231, kdel 158,
all over IL_SMALL = 128 and under IL_MAX = 256, and xe_tx's sites are not
in a loop. Ordering, typed lets, the parameter limit and il_big are not
the cause for any of them. Inlining them (il_hot, PERF.md) cut 90
instructions a tx and ran slower.

## The change
il_order (gen.tl): il_can and il_kcan also inline a callee defined after
the caller, at a call in the caller's own body (inline level 0), when the
callee is @total (not @trusted), on no call-graph cycle (sf_cyc) and has
no @insns, @cost or @event. Inside an inlined body only functions before
that body's own are inlined, so inlining cannot recurse.

Restrictions came from the gates: a later cycle member grew @rec bounds
(tests/safety/ok_insns_rec), and later @trusted or budgeted callees
changed what tests/safety/ok_insns_* measure. tests/crypto/ctlint/x86bad.tl's
plain gets a typed let so its planted call stays a call.

## Measured (hosted Hand, counts only)
- xe_cg: unchanged (kernel 699.2 -> 699.1; per function identical).
- tlc: 1,963,475 -> 2,037,203 bytes.
- ft_budget (expiring / txg): 43,888 / 46,576 -> 43,425 / 46,105 (-1.05% / -1.01%).
- validator (default build): 6,577,349 -> 6,913,221 bytes (+5.1%); static
  instructions 1,539,171 -> 1,613,118 (+4.8%).
- gates80 at c318b3e65: green apart from scorecard dup_bodies 37 > 36 (as
  on main) and host process-limit failures; those reran alone and passed
  (fee, store, node/check0, xe_m1, node/benef, node/par, fuzz_tlc,
  bugrev/d3_vpx_churn); tlnet rpconly, fetch_blocks and mixnet_follow are
  the known host failures.

## Box A/B still to run
xe_kern 20k/1M parts 0/7 N=8, xe_sys bal/probe, replay N=8 ab.sh.
