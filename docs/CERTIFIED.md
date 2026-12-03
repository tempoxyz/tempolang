# Certified translation for tl0c

tl0c compiles tl0 straight to x86-64 in one pass over tokens. This document
says how it becomes a phased compiler whose output is checked function by
function against tl0's semantics, with pluggable backends (x86-64 at the
baseline ISA, arm64), and how the checking grows from the standard library
outward. The first increment, a translation validator (tl0tv) and a
superoptimiser's search built on it, is in src-tl/tl0tv/ and scripts/tl0tv.sh;
its results are at the end.

## Where tl0c stands

| phase today | files | what it produces |
|---|---|---|
| desugar, lex | tl0c/lex.tl (ds0_*, t0_lex) | token tables (tok_kind, tok_val, tok_line), interned symbols |
| scope, enums | tl0c/scope.tl, tl0c/enum.tl | priv scoping per file, enum lowering |
| declarations | tl0c/parse.tl (decls, layout_vars) | consts, structs, globals and their addresses, function table (fl_sym, fl_tok, fn_np) |
| checks | tl0c/safety.tl, region.tl, units.tl, session.tl, capck.tl, effects.tl, own.tl, pure.tl, after.tl, ensures.tl, gens.tl, infer.tl, checked.tl | facts and errors, walking tokens; sf_pv_final marks the sums proven not to carry |
| code generation | tl0c/gen.tl (+ gens.tl memo code) | x86 bytes, emitted while parsing each body a second time; two passes per function (count local accesses, then emit with the hottest eight locals in registers); inlining; peepholes that rewind code |
| encoding, image | x86.tl, elf.tl | instruction bytes, the static ELF |
| budgets | tl0c/cost.tl, target_zen4.tl, x86dec.tl | @insns / @cost checked on the decoded output |

There is no AST and no IR: every check re-reads tokens, and gen.tl decides
instruction selection, register allocation, constant folding, inlining and
trap elision in the same walk (spike B below: 71 of gen.tl's 165 functions
emit code, 4,654 of its 7,247 code lines). Two properties make translation
validation possible anyway: tl0c's output depends only on the source bytes,
and every trap tl0c emits is a jump to one ud2 (t0_g_trap), so "traps" is
one observable.

## Phases

The target shape is rustc's: parse, a resolved and typed HIR, a MIR where
checks and optimisations run, then codegen per backend.

1. Parse: tl0c/lex.tl, scope.tl, enum.tl and parse.tl's declarations, as
   today. Output: tokens and symbol tables.
2. HIR: one tree per function, built once from the tokens: expressions and
   statements with every name resolved (local, param, const, global,
   field, function, intrinsic) and every place typed (u64, u8, array,
   struct). The checks that walk tokens today (safety.tl's interval prover,
   region.tl, units.tl, capck.tl, effects.tl, infer.tl, own.tl) move to it
   one at a time; each keeps its error numbers and tests/safety programs.
   tl0tv/src.tl's evaluator is the HIR's reference semantics already: it reads
   exactly what a HIR would hold (names resolved through tl0c's tables,
   types from ty_kind / ty_a / ty_b).
3. MIR: per function a control-flow graph of basic blocks over virtual
   registers, with the primitive operations tl0tv/term.tl names (add, sub,
   mul, mulh, udiv, urem, and, or, xor, shl, shr, sar, rotl, bswap, eq, ult,
   slt), loads and stores of 1 or 8 bytes, calls, and an explicit trap edge
   for every checked operation (the edge's condition is the trap's term:
   the carry of +, the borrow of -, mulh != 0 for *, a zero divisor, a
   count above 63, an index past the length, a u8 above 255, fuel). The
   checker's results become MIR facts: an edge the checker proved dead is
   deleted with a reference to the fact (today sf_pv_final's "proven sums"
   and the elided bounds checks); inlining, constant folding, bounds-check
   hoisting (gen.tl t0_hoist) and the carry fusion (gen.tl 3268-3383) are
   MIR passes. The MIR is the translation-validation boundary.
4. Codegen per backend: instruction selection, register allocation (today
   rc_assign's eight hot locals, then a real allocator), encoding (x86.tl
   or an a64.tl), the image (elf.tl). Backends share nothing but the MIR
   and the trap and calling conventions, which become target records
   (target_zen4.tl is the first).

How the semantics is stated. tl0's meaning of a function is a relation from
its inputs (parameters, memory, the carry state, the call depth) to one
outcome: it returns a value after a sequence of stores, traps, or exits with
a code. tl0tv/src.tl states it executably over terms: run on constants it is
an interpreter, run on symbolic inputs it enumerates paths. Its header lists
the meaning of every construct (+ - * trap when the result does not fit;
/ % on a zero divisor; << >> sar rotl rotr on a count above 63; a[i] when i
is not below the length; a u8 store above 255; the (N + 1)-th start of a
"while ... fuel N" body; && and || short-circuit; a function returns 0 when
it ends without return; adc / sbb carry in and out). A function's contract
is part of its meaning: its @pre, its @span (the region exists, so its end
does not wrap) and, for a function with no attribute, the entry facts tl0c's
inference took from all its callers (tl0c/infer.tl in_param), plus the
bounds the checker keeps for global scalars (@range, u8, inferred: safety.tl
sf_ghi). Code may assume the contract; refinement is checked under it.

