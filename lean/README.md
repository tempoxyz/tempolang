# tl0 in Lean 4

An executable, deterministic operational semantics for the core of tl0
(docs/ARCHITECTURE.md, "tl0"), differentially fuzzed against the native code
tl0c emits, with proofs about it. It is meant as the specification a
translation validator for tl0c's x86-64 output proves refinement against.

There is no interpreter for the tl0 language in tempolang (`tlc run` and
src-tl/interp.tl interpret tl-ledger; tv0 validates gen0's tl-ledger
modules). Until now tl0's meaning was tl0c's code generator itself
(src-tl/tl0c/gen.tl, src-tl/x86.tl); this is its first independent statement.

```
lean/
  lean-toolchain        leanprover/lean4:v4.34.1 (the pin of the Janus/Lean x86 proofs)
  lakefile.toml         no dependencies: builds offline
  Tl0/Syntax.lean       the core AST
  Tl0/Semantics.lean    the evaluator (gas-indexed big step), traps, events
  Tl0/Determinism.lean  gas monotonicity and determinism (proved)
  Tl0/Logic.lean        gas-free judgments and rules for proofs about tl0 code
  Tl0/WP.lean           the axiomatic semantics: wp judgement, adequacy, structural wp (proved)
  Tl0/Refine.lean       refinement as specification preservation, contexts, linking (proved)
  Tl0/Commute.lean      the cell algebra's debit and credit commute under the window (proved)
  Tl0/WordAdd.lean      exec/word.tl's w_add_c_s computes the 256-bit sum (proved)
  Tl0/WordAddAst.lean   its AST, checked against the parser at build time
  Tl0/Parse.lean        tl0 source (core subset) to the AST: the bridge
  Tl0/Print.lean        the AST back to tl0 source tl0c compiles
  Tl0/Gen.lean          random core programs
  Tl0/Focus.lean        focused programs for combinations the grammar rarely reaches
  Tl0/Coverage.lean     inventory of the forms those generators emit
  Tl0/Mutate.lean       mutants of real functions (word.tl, u256.tl, lib/mem.tl)
  Tl0/RealCode.lean     unmutated real src-tl differential harness + multi-opt ablation
  Tl0/Diff.lean         Lean vs native: compare, classify, minimise
  Main.lean             the tl0lean binary
  Axioms.lean           #print axioms for every theorem (scripts/lean-axioms.sh)
  examples/word_add.tl  the word.tl functions WordAdd.lean is about, verbatim
```

## Build and run

```
cd lean && lake build                      # library, proofs and tl0lean (~3 min, WordAdd's proof is most of it)
.lake/build/bin/tl0lean run prog.tl        # evaluate; prints the halt and stdout as hex
.lake/build/bin/tl0lean ast prog.tl        # the Tl0.Program term, pasteable into a proof
.lake/build/bin/tl0lean gen 42             # the generated program for seed 42
sh scripts/lean-diff.sh 1000 7 /tmp/ld     # 1000 grammar + 250 focused cases, plus mutants, vs native
GROUP=lean bash scripts/test.sh              # the same, 200 programs, as a test (opt-in: needs elan)
sh scripts/lean-axioms.sh                  # every theorem uses only propext, Quot.sound, Classical.choice
```

Lean comes from elan (`~/.elan/bin`); nothing is fetched at build or test
time. `tl0lean fuzz TL0C N SEED OUT [--calldepth] [CORPUS.tl ...]` is the
underlying command. Add `--focused=N` to run N focused programs or
`--regression=FILE` to compare that exact source instead of reprinting it.
The shell wrapper runs N/4 focused programs by default and always checks
the exact-source regression.

## The core subset

u64 words; globals that are u64 or u8 scalars or fixed arrays of them;
functions over words; `let`, assignment, `g[i] = e`, `if`/`else if`/`else`,
`while c fuel N`, `break`, `continue`, `return`; every binary operator;
`!`; the intrinsics load8, load64, store8, store64, wadd, wsub, wmul, mulhi,
sar, slt, neg, not, rotl, rotr, bswap, adc, sbb, carry, arena_alloc, exit,
calldepth, prefetch, write and bufaddr; the wide memory forms vcopy, vzero,
viszero and veq (n a number in 16..256); load32, store32 and store64_nt; the
fences mfence, sfence, fence_sl and pause; consts (folded by the parser).
Structs, arrays of arrays and arrays of structs are globals reached through
places (`g[i].f[j]`): Tl0/Surface.lean gives each step's address (a
bounds-checked element, a field offset with parse.tl's decl_struct layout)
and reads or writes the scalar at it with load8/load64/store8/store64.
Initialized globals (`var g: T = "...";`) start with their bytes. Enums are
numbers (`E.V`, `E.count`, the cast `E(x)`) and a `match` is enum.tl's
rewrite, an if/else chain over a hidden let. Attributes (`@total`,
`@span`, `@pre`, ...), `@legacy;` and `priv` are read and dropped. Out
of the core: read/mmap/argc/argv/mprotect/call2/syscall6/arena_reserve/rdtsc
and the Rust-style sugar (tl0c desugars it first; desugar before handing code
here).

## The semantics

`evalExpr`, `evalArgs`, `callFn`, `execStmts`, `execStmt` and `execWhile`
are one structurally recursive evaluator over gas: every step spends one unit
and running out is `Halt.gas`, the evaluator's limit rather than a tl0
behaviour. A result is a value or a `Halt` (`exit c`, `trap kind`, `ub why`,
`gas`) together with the state it ended in, so events before a halt count.
The state is memory (`Nat → BitVec 8`, zero where nothing was stored),
locals (innermost first; a block drops what it declared), the adc/sbb carry,
the arena's bump pointer, the call depth and the events (`write fd bytes`).

What it says, each read from tl0c (gen.tl, x86.tl) and checked by the fuzzer:

- `+ - *` trap on carry, borrow, overflow; `/ %` on a zero divisor; `<< >>`
  on a count above 63 (and `<<` drops the high bits); `& | ^`, comparisons
  (0 or 1) and `wadd wsub wmul mulhi` never trap; `&& ||` short-circuit to 0
  or 1; operands and arguments run left to right.
- A u8 load zero-extends; a u8 store traps above 255; `g[i]` traps when
  `i >= N`, before the stored value runs.
- `while c fuel n`: `c` runs before every iteration and the (n+1)-th entry
  into the body traps (`continue` goes back to `c`).
