# lane3 gidx: global array indexing through disp32

Status: READY for box A/B. Code commits on branch l3gidx (this file is the
only extra commit here):
- 2ab53241c perf(tl0c): index global arrays past 2^31 through [index * 2^s + disp32]
- 41cf25446 docs(perf): global array indexing through disp32, pending box A/B
Base: main 442d389cf (contains 2bb4cb100). Bootstrap fixed point
(seed sha256 f3797b909a7fb7ecb94846858642c8cab1796b399ee37ef2358a8641bd5dba12).
tests/tl0: 392 passed, 0 failed.

## What changed
- Named helpers (self-contained, for other lanes): t0_gidx_ok(a, sc) (whether a global array at a with 2^sc-byte elements indexes as [index * 2^sc + disp32]) and t0_gidx(ix, sc, a) (rax = [ix * 2^sc + a] as a pending lea that folds into the load or store after it).
- gen.tl t0_index: a global array whose address fits a disp32 (<= T0_AM_LIM)
  indexes as [index * 2^s + disp32] whatever its size (the old check needed
  the array's end under 2^31, so every r3_pw[...] went through
  mov eax, imm; push rax; index; pop rcx; mov rax, [rcx + rax * 8]). A
  constant index whose element lies past a disp32 loads the base first.
- gen.tl assignment: a store of a computed value through a pending lea that
  reads only rax pushes the index and stores through [rcx * 2^s + disp32].
  Index before value, bounds checks and the u8 store check are unchanged.
- tests/tl0/gidx_big*.tl: loads, u8 loads, stores, constant indexes past a
  disp32, index-before-value order, and traps (out-of-bounds load / store,
  u8 out-of-bounds store, u8 store of 256): same results under the old and
  new seed.

## Static counts (instructions, r3_bench ELF, base seed -> this seed)
r3_walk_put 1209 -> 1172, r3_walk_del 1123 -> 1073, r3_collect_run 1033 ->
1013, r3_qrun 437 -> 431 (-113 in the four); whole r3_bench ELF 86855 -> 86232.
Earlier base 078c60f2: validator 1,463,012 -> 1,460,964 instructions;
ft_budget 51,761 / 54,801 -> 51,747 / 54,788; xe_cg unchanged (bal 252.0,
probe 169.5, xe_tx 707.2).

## Box A/B commands (m4-metal-large, governor performance)
    B=442d389cf H=41cf25446
    git worktree add --detach ~/gidx-base $B; git worktree add --detach ~/gidx-head $H
    # r3 (cpu_us_tx, R=8, no-bloat and 10 GiB shapes), interleaved:
    for i in 1 2 3; do
      (cd ~/gidx-base && R=8 BLOATS="0 41000000" sh scripts/engine/r3_bench.sh 3)
      (cd ~/gidx-head && R=8 BLOATS="0 41000000" sh scripts/engine/r3_bench.sh 3)
    done
    # or in one script, base and head interleaved per round (compare
    # "base ws=0" with "head ws=0" cpu_us_tx):
    cd ~/gidx-head && R=8 BLOAT=0 sh scripts/engine/r3_bench_ab.sh $B 5
    cd ~/gidx-head && R=8 BLOAT=41000000 sh scripts/engine/r3_bench_ab.sh $B 5
    # replay:
    N=8 MODES=replay bash scripts/bench-box/ab.sh $B $H
    # xe kernel, interleaved:
    for i in 1 2 3 4; do (cd ~/gidx-base && N=3 sh scripts/engine/xe_kern.sh); (cd ~/gidx-head && N=3 sh scripts/engine/xe_kern.sh); done

Not done: a global array passed to an inlined function still materializes
its address (mov eax, imm; mov rsi, rax).