A call that breaks a callee's contract where tl0c checks nothing (its
@pre or span lengths when every call proves them, so no entry check is
compiled; what a @trusted caller vouches for) has no meaning: the path
ends as ub, as in the Lean semantics, and obliges nothing. Where some call
does not prove them, tl0c checks the @pre and the span lengths (at most
2^47 bytes) on entry (gen.tl t0_pre_entry, t0_span_entry), and the
semantics traps there too.

The refinement checked for each compiled function: for every input that
satisfies the contract, the machine code traps exactly when the source
traps, exits with the same code when it exits, and otherwise returns the
same value in rax after the same stores (address, value and size, in
order), with the same final carry state, rsp back at its entry value plus 8,
the return address it was given, and rbx, rbp, r8-r10 and r12-r15 at their
entry values. Depth exhaustion is outside it (as stack overflow is outside
CompCert's): the call depth is assumed below 8192 at entry.

## Backends

### Baseline x86-64

Spike A (read of the code and runs under qemu-user): tl0c's own code
generator already emits only x86-64 v1 instructions. A linear disassembly
of seed/tlc's text has mov, cmp, add, call, jmp, sub, jcc, push, pop, movzx,
test, movabs, setcc, ret, syscall, inc, dec, shl, mul, shr, lea, and, or,
xor, imul, div, sbb, adc, not and ud2, and nothing else; target_zen4.tl's
vector forms are cost data only. Every runtime code generator that uses an
extension tests cpuid (and xgetbv for AVX-512) and falls back to plain code:

| generator | extensions | fallback today |
|---|---|---|
| crypto/x86_jit.tl SHA-256 | SHA-NI, SSSE3, SSE4.1 | xj_sha256_build, plain x86-64 |
| crypto/x86_jit.tl keccak, keccak256_many | AVX-512 F/BW/VL, BMI2 | plain xj_keccak_build; the 8-way path is lost |
| crypto/secp256k1_jit.tl field ops | BMI2, ADX | mul / adc product scanning |
| crypto/secp256k1_jit.tl 8-lane engine | AVX-512 IFMA | scalar |
| crypto/bn254_jit.tl | BMI2, ADX | the tl0 engine (crypto/bn254.tl) |
| crypto/bls12381_jit.tl | BMI2, ADX | the tl0 ct_ bodies |
| node/pc_p384_jit.tl | BMI2, ADX | the tl0 bodies |
| crypto/chacha_jit.tl ChaCha20 | AVX-512F | tl0 rounds (Poly1305 is plain and always generated) |

Under qemu-x86_64 -cpu qemu64 (which does fault a mulx), seed/tlc compiles
byte for byte as natively, and crypto_keccak (1398/1398), crypto_sha256
(622/622, SHA-NI stage skipped), crypto_secp256k1 (43218/43218),
chacha20poly1305 (RFC 8439, Wycheproof and the 4404-seal cross-check) and
crypto_bls (1241/1241) pass. crypto_bn254 fails only because its JIT diff
stage counts "0/0 vectors" as a failure when bnj_init returns 0; its 160
vectors pass. So the flag is about speed and testing, not correctness:

- one capability function, xj_isa(): 0 v1, 1 +SSSE3/SSE4.1/SHA, 2
  +BMI2/ADX, 3 +AVX-512 F/BW/VL, 4 +IFMA; min(cpuid, XJ_ISA_CAP), where the
  cap is a const from a linked file (crypto/isa_v1.tl or isa_auto.tl, since
  tl0 has no -D), with a TL_ISA environment override for tests;
- the seven probes (x86_jit.tl xjn_have and xjk_have, secp256k1_jit.tl
  kj_have_adx and kv_have, bls12381_jit.tl, bn254_jit.tl and pc_p384_jit.tl's
  cpuid-7 readers) read it, replacing the scattered knobs;
- new code for speed on v1: a mul / adc CIOS generator for bn254, bls12381
  and p384 (secp256k1_jit's kj_gen_mul is the template), optionally SSE2
  ChaCha20 and a plain 8-way keccak loop; the bn254 test prints "skipped";
- CI runs the crypto suites at level 0 under qemu64.

### arm64

Spike B measured what is x86-specific: x86.tl 848 lines, x86dec.tl 824,
gen.tl's emitting functions 4,654 lines (632 lines call asm_ forms, about
335 raw opcode bytes, 10 peepholes that read asm_code back), gens.tl about
560, cost.tl about 400 (decoding and pricing), target_zen4.tl 313,
crypto/ctx86.tl 429, crypto/jit_bound.tl 812, elf.tl about 15. A working
arm64 node with every JIT off (each has a tl0 fallback) is about 9,000 to
10,000 new lines of backend and tooling, about 1,200 changed lines of
runtime and syscall code, and re-baselining the 199 @insns and 189 @cost
annotations (they count x86 instructions); JIT parity is another 13,000.
The risks, in order:

1. Memory ordering: tl0 has no ordered loads or stores, and at least ten
   cross-process rings, seqlocks and logs say they rely on x86's total store
   order (net/bstore.tl, node/rpc_memo.tl, store/uring.tl, store/v2_merge.tl,
   store/v2_wal.tl, xe/xe_aix.tl, xe/xe_pool.tl, ...). arm64 needs
   load-acquire / store-release intrinsics (ldar / stlr; plain mov on x86)
   and an audit of every one before anything runs there.
2. The carry: adc / sbb / carry() keep the carry in r11 and gen.tl fuses
   compares into sbb / adc rax, 0 with cmc; arm64's C flag after subs is the
   opposite of a borrow.
3. gen.tl's memory-operand forms ([base + index * 2^s + disp32] and ALU on
   memory; gen.tl 1131-1854): arm64 has no load-op-store, its index scale
   must match the access size and add immediates have 12 bits.
