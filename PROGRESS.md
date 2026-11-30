# lane 3: code layout control (wip/lane3-layout)

Landed on main: a86e53fd4 feat(tl0c) (options), 682362002 feat(bench-box)
(layout-ab.sh, layout-stats.awk), 784da4fb7 fix(bench-box) (perf hint),
0b49a20ed feat(bench-box) (per-arm compiler on one tree, ANNOTATE, MHz).

## Options (tlc build0 reads them from its environment)

- TL_ALIGN_FN=0|2..4096 (power of two): function entries aligned.
- TL_ALIGN_LOOP=0|2..4096: the target of a while loop's back edge aligned
  (the body after the top condition; a ct_ loop's head).
- TL_TEXT_PAD=0..65536: NOPs ahead of _start; the whole program moves.
- Defaults target_zen4.tl TZ_ALIGN_FN_DEFAULT = TZ_ALIGN_LOOP_DEFAULT = 0
  (candidates TZ_FETCH 32, TZ_LINE 64). Multi-byte NOPs, longest first;
  cost.tl counts them as nothing (ic_padnop): @insns bounds are the same
  under every layout.
- Read from /proc/self/environ, so build0.sh, build-validator.sh,
  node-follow/build.sh, xe_kern.sh and xe_sys.sh pass them on.
  bootstrap.sh unsets them. TL_FN_SHUFFLE: not done.

## Proof and checks

Old and new seed: identical bytes for the validator, follower, builder and
all 121 src-tl/tests/*.files programs. bootstrap fixed point; core tl0
399/399 with tl0layout (235 programs under two layouts, same exit and
stdout, same insns bounds); check0; drivers safety 774/774; meter;
scorecard; a 6-block synth replay at ALIGN 64 and pad 48 with all_ok=6/6.

## Refs

Measurement-only ports onto 682362002 (seed rebuilt, take TL_TEXT_PAD):
wip/lane3-layout-chain aa9bd733a, wip/lane3-layout-taint a3c5ac794,
wip/lane3-layout-expr 3add534ce, wip/lane3-layout-ivar fb5e8975d.
wip/lane3-ivar-e9b f182058ec: the ivar code commits on e9baa523, seed sha256
73bcf3f4.

## Box commands (repository root at origin/main; set SERVER_ID)

    git fetch -q origin && git checkout -q --detach origin/main
    git fetch -q origin 7adeab03a3a459bb016984e26f49fd7734553ce1
    L=scripts/bench-box/layout-ab.sh
    # 1. layout noise of main (A/A)
    K=8 N=8 MODES="replay xe_kern" bash $L 682362002 682362002
    # 2. alignment vs none
    K=8 N=8 MODES="replay xe_kern" LAYOUT_B="TL_ALIGN_FN=32 TL_ALIGN_LOOP=32" bash $L 682362002 682362002
    K=8 N=8 MODES="replay xe_kern" LAYOUT_B="TL_ALIGN_FN=64 TL_ALIGN_LOOP=64" bash $L 682362002 682362002
    # 3. counters, each change against its own base (pad 0: old seeds)
    PADS=0 N=8 PERF=1 MODES="replay xe_kern xe_sys" ANNOTATE="xe_tx xe_batch" bash $L e9baa523f origin/wip/lane3-ivar-e9b
    PADS=0 N=8 PERF=1 MODES="replay xe_kern xe_sys" bash $L 03b98a4c4 origin/wip/lane3-chain
    PADS=0 N=8 PERF=1 MODES="replay xe_kern xe_sys" bash $L 3ba842431 origin/wip/lane2-taint
    PADS=0 N=8 PERF=1 MODES="replay xe_kern xe_sys" ANNOTATE="xe_tx xe_batch xe_seen_kfind xe_seen_kdel xe_seen_kput" bash $L fff869b7c@fff869b7c fff869b7c@7adeab03a3a459bb016984e26f49fd7734553ce1
    # 4. the same changes on main with the pad as a random effect
    K=4 N=6 PERF=1 ANNOTATE="xe_tx xe_batch" bash $L 682362002 origin/wip/lane3-layout-ivar
    K=4 N=6 PERF=1 bash $L 682362002 origin/wip/lane3-layout-chain
    K=4 N=6 PERF=1 bash $L 682362002 origin/wip/lane3-layout-taint
    K=4 N=6 PERF=1 bash $L 682362002 origin/wip/lane3-layout-expr
