# wip/lane3-isel-misc: handover

Items 7 and 9 of docs/engine/xe_codegen_gap.md (tl0c, src-tl/tl0c/gen.tl).

Done:
- Discarded results (item 7): t0_void_at / t0_void / il_void / t0_lone_ret / t0_skip2 / t0_void_clear;
  gen_stmt (expression statement, return), gen_call (prefetch), il_call (returns, fall-through).
- Constant chains (item 9): t0_cfold, t0_cx_opnd, t0_cx_d, t0_cx_whole (also parenthesized), t0_cx_lead,
  t0_adv_sr; t0_simple_rhs, t0_div_test, gen_expr (leading chain, sk == 3 / simple advance). Ported
  from wip/e115-fold without its bound-decided conditions (guard folding belongs to lane 2).
- mulhi + wmul (item 9): t0_mulhi_if, t0_mw_next, t0_mw_at/t0_mw_tp; gen_if (condition), gen_call (wmul).
- Tests: tests/tl0 cfold_chain, cfold_overflow, cfold_underflow, void_call, void_call_trap, mulhi_wmul.
- Seed updated (fixed point), PERF row "pending box A/B".

Counts (scripts/engine/xe_cg.sh, main bb980460's seed -> this seed): bal 318.0 -> 309.0, probe 184.5 -> 183.5,
xe_tx entry to entry 1,599.8 -> 1,554.0 (kernel parts=7-0 997.4 -> 968.9); tlc self-build 93.59G -> 93.14G instructions.

Gates: not complete on the shared Hand (overloaded; runs killed externally). Seen passing at the earlier base:
check0, lang2, lang3, tv, bootstrap, ctlint, meter, fee, state_full, val_build, evm, store, node1, val_full, core (332),
drivers (98), oracle1/2 partial. tlnet failed identically with main's seed under the load; node3 had timeouts
(abi_boundary build exit 124, dex_price_kernel deadline); scorecard hit "Cannot fork". To be gated on the box
as part of wip/lane3-isel-stack.

Not done: the remaining 2.0 dead in xe_tx is xe_seen_del's and xe_seen_put's own return 0 (real calls,
not inlined). mov reg, rax peepholes left to the register-allocation lane.

Merging: conflicts with wip/lane3-isel-binop in gen_expr's operator chain only (one line: keep binop's
new branches and add "t0_sr_n == 1 &&" to the P_PCT t0_div_test branch). Clean with wip/lane3-isel-addr.