- A call runs its arguments, then traps when the depth would pass 10000
  (rt.tl's ASM_MAX_DEPTH); main runs at depth 1; `calldepth()` is the depth.
- `adc(a, b, c)`/`sbb` trap on `c > 1` and set the carry `carry()` reads.
- `arena_alloc(n)` rounds n up to 8 (trapping on overflow), hands out the
  next bytes of a 16 GiB arena (trapping when full) and they read 0.
- `store32(a, v)` traps when v >= 2^32 (before the store); `load32` zero-extends.
  `vcopy(d, a, n)`, `vzero(d, n)`, `viszero(a, n)` and `veq(a, b, n)` act
  on n bytes, each range in the data segment or the arena's handed-out
  bytes (else ub); the fences return 0.
- `write(fd, buf, off, len)` traps when `off + len` overflows or passes
  buf's length, else is an event and returns len (fd 1 or 2).
- main's value is the exit status (the kernel keeps its low 8 bits); `exit`
  ends the run. Natively every trap is one SIGILL (ud2); here it has a kind.
- Globals are laid out as parse.tl's layout_vars does: 8-byte aligned from
  0x10000008 (after the reserved depth word at 0x10000000): the initialized ones in declaration order, then the
  uninitialized ones up to 1 MiB, then each larger size class. The arena's base is a parameter (`Env.arenaBase`): natively it
  is an mmap address, which the fuzzer pins by running with ASLR off.
- `ub` is what native code does without a defined meaning: memory outside
  every object (a global, or arena bytes already handed out), a write to an
  fd other than 1 or 2, a name the checker rejects. tl0c's @total checks prove
  exactly these and the traps unreachable; the fuzzer never compares a ub run.

## Differential fuzzing

A generated program (Tl0/Gen.lean: globals, some initialized, structs,
arrays of structs and of arrays written and read through their places, enums
and matches with and without `_`, up to three functions calling earlier
ones, arena words and blocks the wide forms reach, counted and free loops
with fuel that is sometimes too small, every operator and intrinsic, values
biased to small numbers and edge cases, an occasional 10,000-deep recursion)
is printed as
tl0 source; tl0c builds it and the ELF runs with ASLR off; the same text is
parsed back by Tl0/Parse.lean and evaluated. Programs write their effects:
`put(v)` writes v's 8 bytes and main writes every global at the end, so the
comparison covers how the run ended (exit status, or SIGILL for a trap) and
every byte written. Mutants (Tl0/Mutate.lean) take a real function from a
corpus file (scripts/lean-diff.sh passes exec/word.tl, u256.tl and
lib/mem.tl, and selects `xo_ntcpy` from xe/xe_sys.tl; the reader also takes
std/ bitset, bytes, fixed_vec, hex, ring,
sort, span, table and u256, exec/ alist, gas, logs, span, forks, tx, state
and trace, and lib/ cap, json and layout, and `a.tl+b.tl` reads files as
one program; `FILE#FUNCTION` restricts which function is mutated), change operators, constants, operand
order, wrapping against checked arithmetic, statements or loop fuel, and call
it on arena words with random limbs. A divergence is shrunk greedily
(statements dropped, branches spliced, expressions replaced by operands or
small numbers) while it diverges the same way, and written to OUT/div<k>.tl
with both sides' results.

### Source coverage

`lean/.lake/build/bin/tl0lean coverage 64 1 --focused=8` inventories emitted
source forms. The denominator is 90: the core named intrinsics (including
`write` and `bufaddr`), operators, and the declaration, statement, call,
enum/match and place forms listed in Tl0/Coverage.lean. This is not execution
coverage or a count of the full tl0 language: it excludes forms the generator
cannot print, such as const declarations and enum name tables, and intrinsics
with no Lean model such as `rdtsc`.

At seed 1, 64 grammar cases emit 83/90 forms; adding eight focused cases
emits 90/90 (`Tl0/Focus.lean` adds first-principles edge-case families for
call depth and inlined leaf depth guards, arithmetic/shift/div/store overflow
traps, arena alignment/16 GiB bounds and loop fuel boundaries, write bounds,
global data-segment layout and range-bound propagation). The focused
suite also makes the order of nested index/RHS effects visible, branches on
grouped and wildcard enum cases, and sweeps all 241 vector widths with
overlapping ranges. `LEAN_DIFF_FOCUSED=964 sh scripts/lean-diff.sh 200 0 OUT`
runs one full width sweep; the corpus harness observes the first 64 bytes of
each pointer buffer, enough to see both halves of `xo_ntcpy`'s copy block.

### Results

Fuzzed against seed/tlc (the committed tl0c, sha256 238a1747...f29) on main
2211b723. Every
compared run agreed on how it ended and on every byte it wrote, except the
calldepth() runs (D1).

| Run | Programs | Agree | Diverge | ub, not compared | Rejected by tl0c |
| --- | ---: | ---: | ---: | ---: | ---: |
| grammar, seed 20261129 | 10,000 | 10,000 | 0 | 0 | 0 |
| grammar, seed 20261130 (signal-exact, u8 bound values) | 10,000 | 10,000 | 0 | 0 | 0 |
| mutants of word.tl, u256.tl, lib/mem.tl | 2,499 | 2,251 | 0 | 172 | 76 |
| grammar with calldepth(), seed 777000 | 1,000 | 997 | 3 (all D1) | 0 | 0 |

The second grammar run's programs ended in exit 3,218 times and in traps
6,782 times: sub 1,925, fuel 1,469, bounds 1,162, div 745, u8 485, carry-in
240, shift 228, add 189, mul 161, write 160, depth 18. 668,193 bytes of output
were compared. Its exit statuses are told apart from signals (a status of 132
from SIGILL), which the first run's were not. The 76 rejected mutants had a
statement deleted that declared a name used later (error 30); the 172 ub
mutants load or store outside every object (below).

Negative controls: the same 300 programs (seed 4242) against a copy of the
semantics with one deliberate bug each: `<=` computed as `<` diverged on 15,
a loop body allowed n + 1 times on 30, a u8 store bound of 256 instead of 255
on 0 with the first generator and 1 once u8 stores draw values at the bound.

On seed/tlc from 372113644, the focused width sweep (seed 0) agreed on
200/200 grammar programs and 964/964 focused programs. Of 48 mutants, 44
agreed, three had raw accesses outside their objects, and one was rejected
after deleting a needed declaration. Another 64/64 grammar cases agreed
with `--calldepth` enabled.

### Real-code and optimization-pass differential fuzzing

`Tl0/RealCode.lean` (`tl0lean realcode TL0C PER SEED OUT [--opts=all|core|rotate|none] [--checked] [--list] [--gas=N] CORPUS...`, also wired into `scripts/lean-diff.sh` via `--realcode=` and `--opts=rotate`) runs whole, unmutated functions from `src-tl/` with eight input profiles (zeros, max limbs, limb/crypto-prime boundaries, exact pointer aliasing, partially overlapping slabs, extreme lengths, structured ASCII/hex/RLP/JSON bytes, and random inputs) and global-state seeding, comparing Lean against `tl0c` across optimization levels (`TL_OPT=0`, `TL_OPT=1`, `TL_OPT=2`) and individual pass toggles (`TL_OPT_OFF=facts,ranges,depth,ra,regs,inline,cse,isel,cold`) with automatic pass-toggle bisection.

Across `src-tl/` (core libs, `std/`, `crypto/` including BLS12-381, all 18 ledger `node/pc_lg_*.tl` modules via an in-memory 256-bit KV store, `oracle/gen_*.tl`, `x86`/`x86dec`, `store/`, `consensus/`, `proto/`, `xe/`, `tl0c/`, `tl0tv/`, `tvx/`), `tl0lean realcode --list` loads **3,808 unique real `src-tl` functions**. Full differential sweeps agreed with zero remaining divergences:
- Core + `std/` + `lib/` + `exec/` + `node/hex` + `node/rlp` + `xe_sys`: 350/359 agreed (0 diverge, 0 rejected, 271,401 bytes compared).
- `crypto/` symmetric/hash (`aes`, `blake2f`, `blake3`, `chacha20poly1305`, `sha256`, `hmac_sha256`, `keccak`, `transcript`, `ripemd160`, `sha1`): 120/126 agreed (0 diverge, 0 rejected, 84,108 bytes compared); elliptic-curve/pairing modules (`bn254`, `ed25519`, `p256`, `secp256k1`, `x25519`, `bls12381`): 556 executed, 73 agreed within depth budget (0 diverge, 0 rejected).
- Ledger `node/pc_lg_*.tl` (all 18 modules): 160/164 agreed (0 diverge, 0 rejected, 117,616 bytes compared; found D6 prior to fix).
- Extra `src-tl` (25 modules: `x86`, `x86dec`, `num`, `lex`, `parse`, `elf`, `aara`, `flow`, `lin`, `wasm/mod`, `consensus/codec`, `proto/simplex`, `proto/dkg`, `store/*`, `node/codec`, `pc_abi`, `pc_ip`, `tl0c/*`, `tl0tv/term`, `tvx/x86s`): 400/405 agreed (0 diverge, 0 rejected, 123,026 bytes compared).
- Checked mode (`--checked --opts=core`, keeping `@total`/`@span`/`@pre` intact to exercise `facts` and `cse`): 118/155 agreed across `word.tl`, `u256.tl`, `mem+std`, `sha256+hmac`, `rlp.tl` (0 diverge).
- First-principles semantics edge-case suite (`--focused=200 --opts=core`): 200/200 agreed across all 12 trap kinds and 90/90 source forms.

### Divergences

- **D1, a codegen bug (inliner), fixed by caaedbe2: calldepth() in an
  inlined body read the caller's depth.** examples/d1_calldepth_inline.tl: `small()`, whose body
  is `return calldepth();`, returns 1 when inlined into main, where the
  same body too large to inline returns 2. The semantics (and every real call)
  says 2. gen.tl keeps the depth guard of an inlined call in step with a real
  call (depth + inline level), but `calldepth()` emits `mov rax, r10`
  without adding the level (gen_call's S_CALLDEPTH case). The compiler's own
  t0_deep guard reads calldepth() through the small t0_depth_now, so it sees
  a depth up to the inline level low, inside its 256-call margin. Fixed
  (caaedbe2) by adding the inline level there: the example now exits 34 both
  ways. The fuzzer still leaves calldepth() out unless given --calldepth.
- **Unspecified, should trap or stay a checker obligation: raw memory outside
  every object** (the 172 ub mutants). Natively a load or store past the
  bytes arena_alloc handed out, but within its 16 GiB mapping, reads 0 or
  writes silently, and one into the data segment's padding or its hidden
  words (the arena's pointers, the carry word after the globals) corrupts the
  runtime. Here it is `ub`, which tl0c's @total checks prove unreachable
  (@span, @pre); @trusted and @legacy code has no such guarantee.
- **D2, a Lean parser bug (match lowering), fixed:** the generated match
  temporary could hide a local with the same name inside an arm.
  examples/d2_match_local.tl is the smallest reproduction found: on the
  old parser Lean exits 0 while native exits 42. The temporary now uses
  a name source cannot spell, and both exit 42. The regression is compared
  as written because reprinting can move the token that triggered D2.
- **D3, a codegen bug (`T0_O_DEPTH` + `T0_O_INLINE`), fixed:** leaf functions
  (`t0_leaf == 1`) skip `inc r10`, so on entry `r10 = depth - 1`. When an
  inlined callee at level `x = t0_ilx >= 1` had its depth guard folded into
  the leaf's prologue (`t0_ilh == 1`), `t0_depth_guard` (`src-tl/tl0c/gen.tl`)
  emitted `cmp r10, ASM_MAX_DEPTH - x + 1` (or `ASM_MAX_DEPTH` for `x == 1`)
  instead of `ASM_MAX_DEPTH - x` -- off by +1 for every `x >= 1`.
  `examples/d3_leaf_inline_depth.tl` calls an inlined callee at depth 10001
  from a leaf at depth 10000: previously `TL_OPT=2` and `TL_OPT=1` exited 8
  while Lean and `TL_OPT=0` / `TL_OPT_OFF=depth` / `TL_OPT_OFF=inline` trapped.
  Fixed in `src-tl/tl0c/gen.tl`: both sides and every opt level now trap.
- **D4, an optimization divergence (`T0_O_DEPTH` + `T0_O_INLINE`), fixed:**
  `t0_ilh` unconditionally hoisted inlined callees' depth guards (`t0_ilx`)
  into the caller's prologue even when the inlined call is inside an untaken
  branch (`src-tl/tl0c/gen.tl`). In `examples/d4_hoist_inline_depth.tl`,
  `rec(9998, 0)` reaches depth 10000 without calling `small()`: Lean and
  `TL_OPT=0` / `TL_OPT_OFF=depth` / `TL_OPT_OFF=inline` exit 42, while default
  `TL_OPT=2` (and `TL_OPT=1`) trapped with SIGILL at `rec`'s prologue.
  Fixed in `src-tl/tl0c/gen.tl` (and `src-tl/x86.tl`): the prologue's
  compare checks only the level the semantics checks on every path from the
  entry before anything observable (a return, a syscall, a call that may do
  I/O) happens: `il_post` computes it over pass 1's code, where every guard
  is still at its call, counting real calls of functions that check depth on
  entry and passing quiet ones (`t0_quiet_scan`); it is patched in once the
  body is compiled (`t0_il_fold`). Every other guard stays at its call
  unless that level, a real call on the entry path, or a guard or checking
  call on every path to it (the forward fact `asm_fk` that `x86.tl` carries
  across jumps and labels) covers it. The example now exits 42 at every opt
  level; the focused suite's depth family covers taken/untaken branches,
  zero-trip loops and entry-path inlined calls at the limit, and its
  `hoistEdges` family (`Tl0/Focus.lean`) puts an inlined call at the limit
  in eight control-flow positions. The guards that remain (calls whose other
  paths exit or return before any check: an `exit` in an inlined callee is
  enough) cost 0.9% of the builder bench's instructions a transaction
  (`tests/node/ft_budget`: 39,096 to 39,467 and 41,548 to 41,941); isel
  peepholes landed with the fix (dead moves around returns, exits, fences
  and joins) more than pay for them (38,956 and 41,413), and no static
  `@insns` bound rose.
- **D5, a codegen bug (`T0_O_CSE`), fixed:** `md_cse_call`
  (`src-tl/tl0c/modes.tl`) invalidated kept loads of `@mode(...: unique)` spans
  on `store64`, `store8` and calls with symbol ID `> S_NW_LAST`, but omitted
  `store32`, `store64_nt`, `vcopy` and `vzero` (all `<= S_NW_LAST`). In
  `examples/d5_unique_cse_store.tl` (valid `@total` code), default `TL_OPT=2`
  (and `TL_OPT_OFF=isel` / `TL_OPT_OFF=facts` on smaller spans) silently
  returned stale pre-store values (80 instead of 203), while Lean and
  `TL_OPT=0` / `TL_OPT=1` / `TL_OPT_OFF=cse` returned 203. Fixed in
  `src-tl/tl0c/modes.tl`: Lean and every opt level now exit 203.
- **D6, a Lean semantics bug (global layout), fixed:** found directly by
  real-code fuzzing of `src-tl/node/pc_lg_account_keychain.tl`
  (`tlg_account_keychain_nw`, `tlg_account_keychain_pbuf`). `tl0c` initializes
  `data_size = 8` (`src-tl/tl0c/parse.tl`) to reserve the 8-byte depth word at
  `ASM_DEPTH_ADDR = 0x10000000`, so globals start at `0x10000008`. Lean's
  `layout` (`lean/Tl0/Semantics.lean`) started at offset 0, putting every
  `bufaddr(g)` 8 bytes too low (`examples/d6_bufaddr_layout.tl`: Lean 0 vs
  native 8). Fixed in `lean/Tl0/Semantics.lean`: both now exit 8.

## Theorems

- `Tl0.deterministic` (Determinism.lean): `Terminates E s o` (some gas runs
  main to `o`, not `.gas`) has at most one `o`. It rests on `mono`: one
  more unit of gas never changes a result that did not run out, for all six
  evaluator functions at once.
- `Tl0.Examples.w_add_c_s_correct` (WordAdd.lean): for 32-byte words a, b,
  d in the arena (d may alias a or b) and depth to spare, word.tl's
  `w_add_c_s(d, a, b)` as parsed from the source returns normally, d's limbs
  hold (a + b) mod 2^256, the value is the carry (a + b) / 2^256, and the
  caller's locals, depth and events are unchanged.

Both use only propext, Quot.sound and Classical.choice (`#print axioms`):
no `sorry`, no `native_decide`, no `bv_decide`.

Logic.lean has what such proofs need: judgments `EvE`, `EvA`, `EvC`,
`EvS`, `EvSs` (some gas gives this result, and by `mono` every larger gas
does), one rule per construct, and memory lemmas (`read64_write64_same`,
`read64_write64_far`). WordAdd.lean's `ev` tactic applies the rules goal by
goal; a straight-line function goes through in seconds, leaving only the
arithmetic.

## The WP layer (Tl0/WP.lean)

An axiomatic semantics for the same core, after Schäfer, Schneider and
Smolka, "Axiomatic Semantics for Compiler Verification" (CPP 2016): a
total-correctness judgement ⟨σ⟩ c ⟨Q⟩, written `Wp E c σ Q`, says c run from
σ ends, and how it ends satisfies Q. As the paper's IC indexes
postconditions by continuation labels, Q is indexed by an outcome label
(`Out`): a value (a `Flow` for statements: fall through, break, continue,
return v; the function's value for a call; the word for an expression) or a
stop (`exit c`, `trap kind`, `ub`). The evaluator's gas is no label.

The judgement is an inductive predicate with the paper's rules over the
evaluator's one-step unfolding (`step`: a result, a jump to code, or code
followed by a continuation): a result in Q; a jump whose target satisfies Q;
and `c; k` with an interpolant P, where c satisfies P, P's values lead k to
Q, and P's stops are Q's. The rule of each construct is a theorem, as an
equivalence (the paper's Theorem 11):

| construct | equation |
| --- | --- |
| `s; rest` | `wp_seq`: wp s Q[normal ↦ wp rest Q] |
| `if c t f` | `wp_ite`: wp c (v ↦ wp t or wp f, by v ≠ 0, in their scope) |
| `while c fuel n` | `wp_while`, `wp_loop`: unfolds at most n times, then the fuel trap |
| `f(vs)` | `wp_call`: ub or the depth trap, else wp body from the entry state, its end mapped back |

Proved (no sorry, no native_decide, no bv_decide; `scripts/lean-axioms.sh`):

- `adequacy`, `adequacy_out` (the paper's Theorem 18): ⟨σ⟩ c ⟨Q⟩ iff the
  evaluator, given enough gas, reaches a label ℓ and state τ with Q ℓ τ; by
  `out_stable` every larger gas reaches the same. `wp_iff_lift`: once some
  gas ends, the judgement is that end.
- `wpf`: the predicate transformer computed by structural recursion, one
  unfolding `wpF` per unit of budget (`wpf (g+1) = wpF (wpf g)`, the g-th
  approximation from ⊥). `Wp` is a fixed point of the same `wpF` (`wp_fix`)
  and the union of the approximations (`wp_iff_wpf`, the paper's Lemma 40);
  `wpf_iff_run` says the g-th approximation is the evaluator at gas g. The
  equations hold for every transformer that respects equivalent
  postconditions (`F_seq`, `F_ite`, `F_loop`, `F_call`), so `wpf_seq`,
  `wpf_ite`, `wpf_loop`, `wpf_call` are the same equations with the budget
  stepping down. tl0 needs no general fixed point: loops carry fuel and calls
  the depth limit.
- From determinism: `wp_iInter` (the paper's Theorem 22, for every nonempty
  family, `wp_and` the binary case), `wp_iUnion` (continuity, Lemma 38),
  `wp_singleton` (Theorem 21), `wp_false` (Lemma 3); `Wp.mono` (Fact 10).

## Refinement: what tl0tv proves per function (Tl0/Refine.lean)

Refinement is specification preservation (the paper's section 7),
`Refines X E c E' c'`: every postcondition the contract X admits that holds
of c in E from σ holds of c' in E' from σ, i.e. wp c Q ⊆ wp c' Q. The
contract is tl0tv's rule that ub and the traps the caller rules out carry no
obligation (`Contract.excluded`): an admissible Q (`Post.Respects`) is
false at ub and at every excluded trap, so ⟨σ⟩ c ⟨Q⟩ already says the source
avoids them from σ and the target owes Q only where the source is defined;
and at a halt Q reads only what a halt leaves observable (memory, events,
carry, the arena: `State.forget` drops the frame's locals and depth), so an
optimised function may trap with different locals. `refines_iff_runs`
restates it on runs (the paper's Theorem 34, (2) ⇔ (4)): every end of the
source with a defined label is an end of the target, with the same state
(at a halt, the same observable state); `refines_iff_triples` is (3).

Proved: a preorder (`Refines.refl`, `Refines.trans`), compatible with the
statement contexts (`Refines.seq`, `Refines.cons_left`,
`Refines.cons_right`, `Refines.ite`, `Refines.loop`, `Refines.while`), and
validated functions compose across calls (`link`): if each function of E'
meets its obligation against E's function of the same name, every piece of
code, every call to main included, refines from E to E'.

The per-function obligation is `FnRefines X E' fn fn'`: the same arity,
and for every argument list and caller state σ (with depth to spare), and
every admissible Q on the call's value and the caller's state,

    ⟨σ.enter fn vs⟩ fn.body ⟨Post.leave σ Q⟩  →  ⟨σ.enter fn' vs⟩ fn'.body ⟨Post.leave σ Q⟩

in the program E' whose callees are already the validated ones. That is the
statement a translation validator discharges per function, with
`Post.leave` the call's return (the value of a return, else 0, and the
caller's locals and depth back). `link` is the direction of Theorem 34 the
validator needs: per-function obligations give whole-program refinement
without a separate argument about calls, recursion included.

Worked example (`Examples.fold_refines`, `fold_prog`, `fold_call`):
`fn f(x) { let y = 2 + 3; return x + y; }` against the constant-folded
`fn f(x) { return x + 5; }`, under every contract and in every program: both
return x + 5 or both trap on the add, the source's trap state holding the
local y the target dropped. Every call to f then refines by `link`.

## The cell algebra's commutation (Tl0/Commute.lean)

docs/HILLCLIMB.md's cell algebra (section 3.2) says two delta ops on one
cell commute when their windows hold in either order. Here the debit is
`if a <= c { c = c - a; } else { exit(1); }` and the credit `c = c + b;` on a
u64 global c: under the window a ≤ c and c + b < 2^64 (`Window`),
`commute` proves wp (debit; credit) Q = wp (credit; debit) Q for every Q, both
ending normally with c - a + b in the cell (`debit_credit_wp`,
`credit_debit_wp`). `not_commute_outside_window` shows the window is
needed: from c = 0 and a = b = 1 the debit reverts first but succeeds after
the credit.

## Using this as the validator's specification (hillclimb/cert)

The validator should prove, per function of a program tl0c accepts, that the
machine code refines `callFn`:

1. **Values and memory.** `Word` is `BitVec 64`, Janus's W64. Relate this
   `Mem` to Janus's `Memory` byte for byte over the data segment
   (0x10000000 + layout) and the arena; `Mem.read64 m a` is Janus's
   `readLE a 8` when the bytes agree (both little endian). Run the semantics
   with `Env.arenaBase` = the machine's arena base: a refinement proof
   quantifies over it.
2. **Machine state.** `State.depth` is r10, `State.carry` r11 (when the
   program uses adc/sbb/carry), `State.events` the write syscalls in order.
   Locals map to frame slots or the registers tl0c's allocator chose: the
   relation is per function and comes from the validator's own analysis of
   the code, not from tl0c.
3. **Outcomes.** `R.ok v s'` from `callFn` ↔ the function returns with
   rax = v and the related state; `Halt.trap _` ↔ control reaches the shared
   ud2 (tl0c emits one trap label); `Halt.exit c` ↔ the exit syscall with
   rdi = c. `Halt.ub` is outside the refinement: the validator may assume it
   unreachable for code tl0c's @total checks accepted, and must not for
   @trusted or @legacy code.
4. **Statement.** The per-function obligation is `FnRefines` (above), with the
   machine code's meaning in place of fn'. Equivalently, with the gas-free judgments: for every s related to the
   machine state at f's entry with arguments vs, `EvC E f vs s v s'` implies
   the machine returns related to (v, s'), and a trap halt implies it reaches
   ud2. Calls compose through the callee's proven statement (inlined calls
   too: the semantics has no inlining, the code must match it). Determinism
   means the spec never offers two answers to choose between.
5. **Programs into Lean.** `tl0lean ast FILE` prints the AST to paste; keep
   a `#guard` that the parser still reads that AST from the source, as
   WordAddAst.lean does, so the proof and the source cannot drift apart.

Known gaps between this spec and tl0c, which the validator must treat as
open: D1 below (`calldepth()` under inlining); @pre conditions tl0c checks
on entry when a caller did not prove them (dropped here); and everything
outside the core.

## tl-ledger and the protocol invariants

The same project holds a semantics of tl-ledger (lean/Ledger/: the ops of
examples/*.tl as interp.tl runs them, with a parser bridge from the specs'
sources, differentially fuzzed against tlc run by scripts/ledger-diff.sh)
and theorems over it (lean/Invariants/): tempo's runtime-checked protocol
invariants (supply conservation, the supply cap, the fee manager's escrow,
nonce monotonicity and more) proved for every op of their specs. See
lean/Invariants/README.md and lean/Invariants/CATALOGUE.md.

```
lake build Ledger Invariants ledgerlean    # the semantics, the theorems, the fuzzer's binary
sh scripts/ledger-axioms.sh                # axioms, no sorry, spec ASTs at their sha256
sh scripts/ledger-diff.sh 300 1            # every spec, both generators, against tlc run
GROUP=ledger sh scripts/test.sh            # both, as a test (opt-in: needs elan)
```

## gen0's output refines the ops (lean/Gen0/)

gen0 compiles a tl-ledger spec to the tl0 module the node links
(src-tl/node/pc_lg_*.tl). lean/Gen0/ proves, for tip20_core, that the tl0
functions gen0 emits for every op (transfer, mint, burn, approve,
transfer_from, set_supply_cap) refine the ledger ops they come from: from
any state, the call returns normally, changes only memory and the carry, and

- when the ledger op completes, returns 0 and leaves the store the op
  leaves;
- when it reverts (require ... else NAME), returns gen0's number for NAME
  (InvalidRecipient 1, InsufficientBalance 2, UnderOverflow 3,
  SupplyCapExceeded 4, InsufficientAllowance 5) and leaves the store as it
  was;
- when it faults (overflow, underflow), returns LR_FAULT, and the caller
  rolls the op back as it does for any fault.

The dispatcher tlg_tip20_core_call(op, a) refines the ledger's run of the
spec's op number op (Gen0/Call.lean, call_refines: gen0's O_ constants follow
the spec's order); for op >= 6 it returns LR_FAULT and changes nothing. Its
span is 256 bytes of arguments, so its hosts' contract is over that span, and
a host for a span meets every narrower op's contract (Host.mono).

The spec's invariants carry over (Gen0/Carry.lean): for every predicate P
that tip20_core's ops keep (Ledger.Kept, as lean/Invariants/ proves them),
call_keeps says that when the dispatcher returns anything but LR_FAULT the
hosts' store is one where P holds. Supply conservation in gen0's code is

```
theorem call_conserves (M : ModC E) (H : Host E (Own M.wb a.toNat 256)) ...
    (hR : H.Rel σ.mem S) (hS : (S.sum 0 : Int) = S.get (2, 0, 0)) :
    Wp E (.call "tlg_tip20_core_call" [op, a]) σ
      (KeepsPost H σ fun S' => (S'.sum 0 : Int) = S'.get (2, 0, 0))
```

(state 0 is balance, 2 total_supply): from a store whose balances sum to the
total supply, every op the dispatcher runs returns normally, and unless it
returns LR_FAULT (which the caller rolls back) it leaves a store where they
still do. call_supply_bound and call_cap_bound carry total_supply <=
supply_cap and supply_cap <= u128::MAX the same way.

The tl0 side is the functions as gen0 writes them, extracted verbatim from
src-tl/node/pc_lg_tip20_core.tl and src-tl/node/pc_lg.tl by
lean/Gen0/extract.sh into examples/gen0_tip20_core.tl and read by the
core parser (Gen0/Ast.lean, checked by a #guard at build time). The ledger
side is Ledger.runOp over Ledger.Specs.tip20_core (Gen0/Ops.lean unfolds each
op into its case split; each op's AST is checked against the spec's by rfl).

The storage hosts tlg_tip20_core_get and _put call into the node, outside
the core subset, so the theorems hold for every host meeting a contract
(Gen0/Host.lean): a relation Rel between memory and the ledger's store that
does not depend on the bytes the op owns (its 1152-byte workspace and its
argument words); get writes the cell's value into its 32-byte destination
and touches no other owned byte; put stores a word into the cell and touches
no owned byte. The other assumptions: the arguments and the workspace are in
the data segment and disjoint, the workspace's first word (the zero key) is
0, and three call levels of depth remain.

```
  Gen0/extract.sh       copies gen0's functions out of the node's sources (examples/gen0_tip20_core.tl)
  Gen0/ast.py           writes Gen0/Ast.lean from tl0lean ast of the extract
  Gen0/Src.lean         the extract is still gen0's output, verbatim
  Gen0/Sx.lean          forward symbolic execution over the wp judgement
  Gen0/Word.lean        lr_set, lr_cmp: one word written; the limbs compared from the top
  Gen0/AddSub.lean      lr_add, lr_sub: 256-bit add and subtract with carry out
  Gen0/Ops.lean         the four ops as the ledger runs them
  Gen0/Host.lean        the module (Mod), the hosts' contracts (Host), the frame (Ag)
  Gen0/Transfer.lean    transfer_refines (with the outcome relation Matches)
  Gen0/Mint.lean        mint_refines
  Gen0/Burn.lean        burn_refines
  Gen0/TransferFrom.lean transfer_from_refines
  Gen0/Approve.lean     approve_refines, set_supply_cap_refines (ModC: the whole module)
  Gen0/Call.lean        call_refines: the dispatcher (sx_ret_call, Host.mono)
  Gen0/Carry.lean       call_keeps, call_conserves: the spec's invariants in gen0's code
  Gen0/Spec.lean        transfer_spec, transfer_from_spec, approve_spec, node_approve_spec: every ensures
                        and modifies clause of the op in gen0's code (Invariants/Tip20/Clauses.lean)
  Gen0/T20N/            the same for gen0's tip20_node module (below)
```

`lake build Gen0` checks them, and that every function and constant of
examples/gen0_tip20_core.tl is still in gen0's output verbatim
(Gen0/Src.lean); Invariants imports Gen0, so scripts/ledger-axioms.sh builds
them and checks their axioms (LedgerAxioms.lean) with the invariants'.

### tip20_node (lean/Gen0/T20N/)

gen0's module of examples/precompiles/tip20_node.tl
(src-tl/node/pc_lg_tip20_node.tl), extracted by Gen0/extract.sh tip20_node
into examples/gen0_tip20_node.tl, read into Gen0/T20N/Ast.lean (Gen0/ast.py
tip20_node) and checked against the sources by Gen0/T20N/Src.lean; the
spec's ops are Gen0/T20N/SpecOps.lean (Gen0/opsast.py, each the spec's op at
gen0's number by rfl). Each op's function refines its ledger op as for
tip20_core (OpPost, Matches, with gen0's tip20_node error numbers:
UnderOverflow 1, Paused 2, Unauthorized 3, InvalidSupplyCap 4,
SupplyCapExceeded 5, InvalidPolicy 6, InvalidQuote 7), with these
differences:

- The workspace is 1312 bytes, filled once: ws() sets the spec's twelve
  constants at wb + 544 + 32 c on its first call and its @once flag
  (tlg_tip20_node_w). The op theorems assume Init (once the flag is set the
  constants are there; true of the zero state); ws_spec proves both paths.
- gen0's let-locals live in the workspace (wb + 32 .. wb + 544) beside the
  scratch words (wb + 1056 .. wb + 1312); the frame Ag keeps every other
  owned byte: the zero word, the constants, the flag and the 256 bytes of
  arguments (Args: in the data segment, apart from the workspace and flag).
- Host has, beside get and put, contracts for node/pc_lg.tl's lr_mul,
  lr_div and lr_divc, which call exec/word.tl's w_mulp_s and w_div outside
  the extract: they are assumptions, what the word library computes (the
  product when it fits, else 1; floor division by a nonzero divisor).
  lr_copy and lr_iszero are proved from their sources (lr_iszero's viszero
  through W_eq_zero).

```
  Gen0/T20N/Host.lean    Mod, Own, Scr, Consts, Init, Args, Host; lr_iszero_spec, lr_copy_spec
  Gen0/T20N/Base.lean    sx_gassign, ws_spec, Fns, Ag, errCode, Matches, OpPost, n0_* tactics
  Gen0/T20N/Views.lean   balance_of
  Gen0/T20N/Views2.lean  the other plain views, the role constants, transfer and mint (16 ops)
  Gen0/T20N/Flags.lean   is_paused, has_role, user_reward_info, approve, burn, burn_from
  Gen0/T20N/Admin.lean   set_role, renounce_role, set_role_admin, pause, unpause,
                         set_supply_cap, set_next_quote
  Gen0/T20N/Arith.lean   quote_token, next_quote_token, change_policy, get_pending_rewards
  Gen0/T20N/Call.lean    call_refines: the dispatcher, all 34 ops
  Gen0/T20N/Carry.lean   call_steps, call_keeps, call_supply_kept, call_conserves
```

Every op of the module refines its ledger op, and the dispatcher
tlg_tip20_node_call(op, a) the spec's op number op (call_refines). The
TIP-20 invariants proved on the spec carry over (Gen0/T20N/Carry.lean): the
node module's ops never move supply or balances (the reference's transfer,
mint and burn run in the node's step after the op, outside gen0's module;
Invariants.tip20_node_supply_kept and _balance_kept), so in gen0's code

```
theorem call_supply_kept (M : Mod E) (F : Fns E) (H : Host E (Own M.wb M.fl a.toNat)) ...
    (hR : H.Rel σ.mem S) ... :
    Wp E (.call "tlg_tip20_node_call" [op, a]) σ (StepPost H σ S fun S S' =>
      (∀ x y, S'.get (4, x, y) = S.get (4, x, y)) ∧ ∀ x y, S'.get (5, x, y) = S.get (5, x, y))
```

(state 4 is total_supply, 5 balances): every op the dispatcher runs returns
normally and, unless it returns LR_FAULT (rolled back), leaves the hosts'
store with the total supply and every balance as they were; and
call_conserves carries sum(balances) == total_supply the same way.

### Other node modules (lean/Gen0/Nonce/, lean/Gen0/FMN/)

The tip20_node framework is instantiated for gen0's other node modules
(Host.lean and Base.lean generated from Gen0/T20N's, with the module's
names, workspace size, constants, error numbers and outside calls; the
extract, Ast and SpecOps as for tip20_node: Gen0/extract.sh MODULE,
Gen0/ast.py MODULE, Gen0/opsast.py MODULE NS). Each op theorem has the
tip20_node shape (MODULE's ops over Ledger.Specs.MODULE).

- nonce (Gen0/Nonce/): all 3 ops, the dispatcher (call_refines), and the
  spec's invariants carried (Carry.lean: call_steps, call_keeps;
  call_nonce_mono, no replay: no op the dispatcher runs lowers a 2D nonce;
  call_ptr_bound).
- fee_manager_node (Gen0/FMN/): all 18 ops (Views, Setters, Amm:
  rebalance_swap, Rollback: burn and mint), the dispatcher (call_refines;
  burn and mint with OpPostRB), and the spec's invariants carried over the
  embedder's journal (Carry.lean: call_steps, call_keeps, call_lp): every op
  the dispatcher runs that does not fault leaves a store related to the
  start, in memory, or after a rollback op's revert in the embedder's
  rollback of it. Its Host adds lr_mulc to the multiply and divide
  contracts.

Rollback ops (fee_manager_node's mint and burn) may revert after a put: the
cells written before the revert are the embedder's to roll back
(src-tl/gen0.tl's header). Their refinement theorems use MatchesRB (a revert
gives the error's number and some store in memory), and over a journal
(Gen0/FMN/Journal.lean, Host.withJournal) the embedder's rollback restores
the start store (OpPostJ). The journal is an explicit Host obligation:
Journal.undo m is the memory after the embedder rolls the call's journal
back, and get, put and the word helpers keep what undo m holds. The node
meets it: a metered put is np_sstore (src-tl/node/pc.tl) and an unmetered
one hd_sstore (src-tl/node/handler.tl), both through sx_sto_write, which
journals the old value (jr_push JrKind.Sto, src-tl/exec/state.tl); the
module's pending packed words are flushed on a revert too, so their writes
are journaled the same way; the mint path's step hook (fe_mint_xfer, a
TIP-20 move, src-tl/node/pc_fee.tl) writes through the same store. A nonzero
return becomes a revert status (tlg_fee_manager_node_rev, then
if_pc_success = 0 in tempo_precompile_call, src-tl/node/pc.tl), and every
caller of the precompile seam snapshots the journal before the call and runs
jr_revert on a failed one: the EVM's CALL (src-tl/exec/evm.tl), the
transaction's top-level call (src-tl/exec/tx.tl) and the AA handler's calls
(src-tl/node/handler.tl). The ghost cells (out, out_b, step) are per-call
outputs in the module's node buffer, read only on success.

### account_keychain (lean/Gen0/AK/)

All 18 ops of gen0's account_keychain module (src-tl/node/pc_lg_account_keychain.tl)
refine Ledger.Specs.account_keychain, and so does the dispatcher (Call.lean,
call_refines; update_spending_limit and get_remaining_limit are rollback ops,
with OpPostRB and the journal of Gen0/AK/Journal.lean). The module's Host
(Gen0/AK/Host.lean) differs from tip20_node's in three ways:

- pforget(s, k0, k1), the node's drop of a clean pending packed word before
  a fresh read, is a contract: it keeps the store relation and every owned
  byte.
- The spec's own bool cells (BoolSt: out_bool, out_rev, key_enforce,
  key_revoked, key_admin, is_scoped, scope_target, witnesses; the node keeps
  them in one-bit fields or ghost words) hold 0 or 1 in every represented
  store (Host.bools), and put of such a cell takes a 0 or 1 (its
  precondition). The ledger reads a bool cell b as b == 1 while gen0
  normalizes it with lr_bool (proved, lr_bool_spec) and tests it against 0;
  Host.bools is what makes the two agree.
- No word-library calls: the module's arithmetic is lr_add and lr_sub.

Seven ops start with the same ensure_admin_caller check (the spec's guard
admin_caller); Gen0/AK/Admin.lean proves its code once for both of gen0's
layouts of it (adminA_spec, adminB_spec) against the ledger's two
statements (AdminOK, runOp_admin_ok, runOp_admin_rev).

The keychain invariants proved on the spec carry over to the dispatcher
over the embedder's journal (Gen0/AK/Carry.lean): a burned witness stays
burned (call_witness_burned), a revoked key stays revoked (call_revoked_once)
and never gets an expiry back (call_revoked_dead), a limit row's max stays a
u128 (call_max_u128), a changed grant cell was changed by a caller who
passed ensure_admin_caller, at its own row (call_grant_authority), and a
transfer or approval the dispatcher accepts (returns 0) under the
transaction's access key was made with an unrevoked, unexpired key within
its limit (call_xfer_ok, call_approve_ok), so a revoked or expired key's
spend is refused (call_xfer_refused, call_approve_refused).

### stablecoin_dex_node (lean/Gen0/DEX/)

All 21 ops of gen0's stablecoin_dex_node module (src-tl/node/pc_lg_stablecoin_dex_node.tl)
refine Ledger.Specs.stablecoin_dex_node, and so does the dispatcher
(Call.lean). book_index_for_key, create_pair, set_book_index, get_order and
get_tick_level are rollback ops (OpPostRB, Gen0/DEX/Journal.lean). The
module's Host is fee_manager_node's (get, put and the word-library
contracts lr_mul, lr_div, lr_divc, lr_mulc) plus: lr_hi128 is proved
(lr_hi128_spec: the u128 bound gen0 checks before a write into one of the
spec's u128 states, U128St, answering LR_FAULT where the ledger overflows),
and Host.rv says the store relation does not depend on the 32-byte global
tlg_stablecoin_dex_node_rv, the value price_to_tick leaves with its revert.

get_tick_level walks a tick level's order list (the spec's walk) with a
while loop, proved with sx_while_inv (TickLevel.lean), on every run. Tempo's
walk (get_price_level from T12) has no limit of its own: its gas ends it,
each order read metered. The spec's walk (Ledger.walkLoop, interp.tl's
IT_WALK_FUEL) stops after 2^24 links as gen0's loop does, a cap no
transaction's gas reaches (at least 100 gas a read, 30M gas a transaction);
the code's counter and the walk's fuel add up to 2^24 at every turn.

Carried over the journal (Gen0/DEX/Carry.lean): the book count fits a u32
(call_books_bound), books are only added (call_books_mono), and the
module's ops never raise a DEX balance (call_balance_down).

### tip403_registry (lean/Gen0/T403/)

All 19 ops of gen0's tip403_registry module (src-tl/node/pc_lg_tip403_registry.tl)
refine Ledger.Specs.tip403_registry, and so does the dispatcher (Call.lean);
create_policy_with_accounts is a rollback op (Gen0/T403/Journal.lean). Its
Host has account_keychain's bool-cell rules (BoolSt: policy_set,
has_receive_policy, binding_is_set, auth_out) and contracts for the module's
calls out of the extract: pforget and pfresh (the node's packed-word cache;
the store and owned bytes unchanged), ael (an array argument element's
address) and exec/word.tl's w_from_be (the word becomes the big-endian bytes
it reads). is_authorized_as and check_receive_policy prove their repeated
policy checks once each (Auth*.lean, Receive*.lean).

The two ops with an array argument, create_policy_with_accounts and
migrate_transfer_policy_ids (Loops.lean, for-in loops proved with
sx_while_inv), hold for a host whose array words hold the call's array
(ArrArg: an[k] is its length, at most 524288, the spec's own bound, and
each element is the 20 big-endian bytes ael and w_from_be read); gen0's
loops stop at 524288 elements where the spec's for-in has no limit of its
own. The extract does not copy var tlg_tip403_registry_an (the proofs take
its address from the environment).

Carried over the journal (Gen0/T403/Carry.lean): a set binding stays set
(call_binding_once), the policy counter stays in its bound
(call_counter_bound) and never goes down (call_counter_mono), a created id
fits a u64 (call_created_fit), and a created policy's records never change
(call_records_once).

### Loops (Gen0/Loop.lean)

wp_loop_inv and sx_while_inv prove a while loop with any fuel from an
invariant I k (k the fuel left) that each turn keeps, the condition being
any expression (a call included); sx_while unrolls a loop one turn at a
time, which fits only small fuel.

Lake does not track the files include_str reads, so a warm build passes
Gen0/Src.lean's and Gen0/Ast.lean's guards after a change to the node's
sources alone. scripts/ledger-axioms.sh therefore checks the drift itself on
every run: each lean/examples/gen0_*.tl must equal what lean/Gen0/extract.sh
takes from src-tl/node now (one token changed in a proved function of
pc_lg_tip20_core.tl fails here), and every Gen0 module that reads a file
through include_str is elaborated again (so an extract regenerated without
its Ast fails on Gen0/Ast.lean's guard).

## Machine code: Tl0/X86.lean

A model of the x86-64 subset tl0c emits, over the same Mem: `decodeSeg`
decodes a code segment's bytes by a linear sweep (refusing every byte
sequence outside the subset), `exec` runs the decoded instructions, and
`Refines E f segs Pre K dmax` states that tl0c's code for f refines f's
semantics: under Pre (for tl0c's @span, `spanPre`) and a depth below dmax
the source call ends normally, and the code, from any entry state that
passes the arguments by tl0c's convention (the last of up to three in rax,
then rcx, rdx; more on the stack) with the source's memory and a stack
outside every object the source may touch, returns to the caller with the
source's value, rsp + 8 and every register but rax, rcx, rdx, rsi and rdi
back, and the source's memory outside its K-byte frame.

`scripts/tl0tv.sh --lean NAME OUT FILE...` writes the statement for a
function tl0tv validated (Tl0/X86Gen/NAME.lean: its source text, its code
bytes at the ELF's address, after checking them against the ELF, and the
obligation); Tl0/X86Word.lean proves it for word.tl's w_store4_s:
`Tl0.X86.Word.refines`. scripts/audit.sh (docs/CLAIMS.md) checks the
generated file against the source, the seed and the ELF again.

Tl0/X86Bit.lean proves it for w_pick (`Tl0.X86.Bit.Pick.refines`, one
machine run per path). Tl0/X86Clz.lean proves it for w_nlz32
(`Tl0.X86.Clz.Nlz32.refines`) without a run per path: each instruction is a
lemma naming the next state by its rip, registers and memory (`st_*`), and
each block of the binary search (cmp, jae, or, shl; and the last cmp
against 2^31) a lemma over any code holding it at any address (`blk_shl`,
`blk_lo`), so the 32 paths are five block applications between the
prologue and the epilogue; the source side runs the evaluator once, with
its branches kept as if-then-else (`bind_ite`, `leave_ite`). The whole file
checks in about 10 s.
Tl0/X86Cmp.lean proves it for w_lt_s (`Tl0.X86.Cmp.refines`), the 256-bit
compare, the same way: `iter` is one iteration at any limb k (the two loads,
their address carries, which the @span contract rules out, and the
compare's three ends: return 1, return 0, the next limb or the loop's end),
so the four iterations are four applications of it, and the value is `lt4`,
the top differing limb pair's verdict. It checks in under a minute.

Larger functions go through the symbolic executor of Tl0/X86Sym.lean:
`absRun` runs decoded code over an abstract state (registers known as
values or as S + c for the entry rsp S, the frame's 8-byte slots by their
offset from S, the memory outside the frame, the flags) and returns, with
the state it reaches, the propositions it could not decide itself (loads
and stores outside the frame, conditional jumps not taken); `absRun_sound`
says exec reaches a state the result describes once they hold. simp
evaluates absRun, since offsets, registers and addresses are constants and
only values are terms. Tl0/X86Call.lean composes runs across a call
(exec_add, exec_mono over code that agrees). With CALLS (the leaves a
function's code calls) and DEPTH (its nested source calls), tl0tv.sh --lean
puts the callees' code in the statement and their frames in K; Tl0/X86Add.lean
proves the statement for w_add_c_s and the w_store4_s it calls:
`Tl0.X86.Add.refines`; Tl0/X86Sub.lean and Tl0/X86Neg.lean do w_sub_s and w_neg_s (the executor to the call, Tl0.X86.Word.run for the
callee, the executor to the return).

Since tl0c c7a61f1a a checked function whose @span some call leaves
unproven checks on entry that each span's region ends below 2^47 (gen.tl
t0_span_entry: for a constant length m, p >= 2^47 - m traps; for n * K, n
above 2^47 / K, a carry or an end at 2^47 traps), and its code for the
span's addresses keeps no carry checks. The contract the statements take,
Tl0.X86.spanPre, says the same: each span is n bytes the source may touch
whose region ends below 2^47, what the checker proves at every checked call
(mapped memory lies below 2^47) and what the entry check tests. Under it no
entry check's jae is taken, so the proofs of w_store4_s, w_lt_s,
w_load_be32_s, w_store_be32_s, w_add_c_s, w_sub_s and w_neg_s on the new
code are the old ones with that prefix and without the carry branches.

The semantics (Tl0.Semantics, Tl0.WP) does not run entry checks, the
@span's as the @pre's (Parse.lean): a call there keeps its callee's
contract, as a checked caller proves it. tl0c compiles the check only where
some call leaves the contract unproven (safety.tl sf_pv_sck), which this
semantics cannot see and tl0tv can (it links tl0c): tl0tv assumes the
function's own spans as spanPre does, and at a call traps where the
callee's compiled check would. A run that breaks a contract is outside
every statement here, so the two agree on everything a statement says.

What the proof trusts: the Lean kernel; Tl0.Semantics; this model (the
decoder, each instruction form's meaning, the calling convention as
Refines states it); the processor. Not tl0tv, tl0c or the seed: the bytes
are the ELF's, and the decoder reads them.
