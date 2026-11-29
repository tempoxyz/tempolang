# wip/lane3-chain

The binary operator path and t0_am_load report their code to the chain
retarget (tl0c/gen.tl t0_ch_op, t0_lt_note), so a let or assignment into a
register local computes in that register.

## State

- Base: main 2bb4cb10. Code: 635fc9d0 (gen.tl + seed), 568c9c6a (@insns
  goldens), then this file and the docs/PERF.md row.
- Wired (each right after its instruction):
  - kind 0 (rax in ModRM.reg): t0_loc_op (op rax, local; frame or
    register), op rax, [disp32], t0_gen_rhs3's op rax, [base + c], t0_shl_mul's
    mov rcx, rax.
  - kind 1 (rax in ModRM.rm, mod 3): gen_op's add / sub / and / or / xor
    rax, rcx and shl / shr rax, cl (checked and proven), shl / shr rax,
    imm8 (t0_gen_op_simple, t0_shl_mul, t0_pow2_divmod), t0_cf_take's
    sbb / adc rax, 0.
  - kind 2 (op rax, imm32): t0_gen_op_simple's 05 0d 25 2d 35 3d,
    t0_shl_mul's cmp rax, 2^s, t0_pow2_divmod's and rax, imm32.
  - kind 3 (no rax, with the registers read): every jcc to the trap after
    them (t0_ch_trap), t0_loc_rcx, t0_rcx_simple's immediates, t0_gen_rhs2
    and t0_gen_rhs3's rcx / rdx set-up, t0_cf_emit's compares and cmc,
    gen_op's cmp rcx, 63.
  - Not reported (they end the chain): mul / div / imul rax (rax read
    implicitly or twice), add rax, rax, mov eax, eax, xor eax, eax, setcc.
  - t0_am_load: t0_lt_note(at, 1 or 4, b, ix, t0_am_s, t0_am_c) with at
    after the frame loads of its base and index.
- Checked: tests/tl0 and GROUP=core 544/544; bootstrap --update fixed point
  (seed 1,918,123 bytes on 2bb4cb10); a test program of every form (5 functions x 13
  inputs x 5 trip counts, 68 of 325 runs trapping) prints the same output
  and traps the same with main's seed and this one.

## Counts (deterministic, hosted)

| | main 2bb4cb10 | this |
|---|---|---|
| xe_cg bal (ins/op) | 190.0 | 183.0 |
| xe_cg probe (ins/op) | 144.0 | 139.0 |
| xe_cg kernel (ins/tx) | 699.2 | 678.6 |
| ft_budget expiring / txg | 49,729 / 52,731 | 49,484 / 52,478 |
| validator code instructions | 1,540,880 | 1,533,736 |

## Next: box A/B (not run)

In two worktrees (A = origin/main, B = origin/wip/lane3-chain), interleaved:

    ACCTS="20000 1000000" PFS=8 N=8 sh scripts/engine/xe_kern.sh   # parts=7 and parts=0
    BENCHES="bal probe" N=8 sh scripts/engine/xe_sys.sh
    N=8 MODES=replay bash scripts/bench-box/ab.sh origin/main origin/wip/lane3-chain
