# PROGRESS (wip/l1-costlin)

Linear @insns/@cost budgets and @event (the four commits on main), then
fix(tl0c): an arm that ends in return, break or continue is counted once,
where it jumps, not as a fall-through (cost.tl ic_xput / ic_xup / ic_pool /
ic_xjoin; gen.tl records IC_RET, IC_BRK, IC_CONT after each jmp, IC_HEAD at
a loop head and IC_EPI at the epilogue: events only, code unchanged).

- Codegen byte-identical: the validator built by main's seed and by the new
  compiler is the same ELF (cmp).
- Soundness: tests/tl0/insns_exit single-stepped (ptrace, user
  instructions per call) equals the static bounds on the worst inputs (inl:
  under). A sweep of every runnable tests/tl0 program found only the
  pre-existing gaps (runtime routines and syscalls are not counted), the
  same with the old and the new compiler.
- Gates: running.
