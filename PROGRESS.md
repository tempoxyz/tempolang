# lane3 part A: machine-description constants (handover)

Branch wip/lane3-md-consts, on wip/l1-insns 4afc7826 (lane 1's landing candidate, not yet on main). Also TZ_F_* ymm form costs (tz_f_cost, tz_f_lat) for wide compares.

Done:
- tl0c/target_zen4.tl holds gen.tl's machine-dependent constants: TZ_RC_NREG,
  TZ_RC_MIN (+ _DERIVED 2), TZ_LOOP_W_LOG2 (+ _DERIVED 5) / TZ_LOOP_W_CAP,
  TZ_IL_SMALL (+ _DERIVED 12), TZ_IL_MAX (+ _CEIL), TZ_PREFETCH_HINT; also
  TZ_WORD_BYTES, TZ_WIDE_BYTES, TZ_ZMM_SPLIT, TZ_WIDE_LOADS, TZ_L1I,
  TZ_OPCACHE, TZ_FETCH, tz_lat(k).
- target_zen4.tl moved before tl0c/gen.tl in every build list (a const may
  only name an earlier one).
- Proof: old seed vs new compiler on validator, follower, builder and all
  94 src-tl/tests/*.files programs (scripts/list.sh expanded): 97/97
  byte-identical. bootstrap --update: fixed point at once; bootstrap ok.

Next:
- When origin/main contains 44729730: rebase onto origin/main, run
  bash ~/gates80.sh <sha> ~/gates-lane3a, push to main if all exit=0
  (drop this PROGRESS.md commit first).
- Part B: A/B the *_DERIVED values on a bench box.
