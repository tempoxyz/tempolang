# PROGRESS (wip/l1-costlin)

On main 098cae75. Commits:
- linear @insns/@cost budgets, per-call-site arguments and @event (safety
  word 29)
- x <= p tests
- ic_lin_ rename
- linear/@event fuzz pin
- fix(tl0c): an arm that returns, breaks or continues is counted once, where
  it jumps
- feat(tl0c): @insns bounds the paths that return. A path that reaches a call
  (or inlined body) of a function that never returns (safety.tl sf_noret,
  inferred) ends there and counts nothing, the callee included. Code past an
  exit counts nothing. The ic_sx check also covers the segment before an
  inlined @cost/@event body.

Codegen: the validator built by main's seed and by this seed is
byte-identical (cmp). Bootstrap reaches a fixed point.

Soundness (ptrace single-step, user instructions per call): the
insns_exit and insns_noret bounds equal the measured counts on returning
paths (inl is under its bound).

Not needed with this branch (the owners delete them):
- d3e_bad's @cost(1): with it deleted, all 46 @insns budgets of the
  STATE_FILES=disk3 D3_XE=1 PIPE_PROPOSE=1 build hold.
- xn_wrong's old @cost(40): already gone on main. xn_me, xn_tok, xn_ep_*,
  xn_epoch_begin and xn_blk_join are now bounded under the budgets
  01a5592a removed.
