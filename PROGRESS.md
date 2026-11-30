# lane3 ivar: xe_batch's loop address arithmetic

Status: code done, gates green apart from Hand env failures; ready for box
A/B. Rebased onto main 3ba842431. Code commits on wip/lane3-ivar (this file
is the only extra commit):
- 5ccf3dc91 perf(tl0c): scaled and expression indexes in raw addresses, sums as one lea
- e08d0037e test(safety): static instruction reports after the lea and scaled-index forms

## Gates (gates80.sh at e08d0037e)
exit 0: ctlint, check0, bootstrap, lang2, lang3, val_build, state_full, tv,
evm, meter, fee, scorecard, store, val_full, drivers, node1, node2,
oracle1, oracle2.
- core (bugrev/d3_vpx_churn), node3 (fetch_blocks, launcher,
  loadgen_accounting) and tlnet failed on fork limits while the gates ran
  in parallel; rerun alone at e08d0037e: core 20/20, the three node tests
  pass, tlnet 13 passed with only rpconly failing (EAGAIN at ulimit -u 276,
  the known Hand limit).
- tests/safety: 7 @insns golden reports differ, every count lower (budgets
  unchanged); regenerated in e08d0037e.
Base: main 3ba842431. Bootstrap fixed point (seed sha256
73bcf3f4374e7e8d60cf1aaf4c6674e8c42b3cac47b66a8cd3852f05481408e4).
tests/tl0: 400 passed, 0 failed (3 new).

## What changed (gen.tl, extending t0_am_at / t0_am_* and t0_lea's users)
- t0_am_term: a local scaled by any 2^k (k <= 63; * or parenthesized <<),
  same trap rule (proven by the checks or bounded). t0_am_ea emits the
  matched address for load, store and prefetch: a scale past 8 copies the
  index to a scratch register and shifts it (the local's register is never
  written). t0_am_store goes through it too.
- Expression index (loads and prefetch only): one term 2^k * (e) or
  (e) * 2^k beside at most one unscaled local and constants, every +
  proven. e is computed first into rax, then the product's check it would
  have had (new t0_mul_chk, split out of t0_shl_mul; none when bounded or
  proven), then [base + rax * 2^k + disp] (k > 3: shl first).
- prefetch: [base + index * 2^s + disp] through the matcher, or
  [base + C] after a proven + C (t0_ad_take). A dropped prefetch keeps
  t0_st_end valid when it emitted nothing else (rax still holds the stored
  local), so prefetch(c); prefetch(c + 24) reloads nothing.
- t0_lx_at / t0_lx_emit: in gen_expr, a sum that is a whole operand at the
  level of + (ended by -, a lower operator, ) , ; ] or {) and is one of: an
  expression term plus another term, a local scaled by 2/4/8 plus another
  term, two locals and a constant, or a local and a constant ending a
  statement, becomes lea rax, [...] with its bound (t0_ub_set from the
  locals' bm bounds and e's bound). The lea is noted as t0_lt kind 5, so a
  store into a register local redoes it as lea r, [...].
- The choice depends only on tokens, the checks' facts and gen's own
  bounds, never on register assignment, so both rc passes see the same
  accesses in the same order.

## Measured (Hand, deterministic instruction counts)
xe_cg per tx, main 3ba842431 (seed) -> this seed (identical at 0d54265d1):
| function | main | this |
|---|---|---|
| xe_tx | 729.0 | 716.0 |
| xe_batch | 190.0 | 159.0 |
| xe_seen_kfind | 106.4 | 105.5 |
| xe_seen_kdel | 73.4 | 66.4 |
| xe_seen_kput | 71.4 | 65.3 |
| sum | 1,170.2 | 1,112.2 |
kernel parts=7-0: 699.1 -> 681.5 ins/tx; bal 190.0 -> 188.0; probe 144.0 -> 142.0.
By class (entry to entry, main -> this): work 686.8 -> 661.0, reload 133.1 -> 131.1,
move 124.1 -> 100.6, call 102.0 -> 102.0, spill 91.5 -> 91.5, addr 14.3 -> 10.9,
bool 9.0 -> 9.0, pushpop 8.4 -> 5.0, dead 1.0 -> 1.0; total 1,170.2 -> 1,112.1.
ft_budget: expiring 43,703 -> 43,512, txg 46,395 -> 46,198 (budgets 44,779 / 47,521 unchanged).
Validator (scripts/node-devnet/build-validator.sh, objdump instruction
lines): 1,543,146 -> 1,536,716; 6,593,965 -> 6,565,293 bytes.

## Strength reduction: not applicable to xe_batch
xe_batch's 256 * ref addresses (slab + XR_SZ * q, 3 a transaction) scale a
ref loaded from refs each iteration (xe_ref), not an induction variable, so
no derived pointer can follow it. Its only induction-derived address,
res + XE_RES * i, has a SIB scale (8) and i already in a register: now
mov rax, [res]; lea rax, [rax + r14 * 8], which a frame-slot pointer
(load + add per iteration) would not beat. A real IV pass would need a
long-lived register for the derived pointer (lane 5).

## Box A/B commands
    B=3ba842431 H=5ccf3dc91
    git worktree add --detach ~/ivar-base $B; git worktree add --detach ~/ivar-head $H
    # xe kernel, 20k and 1M accounts (parts 0 and 7 are in every round),
    # N=8, base and head interleaved:
    for i in 1 2 3 4 5 6 7 8; do for d in ~/ivar-base ~/ivar-head; do
      (cd $d && N=1 ACCTS="20000 1000000" PFS=8 KECCAK=0 sh scripts/engine/xe_kern.sh)
    done; done
    # xe_sys bal and probe:
    for i in 1 2 3; do for d in ~/ivar-base ~/ivar-head; do
      (cd $d && N=3 BENCHES="bal probe" sh scripts/engine/xe_sys.sh)
    done; done
    # replay:
    cd ~/ivar-head && N=8 MODES=replay bash scripts/bench-box/ab.sh $B $H
