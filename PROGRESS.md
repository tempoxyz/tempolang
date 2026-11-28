# lane 3 part B handover: machine model check and model-derived A/Bs

No box yet (box queue: lane 2, lane 1, then lane 3 when handed over). Everything
below is built and checked on the hosted Hand; the box session is only runs.

## Branches
- wip/lane3-model-check (on wip/a145-insns): scripts/bench-box/model-check.sh,
  class-mix.sh, zen4-model.awk; ARCHITECTURE.md note under "The machine description".
- A/B arms, all on wip/lane3-md-consts (3ff34e00, byte-identical code to a145):
  - wip/lane3-ab-loopw  (0e3ef463): rc_use weight per loop = min(trip bound, 2^TZ_LOOP_W_DERIVED),
    2^5 without a proven bound (gen.tl rc_loop_sh from cost.tl ic_trip). Seed rebuilt, bootstrap ok.
  - wip/lane3-ab-loopw5 (b6e473d1): control, flat TZ_LOOP_W_LOG2 = TZ_LOOP_W_DERIVED (5). Seed rebuilt, bootstrap ok.
  - wip/lane3-ab-pfdist (95787a4b): PXS_PF_AHEAD 2 (was 8) in node/import.tl, PAX_PFB 256 (was 1024)
    in exec/par_ahead.tl, from ceil(TZ_DRAM_LAT / body cycles). Node-only change.
  - wip/lane3-ab-tripweight (e2bf0765): superseded by wip/lane3-ab-loopw (older base).
- Checked on the Hand: all four arms build (validator + full-state follower); a 6-block synth
  replay matches every root on every arm; md-consts' follower is byte-identical to a145's.

## Box session (m4-metal-large, EPYC 9254), from a clone of the repository
    sudo apt-get update -qq && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq build-essential git jq bc linux-tools-generic
    sudo sysctl -w kernel.perf_event_paranoid=-1
    git clone -q https://github.com/tempoxyz/tempolang ~/tl && cd ~/tl && git checkout -q origin/wip/lane3-model-check
    # build every arm at once (ab.sh builds one at a time otherwise)
    for p in "origin/wip/lane3-md-consts origin/wip/lane3-ab-loopw" "origin/wip/lane3-ab-loopw5 origin/wip/lane3-ab-pfdist"; do BUILD_ONLY=1 MODES=replay bash scripts/bench-box/ab.sh $p & done; wait
    # 1. the model check (builds its own follower with syms/insns, the synth chain once, two replays)
    bash scripts/bench-box/model-check.sh origin/wip/lane3-md-consts     # report: ~/bench-box/mc/<id>/report.txt
    # 2. replay A/Bs, N=8 each
    N=8 MODES=replay bash scripts/bench-box/ab.sh origin/wip/lane3-md-consts origin/wip/lane3-ab-loopw
    N=8 MODES=replay bash scripts/bench-box/ab.sh origin/wip/lane3-md-consts origin/wip/lane3-ab-loopw5
    N=8 MODES=replay bash scripts/bench-box/ab.sh origin/wip/lane3-md-consts origin/wip/lane3-ab-pfdist
  Then: docs/PERF.md rows for the model check and every A/B (rejected too), target_zen4.tl value
  proposals from report.txt's class table.

## Hand dry run of model-check.sh (Zen 5 EPYC 9555, not the model's machine; 6x2000 synth, 4 cores)
Pipeline works end to end. Program code: measured CPI 0.400, model 0.345 (model/measured 0.862);
26% of cycles in generated code (keccak/secp/BLS), outside the model. Per class (skid-biased):
ALU 0.60, CALL 3.28, SHIFT 1.40, JCC/STORE/PUSH ~1.2-1.3. Memory-bound outliers: dec_struct
CPI 20.7 (L1D 304 misses/kins), rlp_hdr 2.45, bk_state_sload 3.80; the model prices none of these.

## Gates
bash ~/gates80.sh ad7b2b02 ~/gates-l3loopw on the Hand (loopw's code; 0e3ef463 adds only the
golden below): 11 of 22 groups done after 35 min, all exit=0 except ctlint, whose only diff was
tests/crypto/ctlint/x86bad.expected's planted-branch offset (ct_while_break+81 -> +70, 647 -> 649 B):
the deliberately bad fixture's code moved under the new register weights; updated on loopw and
loopw5 (b6e473d1), tests/crypto/ctlint/run.sh passes on both. Rest of the run: ~/gates-l3loopw/done.