4. @insns / @cost and ctx86 (the constant-time check reads x86).
5. 982 syscall6 sites with x86 numbers; 154 use calls arm64's table lacks
   (open, fork, dup2, poll, epoll_wait, unlink, rename, stat, alarm).
6. A second seed fixed point, cross-built from the x86 seed.

The phased compiler is what makes this tractable: the MIR is shared, a64.tl
and gen_a64.tl implement instruction selection and encoding for it, and tl0tv
gets a second machine semantics (tl0tv/mach.tl's shape over A64: Kraken's and
Janus's AArch64 models cover the integer subset, below). Before that, two
refactors pay off on x86 too: named SYS_* consts per architecture with
wrappers for the nine missing calls, and the ordering intrinsics.

## Translation validation (tl0tv)

### What it checks

For each function, tl0tv enumerates the paths of its tl0 source
(tl0tv/src.tl) and of the machine code tl0c emitted for it (tl0tv/mach.tl).
Both run over the same hash-consed 64-bit terms (tl0tv/term.tl), so a value
both sides compute the same way is one term and needs no solver. A path is
a path condition (the decisions taken at forks over boolean terms) and an
outcome. Paths are enumerated depth first by re-running a side with a
prefix of decisions fixed (tv0's method); once a side has 48 paths, a fork
whose other direction the path condition rules out takes no decision. Then
each source path is one query: under the contract and its condition, can
some machine path (one whose condition does not contradict it outright)
hold too and end differently? The disjunction over the machine paths goes
to the solver at once. A query the rewrites reduce to false needs nothing
more; otherwise it is bit-blasted (tl0tv/blast.tl) and decided by a SAT
solver (tl0tv/sat.tl) whose "unsatisfiable" is checked before tl0tv believes
it. A satisfiable query is a counterexample: tl0tv prints the parameters, both
outcomes, and runs both sides once more on those inputs with concrete
memory to say whether it is confirmed (a model of the abstract memory can
be unrealisable, for two loads that overlap).

The machine side is the bytes tl0c emitted, decoded by the shared x86
decoder (x86dec.tl xd_dec, the one tl0c's @insns budgets and jit_bound
use: length, opcode and map, ModRM operands, branch targets), not gen.tl's
intentions, so a wrong encoding in x86.tl is caught. tl0tv reads only what
the decoder's block does not keep, from the bytes it already measured: the
REX byte's W and B bits and an immediate (the instruction's last bytes).
x86dec.tl is unchanged; recording W and the immediate in its block (two
words past XD_W_USER) would remove those two reads, at the price of a seed
rebuild, and is left to lane 1. tl0tv links tl0c and runs its passes in
process (crypto/ctx86.tl's way), so it reads the code, the function
addresses, the trap's address and the layout of globals from the compiler
that built the program, with no ELF parsing. It is a tool of its own: tlc
does not link it, scripts/tl0tv.sh builds and runs it, and scripts/test.sh
runs that as GROUP=tl0tv.

Memory is a function of a version (how many stores happened) and an
address: a load is the term LD(version, address), and two loads of the same
size and version are equal when their addresses are (Ackermann
constraints). Since both sides must make the same stores in the same order,
the versions line up; treating memory this way only adds behaviours, so a
proof stays a proof. The machine's frame is exact (slots at constant
offsets from the entry stack pointer), so spills, pushes and the stack
arguments past the third are followed precisely. Calls are followed into
the callee's code on the machine side and the callee's body on the source
side, so a function is checked together with everything it calls (eight
calls deep at most).

Effects the kernel sees are records among the stores, compared in order
with them (tl0tv/path.tl tvp_event): a syscall's number and arguments,
then a new memory version (the kernel may write memory). The machine's
syscall (exit aside) is one, rax its answer and rcx and r11 unknown after
it; the source's write(fd, buf, off, len) traps as Lean's does (off + len
carrying or past buf) and is the effect (1, fd, buf + off, len), its answer
len (Lean's write takes every byte); syscall6 is its effect, its answer an
input of its own. The bytes a write sends are memory, the same on both
sides when the records before it agree, which is why a run that traps or
exits is compared up to its last effect. arena_alloc is Lean's arenaAlloc
over the state tl0c's runtime keeps (the next free byte at rt_vars, the end
after it): the first allocation maps the arena, an mmap of fresh zeroed
memory (private, anonymous) and a madvise as effects, an error trapping;
a size whose rounding carries, or an allocation past the end, traps. A path
that went out of scope while no input takes it (its condition unsatisfiable,
a checked proof) is dropped: a loop on a branch no input takes reaches a
budget with no new fork to prune.

### Solver and trusted base

The solver is in-repo and in tl0. An AIG with structural hashing, Tseitin
over the cone of the query, and a CDCL search (two watched literals, 1-UIP
learning, VSIDS on a heap, phase saving, restarts) find a model or derive
the empty clause. The search is not trusted: it logs every learned clause,
and an independent checker (counter-based unit propagation over occurrence
lists, separate code) re-derives each by reverse unit propagation from the
Tseitin clauses and the earlier lemmas, then the empty clause; only then is
the answer "unsatisfiable". A planted corrupt lemma makes the check fail
(tests/tl0tv/sat.tl). An external solver (CaDiCaL, kissat with LRAT)
can replace the search later without growing the trusted base, if the
checker reads LRAT; prover.tl's Fourier-Motzkin is not used (it is linear
and has no bitvectors).

