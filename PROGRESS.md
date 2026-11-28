# PROGRESS: lane 3, raw loads and stores as [base + index*scale + disp]

Branch wip/lane3-isel-addr, worktree ~/l3addr, rebased on main bb980460.

## Change
- src-tl/tl0c/gen.tl
  - t0_ea_emit: r12 and r13 as bases (SIB for r12, a displacement for
    rbp/r13), disp8 for a displacement below 0x80.
  - new block before t0_affine: t0_am_term, t0_am_at (matcher), t0_am_reg,
    t0_am_load, t0_am_store.
  - gen_call: load64/load8/store64/store8 try t0_am_at first.
  - gen_stmt's dropped store value: accepts mov rax, <any reg> (a store
    writes a register-held value directly and leaves mov rax, reg).
- seed/: bootstrap --update (fixed point).
- tests/tl0/ea_raw.tl (checksum identical to main's seed), ea_raw_trap.tl.

Scratch registers: rax, rcx, rdx only (never rsi/rdi: lane 5 allocates
them, lane 3 binop's hold path uses them when free).

Lane 5 hook: t0_am_load is the single place this path emits a raw load
(b, ix as t0_ea_emit takes them, 16 none; kind 1 mov r64, 4 movzx r32
byte); a comment marks where t0_rl_note(start, kind, b, ix, t0_am_s,
t0_am_c) goes once wip/lane5-regalloc lands.

## Counts (xe_cg.sh, main bb980460 seed -> this seed)
bal 318.0 -> 293.0, probe 184.5 -> 178.5, kernel ins_tx 997.4 -> 796.6,
trace xe_tx 1599.8 -> 1348.0.

## Gates
At the pre-rebase head (dcee79df on a3b1e341): bootstrap, meter, scorecard,
ctlint, state_full, val_build, check0, lang2, lang3 exit 0. The other
groups were cut by a Hand reboot and then stopped on request (the Hand is
overloaded); the box gates the combined wip/lane3-isel-stack.
