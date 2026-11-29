# PROGRESS (wip/l1-jitcost, wip/l1-jitcost-lin)

Calls into generated code bounded by computation: @jit(N, "reason") on the
function whose code holds the call2, N checked against the decoded page at
setup.

## Branches

- wip/l1-jitcost (rebased on main 920460e5; sf_words grows to 192 bytes for
  word 28 jit; 27 is lane 4's): the shared decoder (src-tl/x86dec.tl),
  @jit with constant forms, the page bound check (crypto/jit_bound.tl), the
  keccak pages checked at setup, tests. keccak_permute_jit and keccak8_group
  carry constant @jit forms; keccak256_jit and keccak_jit_sponge need the
  linear form (their trip count is n / 136 + 1), so they stay unbounded here.
- wip/l1-jitcost-lin (on wip/l1-costlin edaefcd5): the same commits rebased
  onto the linear budgets, plus linear @jit (C + K * p, substituted per call
  like a linear @cost) on keccak256_jit and keccak_jit_sponge and provable
  bounds on keccak256's loops. Acceptance: xk_intern finite there.

## Design as built

- x86dec.tl: cost.tl's decoder moved verbatim (xd_dec; lengths and classes
  identical: main's build0 insns over the xe builder is byte-identical), the
  bytes from xd_byte(q), which each program defines (tl0c: asm_code; the
  runtime: x86_jit.tl's page copy xj_vbuf). Also reports operands (below).
  One fix: vzeroupper/vzeroall (VEX 0f 77) have no ModRM byte.
- @jit(N, "reason") (cost.tl, sf_words word 28): each call through a pointer
  in the code of the function that has it (the function, or the innermost
  inlined body) counts N (cycles TZ_CPI_CC each). Not with @cost or @event
  (60), reason required (60). check0's summary appends "jit_verified J";
  scripts/scorecard.sh reports jit_verified beside cost_assumed (which stays
  0: @jit is not counted there). On the lin branch the form may be linear in
  the function's parameters: its own stay symbolic, an inlined body's take
  the inline call's arguments (ic_iat), as ic_lin_site does.
- crypto/jit_bound.tl jb_page: pass 1 decodes every byte (TZ_K_UNK, indirect
  call/jmp, a target off the page: errors), finds the one loop (one backward
  branch) and the call targets (straight-line subroutines to a ret, counted
  at the call); pass 2 is a longest-path sweep with lanes (before the loop,
  through it, inside it) and pending forward edges; branches into the loop
  past its top, targets inside an instruction and paths off the end are
  errors. Result jb_c + jb_k * T for T >= 1 trips (k = longest trip to the
  backward branch; c = longest path at T = 1, less k).
- Stack discipline (jb_stk): pushes and pops balance on every path (equal
  depth where paths meet and around the loop), every ret at depth 0 (no
  forged return through a pushed address), nothing else names rsp
  (rsp-based memory, rsp as a general register, pop rsp, enter, leave):
  error 10 otherwise.
- jb_check(f, c, k, w): the page must be the one x86_jit.tl copied last
  (xj_vsnap after xj_end; or already checked); halts (exit 22, one stderr
  line) unless jb_k <= k and jb_c + jb_k <= c + k.
- keccak.tl declares KJ_C = 13, KJ_K = 5797 (plain page and AVX-512 page,
  decoded 13 + 5797 T and 60 + 2689 T) and KJ8_C = 245, KJ8_K = 2725 (8-way,
  decoded exactly that); keccak_use_jit checks each page it builds.
- What stays by hand: the trip count T at each call (the stored block count,
  n / 136 + 1, the step count, <= K8_STEPS because the step-table loop's fuel
  traps past it), named in each @jit reason.

- Gap closed in cost.tl (both branches): the code just before an inlined
  @cost body was added without looking for a call2 in it (a bounded
  function could hide one; tests/tl0/jit_before_cost).
- Lists: x86dec.tl and crypto/jit_bound.tl go wherever keccak_jit.tl does
  (node/sources.sh, exec build.d, the src-tl/tests lists, the engine and
  store scripts); x86dec.tl wherever tl0c is built (tlc.files, the tl0c test
  lists, ctlint); the crypto clash check links x86dec.tl and allows the
  xd_byte hook (each program defines it once).

## Decoder API (for the @modifies lane)

    xd_lim = n;                          // bytes at or past n read as 0
    p = 0;
    while p < n { let l = xd_dec(p); ...; p = p + l; }

after each xd_dec(p):
- xd_k: class (TZ_K_*); TZ_K_UNK is a byte it does not know: reject the page.
- xd_wr: 1 when it writes memory through an explicit operand: ModRM r/m
  stores and read-modify-writes (mov, ALU/shift/inc/dec/neg/not to memory,
  setcc, xchg, cmpxchg, xadd, bts/btr/btc, shld/shrd, SSE/VEX/EVEX stores,
  extracts, compresses, scatters, kmov m,k; x87 memory forms conservatively),
  a2/a3 moffs stores (xd_disp the absolute address), movs/stos (base 7 = rdi,
  rcx times under xd_rep).
- the written operand (lane 4): xd_base (0..15, XD_RIP = 16 rip-relative: target p + l +
  xd_disp, XD_NONE = 255: absolute, the address is xd_disp), xd_idx (0..15, XD_NONE; 0..31 vector under
  xd_vsib), xd_scale (1/2/4/8), xd_disp (sign-extended), xd_dsc (1: EVEX
  disp8, scaled by the tuple size, not decoded: treat the offset as unknown).
- xd_stk: an implicit stack write (push, call, enter).
- xd_br / xd_tgt: XD_BR_JCC, XD_BR_JMP, XD_BR_CALL (rel; xd_tgt the target),
  XD_BR_RET, XD_BR_ICALL, XD_BR_IJMP.
- registers: xd_regx (reg field with R), xd_regop (1: the reg field is an
  opcode extension, /n), xd_rm3 (a register r/m with B; XD_NONE for
  memory), xd_vv (VEX/EVEX vvvv), and xd_op, xd_map, xd_pp, xd_vex.
- Not reported: the access width (operand size, vector length) and register
  values; a stores check needs both (the keccak pages store through
  [rdi + disp32] and [rax + disp32] with rax computed from rdi).
- Bytes of a page: x86_jit.tl's xj_vsnap(f, len) copies a page (span
  XJ_PAGE from xj_end's @span(return, XJ_PAGE)); the keccak builders call it.

## Bounds (tlc build0 insns, xe offline builder; pp_xbegin with PIPE_PROPOSE=1)

| function | main | wip/l1-jitcost | wip/l1-jitcost-lin |
|---|---|---|---|
| keccak_permute_jit | inf (call2) | 6,462 | 6,461 |
| keccak_permute | inf (call2) | 153,795 | 138,862 |
| keccak256_jit | inf (call2) | inf (call2) | 18,604 + 129 n |
| keccak256 | inf (call2) | inf (call2) | 174,943 + 154,096 n |
| xk_intern | inf (call2 in keccak256_jit) | inf (same) | 113,288,126,044 (xk_cell's loop) |
| xk_intern_fp | inf (same) | inf (same) | 5,437,830,051,918 |
| hd_ftf_resolve | inf (same) | inf (same) | inf: hd_eq's loop (handler.tl) |
| pp_xbegin | inf (same) | inf (same) | inf: recursion through dec_field |

keccak256's n coefficient counts its reference loop n times (trips <= n:
the linear walk does not divide by the step 136), and the linear sums count
keccak256_jit's returning AVX arm as falling through (3 pages, not 2):
both are cost.tl precision items on the linear walk.

## Other JIT entries

| entry | page bound (decoded here) | status |
|---|---|---|
| sha256 (xj_sha256_build) | 11 + 3299 T (T blocks) | bounds; needs @jit on sha256_blocks + check at setup |
| sha256 SHA-NI (xjn_sha256_build) | 16 + 155 T | same |
| blake2f (xj_blake2b_build) | 42 + 1122 T (T = nblocks) | bounds; the call is rt.tl's shared rt_call2: needs a direct call2 in b2f_jit_run with a linear @jit in rounds |
| cpuid probe (xjn_probe_build) | 10 | bounds |
| ChaCha20 / Poly1305 (cj_cc_build, cj_py_build) | 11 + 329 T (4-block groups), 25 + 41 T (16-byte blocks) | bounds; needs @jit at chacha20poly1305.tl's call2 |
| secp256k1_jit | not tried | several entry points per page (jb_page reads from 0 only) and binv's safegcd loop is data-dependent: needs entry offsets and a proven divstep bound |
| bn254_jit, bls12381_jit, p384 (pc_p384_jit) | not tried | op interpreters / many entries per page through rt_call2: need entry offsets and the program length as T |
| exec/pc_jit, store mpt_mem/trie_async/r3, xe_sys, dst/native | not tried | small stubs or prefetch helpers; same pattern once listed |

## Codegen

xe offline builder, main's seed vs this branch's: 5,505 of 5,510 common
functions identical modulo addresses; changed: xj_keccak_build, xjk_build,
xjk8_build (the page copy), keccak_use_jit (the checks), p384_jit_init (+6
bytes: one overflow check gen no longer elides after the data layout grew);
new: the xd_*, jb_* functions and xj_vsnap. tlc's own build0 insns output is
byte-identical with the old decoder. The lin branch also changes keccak256
and keccak256_jit (their loop conditions).

## Tests

tests/jit_bound (src-tl/tests, GROUP=drivers): every keccak page within and
within 5% of the consts, keccak_use_jit's check, synthetic pages (each shape
accepted or refused), instructions:u per page by perf_event_open (equal to
the decoded bound for the plain and 8-way pages at T = 1..32 on this EPYC
9555), "over" exits 22. tests/tl0 jit, jit_none (137), jit_bad, jit_cost
(60); tests/safety ok_insns_jit (+ ok_insns_jit_lin on the lin branch).

## Gates (this Hand: EPYC 9555, shared)

wip/l1-jitcost at c2bbb1bf on main 920460e5 (BUILD_JOBS=2, one group at a
time): bootstrap fixed point ok; GROUP=core ONLY=tl0 315/315 (jit, jit_none,
jit_bad, jit_cost, jit_before_cost); GROUP=drivers ONLY=tests/safety 616/616,
tests/jit_bound 2/2, tests/crypto_keccak 4/4, tests/fuzz_tlc 38/38; ONLY=crypto
23/23 (ctlint, clash); node/check0 0 violations (4 builds); scorecard --check
ok (cost_assumed 20 = main's own, jit_verified 2, trusted_lines 6756);
meter --check ok. Before the rebase (on 2e64d19e): GROUP=core 340/340 up to
bugrev (bugrev itself not finished under load), GROUP=val_full val_full and
par passed (ft was cut off). Not run after the rebase: full bugrev,
val_full, val_build.

wip/l1-jitcost-lin (on wip/l1-costlin edaefcd5, not rebased: costlin is not
on main): tl0 326/326, bootstrap ok, crypto 23/23, check0 0 violations,
scorecard and meter ok, jit_bound and crypto_keccak pass; tests/safety
624/632, the 8 failures are insns reports its base (with its own seed) also
fails; fuzz_tlc deep timed out on 2 seeds under load, passes alone.