What a "validated" rests on:

- tl0tv/src.tl, the statement of tl0's semantics (1,200 lines), and the
  tokens, consts, types and global layout of tl0c's own lex.tl / parse.tl,
  which tl0tv shares with the compiler (a lexer bug would hit both);
- tl0tv/mach.tl, the semantics of the x86-64 subset it accepts (anything
  else is out of scope, never guessed), and x86dec.tl, the shared decoder
  it reads instructions with;
- tl0tv/term.tl's rewrites (each an identity of 64-bit arithmetic, listed at
  tvt_mk2) and its bounds analysis;
- tl0tv/blast.tl's bit-blaster and the Tseitin encoding;
- the RUP checker in tl0tv/sat.tl (the CDCL search is untrusted);
- the contract facts tl0c's checker supplies (inferred entry intervals,
  global bounds), which the checker proves elsewhere; tl0tv does not yet
  re-prove them at call sites;
- assumptions: the call depth below 8192 at entry; a pointer argument never
  points into the callee's frame (tl0 locals have no address); r11 holds 0
  or 1 in a program that uses carry intrinsics; the machine makes no load
  the source does not make (tl0tv does not compare loads; tl0tv super does);
- tl0c, which compiles tl0tv, and the processor.

The negative control: "tl0tv NAME= mutate" (step 3 of scripts/tl0tv.sh) negates each
conditional jump but the depth guard and turns each add into a sub, up to
four of each in each validated function, and checks again; every mutant
must come out a counterexample. The effects it ran get theirs too
(tl0tv/main.tl tl0tv_eff_mutants): a write dropped, made another syscall,
given its offset as its length, two writes' arguments exchanged
(tests/tl0tv/effects.tl, a control not counted as validated); the arena's
mapping not anonymous (not zeroed) or read-only, mmap and madvise swapped,
its size rounded wrong, its bound's jump negated, its next free byte not
stored.

### How it scales

Per function, cost is paths times pairs times queries. Straight-line code
with trap checks is linear (each trap path ends at once); a loop with a
constant count unrolls; a symbolic loop bound or a dense if-chain
multiplies paths, which the fork pruning bounds when the path condition
decides the branch. Past 2,048 paths a side, 20,000 pairs or 4,000 solver
calls a function is out of scope rather than slow. scripts/tl0tv.sh checks
each function in its own process under a time limit, so a program's run is
parallel and one hard function costs only its limit. What makes the next
order of magnitude:

- per-block validation with hints from codegen (CompCert's register
  allocation validator): with the MIR, tl0c says which slot or register
  holds each virtual register at each block boundary, and tl0tv proves each
  block's code against the MIR block under that relation, so loops need no
  unrolling and pairs disappear;
- compositional calls: a validated callee is summarised by its source
  semantics, so a caller's check does not re-run its callees' code;
- caching by content: tl0c's output depends only on its input, so a
  function's result is keyed by the hash of its code bytes and of the
  source functions it reaches.

## Agreement with the Lean semantics

lean/Tl0/Semantics.lean (branch hillclimb/lean) is an operational
semantics of tl0 in Lean 4, gas-indexed, differentially fuzzed against
tl0c's executables. tl0tv/src.tl states the same semantics over terms. The
two name the same objects the same way, so a tl0tv result reads as a
statement about the Lean one:

| Lean (Tl0) | tl0tv | notes |
|---|---|---|
| R.ok v s, Flow.ret v | outcome ok (TVP_RET) with the return value term | a function that ends without return gives 0 in both |
| Halt.trap k, k in Trap (add, sub, mul, div, shift, bounds, u8, fuel, depth, carryIn, arena, write) | outcome trap, kind k (tvq_chk's kinds are numbered in that order; 13 is a callee's @pre checked on entry) | tl0c compiles every kind to one ud2, so the refinement relates any source trap to the machine's trap; the kind is reported |
| Halt.exit code | outcome exit (TVP_EXIT) with the code | the machine side is syscall 60 with rdi |
| Halt.ub | the contract's complement: inputs outside @pre, @span, the entry facts and the global bounds are assumed away | the same place both put "the caller's obligation" |
| Halt.gas | tl0tv's budgets (paths, solver calls, steps): out of scope, never validated | |
| Mem = Nat -> BitVec 8, read64 / write64 little-endian | memory: a sequence of stores over versions, LD(version, address) for loads (an abstraction of the byte map: it allows more behaviours, so proofs stay proofs); the concrete re-run of a counterexample uses a byte map (tvp_cm_*) | equal store sequences give equal Mem |
| State.carry | the carry state (tvq_cy; r11 on the machine) | |
| State.depth | r10, assumed below 8192 at entry; Trap.depth is excluded | the one place tl0tv's statement is weaker |
| Event.write fd bytes | not yet: write is out of scope | planned: an event list in the outcome; the machine's syscall 1 becomes write(rdi, Mem.bytes(rsi, rdx)) for a bounded rdx |
| Env.arenaBase a parameter | arena_alloc out of scope | both say programs must not observe arena addresses |

