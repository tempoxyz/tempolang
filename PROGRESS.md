# wip/lane3-isel-fix1

Base: wip/lane3-isel-stack2 @5ab27e38.

Finding: xe_kern 1M parts=0 regression. A dynamic trace of one parts=0
iteration (xe_tx entry to entry, pf=8) shows the same loads, stores and
prefetches in the same order in main and the stack, but the stack adds four
store-then-reload pairs on load-address chains:
  mov [rbp-X], rax ; mov rax, [rbp-X] ; mov rax, [rax + d]
(xe_tx: mi, fl, pb (the balance load); xe_pf_tx: the record pointer whose
line 0 gives the balance prefetch addresses). Main had none: t0_loc_load
drops a load of the local just stored from rax (t0_st_end), but the raw
addressing path (t0_am_reg) read the local back from the frame, putting a
store-forward on the address chain.

Fix: t0_am_reg returns rax when the local was just stored from it.

Checks (hosted Hand): bootstrap --update fixed point (seed 674293bd...);
GROUP=core ONLY=tl0 318 passed 0 failed; GROUP=check0 2 passed.
xe_cg: bal 256.0, probe 174.5, xe_tx 730.9 (stack 731.9).
One parts=0 iteration: 615 instructions main, 509 stack, 505 fix; reload
pairs 0 / 4 / 0.

Remaining: bench-box A/B (no slot yet): main dd5c456f vs stack 5ab27e38 vs
this branch, N=8 interleaved, xe_kern 1M parts=0, 1M parts=7, 20k parts=7.
