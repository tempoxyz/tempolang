# lane3-isel-binop progress (handover)

Worktree ~/l3binop, branch wip/lane3-isel-binop, rebased on origin/main bb980460 (seed re-pinned with bootstrap --update).

Land order: lane 5's register allocator (wip/lane5-regalloc) lands first; this branch is then rebased onto it. Lane 5 owns the destination-side chain retarget t0_ch_op; this branch's single-instruction rax updates from a memory operand go through t0_rax_mem (and t0_cf_take's sbb/adc), both marked as the t0_ch_op hook point: call t0_ch_op there once it is on main. Lane 3 owns the binary-operator emitters and picks the right operand's scratch (rcx, else rdx). Merge note from isel-misc: at gen_expr's P_PCT t0_div_test branch keep these branches and add 't0_sr_n == 1 &&'.

Done (src-tl/tl0c/gen.tl, seed/, docs/PERF.md):
- t0_rhs3 / t0_rhs4 / t0_gen_rhs3 / t0_mrm / t0_rax_mem / t0_rhs3_arg: right operand k*x (k = 2^j, t0_shl_mul's check on rcx, rdx scratch), load64/load8(x [+ c]) (memory operand for + - & | ^ cmp *, x + c carry trap kept), proven x*y as imul rcx; in gen_expr's K_VAL path, the ld path for non-commutative non-compare ops, and kind-2 intrinsics' second argument.
- t0_cf_at / t0_cfp_at / t0_cf_emit / t0_cf_take: x -/+ (a cmp b) (jc kept), wsub/wadd(x, a cmp b) as cmp [cmc]; sbb/adc rax, 0.
- t0_cond calls t0_br_or / t0_br_and / t0_br_atom (+ t0_chain_more, t0_group_at): parenthesized && / || groups jump on flags; pure chains emit the same code.
- Scratch: rax, rcx, rdx only.

Counts (main's scripts/engine/xe_cg.sh, main seed -> this seed, at bb980460): bal 318.0 -> 290.0, probe 184.5 -> 181.5, xe_tx 1,599.8 -> 1,422.7, ins_tx 997.4 -> 867.3; tlc self-compile 93.59G -> 93.57G instructions:u.

Not done: remaining pushpop in xe_tx (if-expressions as right operands, (n - 1) * 16, store64 of compound values).
Gates: see ~/l3binop-out/gates7 (run with /usr/bin/bash ~/gates80.sh at the seed commit).