One discrepancy is already known from the Lean side's fuzzing: tl0c's
inliner leaves calldepth() reading the caller's r10, so in an inlined body
it is one inline level short of the non-inlined meaning. tl0tv treats
calldepth() as out of scope; stated against the Lean semantics, a function
that inlines a calldepth() reader would be a counterexample until tl0c or
the semantics changes.

The end state: the refinement obligation is a Lean statement, and tl0tv is
the procedure that produces its proof. For a compiled function f with
contract C_f, for every Tl0 state s and arguments satisfying C_f, run the
function's bytes under Janus from the machine state related to s by the
calling convention (arguments in rax, rcx, rdx or on the stack, Mem the
same bytes, r10 the depth, r11 the carry, the return address on the
stack); then Tl0's callFn on s relates to Janus's final state: ok v s'
to a ret with rax = v, the same Mem, r11 = s'.carry and the callee-saved
registers given back; trap _ to reaching the ud2 at t0_g_trap; exit c to
syscall 60 with rdi = c; the events equal; ub and gas oblige nothing. The
steps there:

1. Now: differential tests between tl0tv/src.tl run on constants and the
   Lean run on the same generated programs (the Lean side's Gen / Diff
   fuzzers), so the two statements of the semantics agree.
2. tl0tv emits a certificate per function: the path partition (the
   decisions of each path on both sides), the term DAG, and for each
   query the bit-blasted formula with its RUP proof (LRAT with hints).
3. A Lean checker replays it: each source path's terms against
   Tl0.Semantics (symbolic evaluation by reflection), each machine path
   against Janus through one step lemma per instruction form tl0tv/mach.tl
   accepts (as Tempo's Lean proofs of compiled code prove them), and each
   query with Lean's verified LRAT checker. The trusted base is then the
   Lean kernel, Tl0.Semantics and Janus, and tl0tv's own code is untrusted.

## An equality-saturation middle end (eggcc)

eggcc (github.com/egraphs-good/eggcc, MIT; cloned to ~/research/eggcc)
compiles Bril through an RVSDG-style term language, "DAG in context",
optimised by equality saturation in egglog and lowered back to a CFG and
LLVM. Its parts:

- the IR: functions as pure terms over tuples, with explicit state edges
  for memory and printing, If / Switch / DoWhile nodes, and contexts
  (InIf, InSwitch, InLoop, InFunc) attached to every term, so a rewrite can
  use what the enclosing branch or loop knows (dag_in_context/src/
  schema.egg);
- the optimiser: about 2,200 lines of egglog rules (peepholes, loop
  invariant code motion, loop unrolling and strength reduction,
  conditional push-in, switch rewrites, memory, interval and type
  analyses) saturated together, so no pass order is chosen;
- extraction: the cheapest program in the e-graph under an op cost model,
  by an ILP solver (CBC) or a faster greedy DAG extractor; effects must
  extract linearly (effsafe.rs);
- correctness: an interpreter run on the tests, and a 240-line Coq file
  proving four lemmas about contexts. The rules themselves are not each
  validated.

For tl0 the fit is close: tl0 has no function values, structured control
flow, loops with a fuel bound, and explicit memory and carry state. An
equality-saturation middle end would be the MIR's optimiser:

- The MIR's pure part (arithmetic, comparisons, addresses, trap
  conditions) as e-graph terms; each checked operation a value and a trap
  condition on the state edge; loads, stores, calls and syscalls threaded
  through it; while ... fuel N as a DoWhile with its counter; the
  checker's facts as contexts, so a rule can say "x < 2^32 here".
- Rules stated once, each checked once by tl0tv: a rule lhs -> rhs over
  pattern variables, with its guard, is a quantifier-free bitvector
  identity, which tl0tv/term.tl and tl0tv/blast.tl prove for all 64-bit values
  (the guard as a hypothesis; eggcc's interval analysis is tl0tv's ub / mb
  bounds). A rule enters the rule base with its proof, never without. Loop
  rules (unrolling, invariant code motion) need induction, so they stay
  ordinary passes whose output tl0tv validates per function.
