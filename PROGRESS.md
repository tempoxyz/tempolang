# lane3-isel-binop progress (handover)

Worktree ~/l3binop, branch wip/lane3-isel-binop, rebased on origin/main 267a4611.

Done (src-tl/tl0c/gen.tl only, plus seed/ and docs/PERF.md):
- t0_rhs3 / t0_rhs4 / t0_gen_rhs3 / t0_mrm: right operand k*x (k = 2^j, t0_shl_mul's check on rcx, rdx scratch), load64/load8(x [+ c]) (memory operand for + - & | ^ cmp *, x + c carry trap kept), proven x*y as imul rcx; used in gen_expr's K_VAL path, the ld path for non-commutative non-compare ops, and as kind-2 intrinsics' second argument (t0_rhs3_arg).
- t0_cf_at / t0_cfp_at / t0_cf_emit / t0_cf_take: x - (a cmp b), x + (a cmp b) (jc kept), wsub/wadd(x, a cmp b) as cmp [cmc]; sbb/adc rax, 0.
- t0_cond now calls t0_br_or / t0_br_and / t0_br_atom (+ t0_chain_more, t0_group_at): parenthesized && / || groups jump on flags; pure chains emit the same code as before.
- Scratch: rax, rcx, rdx only (rsi/rdi are rc-allocated: an earlier hold-in-rsi idea was dropped).
- scripts/engine/xe_cg.sh: links xe_ring.tl and xe_ringbench.tl (xe_sysbench needs them).

Counts (xe_cg.sh, main seed -> this seed, at the rebased head): bal 318.0 -> 290.0, probe 184.5 -> 181.5, xe_tx 1,519.3 -> 1,350.8, ins_tx 1,008.2 -> 882.5. tlc self-compile 74.23G -> 74.21G instructions:u.

Not done: remaining pushpop in xe_tx (if-expressions as right operands, (n - 1) * 16, store64 of compound values).
Gates: see the result; gates80 was run at fe4420c5 (code+seed); the PERF/PROGRESS commit on top is docs-only.
