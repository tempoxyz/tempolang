# lane3 A/B session: machine-derived codegen constants

Base: origin/main 13034ada. Each arm is base + one commit: one constant in
src-tl/tl0c/target_zen4.tl and the seed rebuilt by bootstrap --update to its
fixed point (branch wip/lane3-ab-<arm>).

| arm | change | branch head | status |
|---|---|---|---|
| ilsmall192 | TZ_IL_SMALL 128 -> 192 | 46e6a1c3 | run (first) |
| loopw2 | TZ_LOOP_W_LOG2 1 -> 2 | 663e112c | run |
| loopw3 | TZ_LOOP_W_LOG2 1 -> 3 | b21ec9c0 | run |
| ilmax512 | TZ_IL_MAX 256 -> 512 | 43f40e95 | optional: ft_budget +2.1% |
| rcmin2 | TZ_RC_MIN 3 -> TZ_RC_MIN_DERIVED (2) | not pushed | rejected: error 136, xsl_put 89 > 85 (src-tl/tests/xe_seal) |
| ilsmall | TZ_IL_SMALL -> TZ_IL_SMALL_DERIVED (12) | not pushed | rejected: validator error 136, vs_job 70 > 61 |
| ilsmall64 | TZ_IL_SMALL 128 -> 64 | not pushed | rejected: error 136, xq_slot 116 > 111 (xe_sys/xe_cg program) |

Counts (hosted Hand, deterministic): xe_cg.sh instructions per op for tl
(bal, probe) and per transaction (xe_tx); validator and follower R+X segment
bytes; tests/node/ft_budget exec_ins_tx (expiring / txg).

| arm | bal | probe | xe_tx | validator text | follower text | ft expiring | ft txg |
|---|---|---|---|---|---|---|---|
| main | 256.0 | 173.5 | 725.7 | 6,568,303 | 5,822,760 | 52,469 | 55,584 |
| ilsmall192 | 256.0 | 173.5 | 664.7 (-8.4%) | 7,702,140 (+17.3%) | 6,667,009 (+14.5%) | 51,349 (-2.1%) | 54,385 (-2.2%) |
| loopw2 | 256.0 | 176.5 (+1.7%) | 729.7 (+0.6%) | 6,596,675 (+0.4%) | 5,847,325 (+0.4%) | 52,537 (+0.1%) | 55,652 (+0.1%) |
| loopw3 | 256.0 | 180.5 (+4.0%) | 729.7 (+0.6%) | 6,614,168 (+0.7%) | 5,862,799 (+0.7%) | 52,559 (+0.2%) | 55,674 (+0.2%) |
| ilmax512 | 256.0 | 173.5 | 725.7 | 6,713,647 (+2.2%) | 5,929,386 (+1.8%) | 53,570 (+2.1%) | 56,666 (+1.9%) |
| rcmin2 | 256.0 | 173.5 | 729.7 (+0.6%) | 6,570,396 | 5,824,826 | 52,819 (+0.7%) | 55,984 (+0.7%) |
| ilsmall64 | (xe build fails) | | | 5,062,410 (-22.9%) | 4,474,594 (-23.2%) | 55,576 (+5.9%) | 58,751 (+5.7%) |

Checks per surviving arm: validator (scripts/node-devnet/build-validator.sh
seed/tlc) and follower (STATE_FILES=full scripts/node-follow/build.sh
tests/crypto/tlc.sh) build; every src-tl/tests/*.files program (113) compiles
with the arm's seed; ft_budget within budget; a 6-block synth chain (synth.sh
BLOCKS=6 TXS=16000 ACCOUNTS=100000, built by main) replays with 6/6 state,
receipts and bloom roots.

The loop-weight arms count more instructions (register saves and restores)
for fewer memory operands, so only cycles decide them; ilmax512 adds
instructions with no cut in calls on the measured paths.

## Session (bench box, from the repository root)

    git fetch origin && git checkout --detach origin/wip/lane3-ab-session
    bash scripts/bench-box/lane3-arms.sh

Optional arm: ARMS="ilsmall192 loopw2 loopw3 ilmax512". Expected: about 6 min
an arm for replay (builds and 16 runs of the 200-block chain; +15 min once
when WORK has no synth-200-16000-100000), about 2 min an xe round for base +
3 arms: about 35-50 min in all, within BUDGET_MIN (95).

Outputs: WORK/lane3-arms/<id>/log (ab.sh summaries per arm, xe summary),
replay-<arm>.log, xe.runs, xe.summary.

## Results (m4-metal-large FRA, EPYC 9254, Nov 29; session 17 min + perf stat 3 min)

- ilsmall192: replay +0.23% CI [-26.5, 125.2] noise; xe_kern parts=7 +5.3% slower at both
  account counts; perf stat cycles -1.1%, instructions -1.5%, ic misses +1.0%, frontend
  stalls 7.98% -> 8.18% of cycles. Rejected.
- loopw2: replay -1.05% CI [-300.0, -145.3] loss; xe probe +4-5% slower. Rejected.
- loopw3: replay -1.59% CI [-426.5, -251.3] loss; xe probe +4.5-5.3% slower. Rejected.
- On main 36ff1b42 (ratcheted @insns budgets) loopw2/loopw3 trip xe_adm and xe_aix (136);
  ilsmall192 still builds every test program.
- No arm landed. PERF rows for all seven arms in docs/PERF.md.