- Extraction priced by lane 1's model: each node's cost is the issue cost
  (target_zen4.tl tz_cost, costw.tl's weights) of the instructions its
  lowering emits, and a function's @insns / @cost budget bounds the
  extracted program (extraction that cannot meet it is an error, as a
  budget is now). Greedy DAG extraction first (tl0 functions are small);
  ILP only where a budget is tight.
- tl0tv stays end to end: whatever is extracted, the machine code is
  validated against the source, so a wrong rule cannot ship silently, and
  the per-rule proof says which rule it was.

Should the superoptimiser's findings become rules? Yes, after
generalisation, and mostly not as MIR rules. tl0tv super's findings are concrete
windows of machine code: generalise each (registers and constants to
pattern variables, the liveness it relied on to a guard), prove the
general rule with the same validator (Souper does the same step), and file
it by level. Most of today's findings are lowering and register-allocation
artefacts (an argument spilled and reloaded, values routed through rax, a
redundant zero-extension), which a MIR with virtual registers and a real
allocator removes by construction; they belong in the backend's
instruction-selection rules or its peephole table, not the MIR. The few at
the level of the language (a count masked before a shift, constant-folded
x ^ -1) become MIR rules. A rule is kept only when it fires on the std and
word.tl corpus and lowers the extracted cost, to keep the e-graph small.

The recommendation: equality saturation for the MIR's pure fragment, with
a small rule set each proven by tl0tv, built once the MIR exists; loop and
memory transformations as conventional passes validated per function.
egglog is Rust and the build has none, so the e-graph is written in tl0
(tl0tv/term.tl's hash-consed terms are half of it: add union-find, e-class
analyses and rule matching); eggcc is the design reference, not a
dependency.

## Superoptimisation (tl0tv super)

"tl0tv NAME= super" (scripts/tl0tv.sh -s) runs the search on each function it validated. For each
window of one to three instructions inside a basic block, it takes the
window's effect from tl0tv/mach.tl (registers, flags, frame slots, stores,
from fresh symbolic inputs with rbp as the frame pointer) and what the rest
of the block needs (registers read before written, the condition codes it
tests; after a ret only rax and the callee-saved registers, after a call no
flags), and tries the window with one instruction dropped, the window with
one instruction replaced, and the whole window replaced by one instruction
of a small vocabulary (mov, add, sub, and, or, xor, cmp, test, lea, shifts,
movzx, 32- and 64-bit frame loads, frame stores, ALU ops on frame slots)
over the window's registers, constants and frame slots. A candidate counts
when every live register, the live condition codes, rsp, the frame slots
and the stores are the same terms, or random evaluation cannot tell them
apart and a query proves them equal; it may not load anything the window
does not. Candidates are ranked by instructions, then tl0c's own machine
description (target_zen4.tl tz_cost per x86dec class, hundredths of a
cycle), then bytes. It reports; it changes no code. Its results feed the
MIR passes and gen.tl's peepholes, not a rewrite of the output.

## Adoption order

