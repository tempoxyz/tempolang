# lane3-isel-binop progress (handover)

Worktree ~/l3binop, branch wip/lane3-isel-binop (base origin/main 8100c46a).

Items: right operands in rcx (k*x, load64/load8(x [+ c]) as memory operands), sbb/adc for x -/+ (a cmp b) and wsub/wadd(x, a cmp b), conditions jump on flags through parenthesized && / || groups (t0_br_or/and/atom replace t0_cond's body).
Scratch registers: rax, rcx, rdx only (no rsi/rdi: rc allocates them).
Also: scripts/engine/xe_cg.sh links xe_ring.tl and xe_ringbench.tl (xe_sysbench needs them since dd6bc7ad).

Status: stage1/stage2 fixed point OK. Next: xe_cg counts, gates80, bootstrap --update, PERF row.