1. src-tl/std/ (std::u256, bytes, bitset, span, ring, fixed_vec, table,
   sort, hex, fmt): small leaves with written contracts; validate every
   function on every change (scripts/tl0tv.sh std_ src-tl/rt.tl src-tl/sys.tl
   src-tl/lib/mem.tl src-tl/std/*.tl ...) and gate CI on "0
   counterexamples" (an unknown or out-of-scope count can only fall).
2. exec/word.tl's u256 leaves (the EVM words), then the rest of word.tl as
   loops get block-level validation.
3. The crypto field and limb kernels written in tl0 (x25519's limb
   kernels, secp256k1 and bls12381 tl0 bodies, the JIT fallbacks), whose
   reference vectors already exist; then the JIT generators themselves,
   whose output tl0tv/mach.tl can read as it reads tl0c's (with the vector
   forms added).
4. Node leaves on the hot paths that carry @insns budgets.
5. The checker's facts at call sites (so tl0tv's contract stops trusting
   them), then compositional summaries for callers; tl0tv's statement
   against the Lean semantics (below) with certificates a Lean checker
   replays.
6. With the MIR: validation per pass (source to MIR, MIR to machine),
   codegen hints, an equality-saturation optimiser whose rules tl0tv proves
   once each, and a second backend checked by the same tl0tv with an
   arm64 semantics.
7. A proof tier for the stdlib and crypto kernels where the full functional
   specification matters, as Tempo's Lean proofs of compiled u256 and
   TIP-20 kernels do (below).

## Prior art and what we reuse

- tv0 (src-tl/tv0.tl, scripts/tv0.sh): translation validation of gen0's
  tl-ledger modules (source to tl0 text). tl0tv takes its method (paths by
  re-execution with a decision prefix, hash-consed terms, union of both
  sides on one path) one level down, to machine code.
- crypto/ctx86.tl: runs tl0c's passes in process and inspects the emitted
  code per function; tl0tv is built the same way. x86dec.tl (cost.tl's
  decoder) decodes for tl0tv/mach.tl and gives the search its instruction
  classes; tv0's harness conventions (a line per unit, ok / FAIL, the
  planted-bug refutations, exit 1 on any FAIL) are scripts/tl0tv.sh's.
- Kraken (github.com/AeneasVerif/kraken, MIT, Lean 4; Lean FRO, Google,
  INRIA): a framework for verifying assembly programs, hand-written or
  disassembled, for x86-64 and AArch64 (RISC-V planned). It is not a
  compiler. It works on assembly text, one level above bytes: no encodings,
  sizes or addresses, and no binary decoder (an AT&T parser elaborates into
  Lean); semantics are a monadic effects tree (Kraken/X64/Semantics.lean,
  1,160 lines) with "undefined" as explicit nondeterminism for undefined
  flags; proofs are interactive Lean with grind/simp automation,
  separation logic, weakest preconditions and SysV / Win64 / AArch64
  calling-convention specs, and no SMT or bv_decide. Its models are
  validated by running .S files natively and by differential fuzzing.
  What we reuse: not its code (Lean, text level, cannot see an encoding
  bug); its design points (undefined flags as nondeterminism, positions
  independent of layout, calling-convention specs), and its x86 and AArch64
  semantics as a second reference to test tl0tv/mach.tl against, through an
  AT&T printer for tl0tv's decoded instructions.
- lean/Tl0/Semantics.lean (hillclimb/lean): the Lean statement of tl0's
  semantics that tl0tv's is aligned with (above).
- eggcc: the model for the MIR's optimiser (above).
- Tempo's Lean proofs of compiled machine code (u256 arithmetic as ruint
  compiles it: and, or, xor, shl, shr, wrapping and checked add, sub, mul;
  and a TIP-20 transfer kernel of 58 instructions with conservation and
  frame theorems): each proves that the exact bytes of a function, bound to
  the proof by a pinned ELF extraction, meet a functional contract under
  Janus (github.com/Giulio2002/Janus, MIT), a byte-level amd64 and arm64
  decoder and executor in Lean validated against hardware (6.5 M single
  steps on x86) and against Sail and ACL2. The proofs are hand symbolic
  simulation with per-instruction step lemmas and omega: about a day of
  work and minutes of CI per function, no SAT. What we reuse: Janus as the
  reference that tl0tv/mach.tl's semantics is differentially tested against
  (it covers every instruction tl0c emits); the contract template
  (whole-state precondition, exact frame, the return address, a
  nonvacuity witness), which tl0tv's refinement statement follows; the
  fail-closed binding of bytes to proofs and the negative controls (tl0tv's
  mutate mode is the same idea); and the u256 limb lemmas for a proof tier
  of std::u256. Per-function translation validation cannot be done their
  way: it needs a decision procedure, which is what tl0tv adds.
- Alive2 (refinement of LLVM IR with undef and poison, SMT, bounded
  unrolling), and its AArch64 backend validation (arm-tv, which lifts
  machine code to IR and found about 45 miscompilations): tl0 has no undef
  or poison, so tl0tv's queries are quantifier-free bitvector formulas and
  plain SAT after bit-blasting suffices.
- Souper (synthesis of cheaper LLVM IR by enumeration and CEGIS, checked by
  a solver): tl0tv super is its shape at the machine level, with tl0c's machine
  description as the cost.
- CompCert (simulation proofs per pass; register allocation checked a
  posteriori by a verified validator) and CakeML (a verified backend down
  to x86-64 and arm64 against L3 ISA models): the model for "untrusted pass,
  checked result" (codegen hints above) and for a verified encoder later.
- Lean's bv_decide (verified bit-blasting, an untrusted CaDiCaL, a verified
  LRAT checker) has the same split as tl0tv (blast, untrusted search, checked
  certificate); LNSym shows Lean plus symbolic simulation plus SAT scaling
  to AArch64 crypto kernels.

## Results of the first increment

Run on the shared Hand on main 9113cfd0 (rebased; it checks @span lengths
on entry), with scripts/tl0tv.sh: each function alone, two at a time,
60 s each. The suite (no arguments: the solver's test, every word.tl
function, the planted bugs) took 10 minutes; std, which is not on main
yet, ran from the std work in progress with rt.tl, sys.tl and lib/mem.tl,
its "use" lines dropped.

| program | functions | validated | counterexamples | unknown | out of scope |
|---|---|---|---|---|---|
| exec/word.tl | 81 | 57 | 0 | 0 | 24 |
| src-tl/std (10 modules) | 54 | 32 | 0 | 0 | 22 |

Validated in word.tl: the limb and scratch accessors (w_ld, w_st, w_sg,
w_ss, w_s), w_store4(_s), w_zero, w_copy, w_set64, w_low64, w_fits64,
w_is_zero, w_eq, the comparisons (w_lt, w_gt, w_slt, w_sgt and their _s
forms), w_add(_c)(_s), w_sub(_s), w_neg(_s), w_and, w_or, w_xor, w_not,
w_mul64 (the 32-bit split whose column sums the checker proved cannot
carry: one query, 2,072 conflicts), w_mul (the generated straight-line
256-bit product), w_todig, w_fromdig, w_zerodig, w_nlz32, w_clz64, w_byte,
w_pick, the shifts (w_shl, w_shr_fill, w_shr, w_sar: up to 68 paths a
side), w_signext, w_bswap, w_lowbytes, the big-endian loads and stores
(w_push_be(_s), w_load_be32(_s), w_store_be32(_s), w_from_be(_s),
w_to_be). In std: bitset set / clear / test, all of bytes, fixed_vec, hex
val / digit, all of ring (push_evict: 63 source and 50 machine paths,
111,067 conflicts), span split_at, table hash, and all of u256 (add and sub
through adc / sbb and the carry in r11). Validation and the search together
take 140 s for the 57 word.tl functions on one core.

Out of scope, by reason: 27 at the time limit (Knuth division and every
function over it: w_divcore, w_div, w_mod, w_sdiv, w_smod, w_addmod,
w_mulmod, ...; w_mulp's nested loops; std's sort, span_eq / find8 and
table probes) and 14 at the solver budget (loops whose trip count is data:
w_bitlen, w_exp, w_clz, w_bytelen, bitset_count, span_fill / copy, hex
encode / decode, ...), which block-level validation removes; 4 make
syscalls or allocate (w_init, w_new, fmt_hex, fmt_dec); 1 fills the term
table (sort_u64).

No counterexample stands against tl0c. Those tl0tv found on the way were in
the statement of the semantics, and each changed it:

- A call that breaks a callee's contract where tl0c checks nothing
  (w_from_be passes its caller's n to w_from_be_s's @pre(n <= 32) and
  @span, vouched for by its @trusted reason) is ub, not an obligation;
  where some call does not prove them, tl0c checks them on entry and the
  semantics traps there too.
- tl0c compiles a function under facts its callers give it: f(a, b) =
  a + b, called only with small constants, has no overflow trap, and
  w_sg's address sum relies on w_scr's @range. The contract therefore
  includes the entry facts inference took from the callers and the
  checker's bounds on global scalars; a function is correct in its
  program, not for every input (and tl0tv says so: "entry facts").
- @span(b, n * 8) states a region of n * 8 bytes, so the size does not
  wrap; the attribute's arithmetic is assumed not to overflow.
- A callee's @pre that some call does not prove is checked on entry
  (t0_pre_entry): the semantics traps there too.
- An if / else if chain whose taken branch was not the last left tl0tv's
  evaluator parsing without effects for the rest of the body (w_signext,
  w_push_be): a bug in tl0tv, found by its own counterexample.

The negative control: the suite plants bugs (conditional jumps negated,
adds made subs, up to four of each) in 15 validated word.tl functions and
refutes all 68; a wider run before the rework refuted 120 of 120 in all 39
small validated word.tl functions (111 confirmed by the concrete re-run;
the other 9 models gave overlapping loads values no memory can hold, the
planted bug caught all the same) and 70 of 70 in 25 std functions.

The solver on its own tests (tests/tl0tv/sat.tl): 8,000 random
formulas over at most 12 inputs agree with enumeration; PHP(7,6) is
certified unsatisfiable in 396 conflicts; a 64-bit ripple-carry adder
against a carry-select one in 1,736 conflicts (40-80 ms with the check);
multiplier commutativity is certified to 7 bits (45,343 conflicts) and
out of reach at 16, so tl0tv relies on a product both sides compute the
same way being one term; a corrupted lemma makes the check fail.

What the search found (tl0tv super), all in code tl0tv validated:

| pattern | example | where | saves |
|---|---|---|---|
| a register argument spilled, then reloaded into the register it is still in | mov [rbp-0x10],rax; mov [rbp-0x8],rcx; mov rcx,[rbp-0x8] -> drop the reload | 2- and 3-parameter functions: w_lt, w_slt, w_add(_c), w_sub, w_neg, w_load_be32, w_store_be32, w_ss, std_table_hash | 1 load each call |
| the same, reloaded into another register | mov rcx,[rbp-0x10] -> mov rcx,rax | w_gt, w_sgt, w_mul, w_push_be, w_to_be | a load for a move |
| load or ALU result moved to its local's register | mov rax,[rbp-0xc8]; mov r12,rax -> mov r12,[rbp-0xc8]; add rax,r9; mov r12,rax -> lea r12,[rax+r9] | w_mul | 1 instruction |
| a sum through rax into a register | mov rax,rbx; add rax,1; mov r15,rax -> lea r15,[rbx+1] | w_fromdig (5) | 2 instructions |
| a local loaded then folded | mov rcx,[rbp-0x20]; sub rax,rcx -> sub rax,[rbp-0x20] | w_neg_s, w_sub_s, w_to_be | 1 instruction |
| x & 0xffffffff of a slot | mov rcx,[rbp-0x30]; mov ecx,ecx -> mov ecx,DWORD PTR [rbp-0x30] | w_mul64 (2), w_mul (2) | 1 instruction |
| a setcc result moved | movzx eax,al; mov rbx,rax -> movzx ebx,al | w_neg_s | 1 instruction |
| a count masked before a shift (the hardware masks it) | and rcx,0x3f; shl rax,cl -> shl rax,cl | std_bitset_set / clear | 1 instruction |
| an inlined argument's slot never read | mov rax,[rax]; mov r13,rax; bswap rax; mov r13,rax | w_from_be_s | 1 instruction |
| a local initialised and overwritten before any read | mov ebx,0 | w_mul | 1 instruction |
| a 64-bit constant for an xor | movabs rcx,-1; xor rax,rcx -> xor rax,-1 | w_signext | 1 instruction, 9 bytes |
| a constant loaded then added | mov eax,0x61; add rax,rsi -> lea rax,[rsi+0x61] | std_hex_digit, std_hex_val (2) | 1 instruction |

In all: word.tl 34 findings, 33 instructions, 195 bytes and 8.7 cycles of
issue cost (target_zen4.tl's prices) per pass through each once; std 6
findings, 6 instructions, 38 bytes, 1.6 cycles. Apart from those, 279
single instructions in the validated word.tl code have a shorter encoding
of the same instruction (842 bytes): tl0c gives every frame slot a 32-bit
displacement where 8 bits fit ([rbp-0x58] as 85 a8 ff ff ff, not 45 a8),
and returns 0 with mov eax,0 where flags are dead. The first two rows are
the register allocator's (rc_assign leaves a register argument in its
slot); the rest are gen.tl's lowering through rax, which a MIR with
virtual registers removes by construction.
