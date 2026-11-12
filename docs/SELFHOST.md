# Self-hosting tlc

Rust only bootstraps tlc. The compiler itself (tl-ledger's lexer, parser,
checker, prover and x86-64 codegen) is to be written in tempolang, in **tl0**:
the smallest systems subset of the language that can express a compiler.
This document specifies tl0 and the stage plan that ends with a Rust tree
holding stage0 alone.

## tl0, the language

tl0 shares tl-ledger's lexical conventions: ASCII identifiers
([A-Za-z_][A-Za-z0-9_]*), decimal numbers with _ separators, // line
comments, the same operator spellings. It adds what a compiler needs and
nothing else.

| Feature | tl0 | Implemented in stage0 today |
|---|---|---|
| Integers | u64 values; u8 as a storage type (arrays, fields); U256 as a library of 4 u64 limbs | u64, u8 storage. U256: src-tl/u256.tl (add, sub, cmp, mul_small_add) |
| Literals | decimal, 0x hex, 'c' and escapes (\n \t \r \0 \\ \' \"), "strings" as byte-array initializers | yes |
| Aggregates | fixed arrays [T; N] (N a constant expression), structs, nested freely | yes, as globals |
| Variables | let locals (u64), global var of any type, const (a constant expression: numbers, earlier consts, + - * / % << >> & | ^ and parentheses, folded at compile time; overflow, division by zero and shifts above 63 are compile errors) | yes |
| Functions | fn f(a: u64, ...) -> u64, recursion | yes, every value is a u64 |
| Control | if / else if / else, while cond fuel N { }, break, continue (back to the condition; each iteration still spends fuel), return | yes |
| Memory | no heap but one bump arena (arena_alloc(bytes) over an mmap'd region) | arena_alloc(bytes) -> addr (zeroed, 8-aligned, 1 GiB MAP_NORESERVE region mapped on first use, traps when exhausted); load64(addr), store64(addr, v), load8(addr), store8(addr, v) (traps above 255), unchecked addresses |
| Wrapping and signed | wadd, wsub, wmul (mod 2^64, no trap), neg(n) = wsub(0, n), sar(a, n) (traps on n > 63), slt(a, b) signed less-than as 0/1 | yes |
| OS | intrinsics read(fd, buf, off, len), write(fd, buf, off, len), exit(code), mmap(len), mprotect(addr, len, prot), call2(f, a, b), argc(), argv(i, buf, off, cap) | all: mmap returns a zeroed private mapping (traps on failure); argv copies argument i into buf[off..] and returns its length, trapping if i >= argc, off + cap > N or the argument is longer than cap; mprotect is syscall 10 and traps on a negative return; call2 calls code address f per SysV with rdi = a, rsi = b and rsp 16-aligned, returning rax (JIT-style generated code) |
| Files | one program from several files: tlc build0 a.tl b.tl ... -o out concatenates them in order (no imports) | yes |

Grammar (src/tl0/parse.rs holds the exact one):

    program := item*
    item    := "const" ident "=" cexpr ";"
             | "struct" ident "{" (ident ":" type ",")* "}"
             | "var" ident ":" type ["=" string] ";"
             | "fn" ident "(" params ")" ["->" type] block
    type    := "u64" | "u8" | "[" type ";" cexpr "]" | ident
    cexpr   := numbers, earlier consts, + - * / % << >> & | ^ and ( ), folded at
               compile time (a lone ident in a length may name a later const)
    stmt    := "let" ident [":" type] "=" expr ";"
             | "if" expr block ["else" (block | if-stmt)]
             | "while" expr "fuel" (number | ident) block
             | "return" [expr] ";" | "break" ";" | "continue" ";"
             | expr ["=" expr] ";"
    expr    := || && (== != < <= > >=) | ^ & (<< >>) (+ -) (* / %), "!", postfix a[i] s.f f(x)

### Totality and checks

tl-ledger's guarantees come from its checker; tl0 keeps the cheap ones as
run-time checks that trap (ud2, SIGILL) instead of continuing wrong:

- + - * trap on u64 overflow or underflow; / and % trap on a zero divisor;
  shifts trap on a count above 63 (shifts themselves are bit operations).
- Every index is bounds-checked against the array's length; a store into a
  u8 traps above 255; read/write check off + len against the buffer.
- Every loop names its fuel: while c fuel N runs its body at most N times,
  then traps. So every loop terminates, and a fuel bound is a reviewable
  claim about the input size (the lexer's is 4 Mi steps for 1 MiB sources).
- Recursion is bounded: a call nested deeper than 10 000 frames traps.

Static checks in stage0 today: names resolve (variables, functions, consts,
fields), call arity, assignability (only u64/u8 places), break and continue inside a loop, constant expressions fold without overflow,
fuel is a constant. Not yet: a type checker distinguishing u8, u64 and
aggregates in expressions; values are untyped u64 words. Planned next: types
on locals and parameters, then compile-time bounds where the index is a
constant.

### Code model (stage0)

A stack machine on rax, SysV-like but private: arguments pushed left to
right, callee frame on rbp, result in rax. Globals live in one RW segment
at 0x1000_0000 (initialized ones first, so the file holds only their bytes);
code and headers in one R+X segment at 0x40_0000. The output is an ET_EXEC
ELF64 with two PT_LOAD headers and no sections, no interpreter, no libc and
no linker: _start calls main and passes its result to exit.

## Stage plan

| Stage | What | Built by |
|---|---|---|
| stage0 | Rust (src/tl0/, tlc build0): tl0 to a static x86-64 ELF | cargo |
| stage1 | src-tl/tlc.tl, the whole tlc in tl0 | stage0 |
| stage2 | the same src-tl/tlc.tl | stage1 |
| fixed point | stage1 and stage2 binaries are byte-identical | |

The ladder, rung by rung:

1. tl0 spec (this file).
2. stage0 emits ELF: tlc build0 FILE.tl -o out.
3. tl0 hello runs (tests/selfhost.rs: hello, stdin byte count, recursion,
   loops, arrays, structs, every trap).
4. Lexer in tl0: src-tl/lexer.tl, the tl-ledger lexer, compiled by stage0;
   tests/selfhost.rs compares its token stream with tempolang::parse::lex on
   examples/*.tl, tests/*.tl, edge cases, its own source (rejected by both)
   and random inputs. **Done.**
5. Parser in tl0: src-tl/parse.tl (built from rt.tl u256.tl lex.tl
   parse.tl), a port of src/parse.rs into a flat AST in fixed tables
   (states, invariants, ops, params, locals, statements linked by next,
   atoms as contiguous runs per condition, expressions with literals in the
   U256 limb pool). Both parsers print the canonical dump of
   tempolang::ast::Program::dump, or "error <kind> <line>" on the first
   error; tests/selfhost_parse.rs requires equal output on examples/*.tl,
   tests/*.tl, all 11 canaries of tests/canaries.rs, 33 edge cases and 300
   token mutants (delete, double, swap) of tip20_core.tl and cover.tl.
   **Done.**
6. Checker in tl0: src-tl/check.tl (built from rt.tl u256.tl lex.tl
   parse.tl num.tl prover.tl check.tl drivers/check.tl), a port of
   src/check.rs over parse.tl's flat AST, num.tl's I512 and prover.tl's
   Fourier-Motzkin prover: genesis, set-partition alias cases, symbolic
   execution with forks, short-circuit condition scoping, overflow and
   underflow obligations, scalar and conservation invariants, every v0
   limit. Both checkers print "diag <kind> <line> <op>|<invariant>|
   <aliasing>|<path>" per diagnostic and "stats <ops> <alias_cases>
   <paths> <obligations>"; tests/selfhost_check.rs requires equal output on
   examples/*.tl, tests/*.tl, every canary and blind spot of
   tests/canaries.rs and canaries_more.rs (shared tables in
   tests/common/canaries.rs) and 400 programs of the checker fuzzer's
   generator (tests/common/fuzzgen.rs; SELFHOST_CHECK_FUZZ=N for more,
   3000 checked). **Done.**
7. x86 codegen in tl0: src-tl/x86.tl (the encoder, Asm) and src-tl/gen.tl
   (Gen, collect_slots, check_effects and compile of src/x86.rs over
   parse.tl's flat AST), with the driver src-tl/drivers/gen.tl that prints
   the code as hex followed by tlc gen's report (op offsets, lengths, cells,
   error table). tests/selfhost_gen.rs requires byte-identical output with
   the tlc gen binary on every program the checker accepts (examples/*.tl,
   tests/*.tl, the canaries that check ok, 2000 programs of the fuzz
   generator tests/common/progs.rs, TL_GEN_PROGRAMS and TL_GEN_SEED scale
   and replay it), and with tempolang::x86::compile on the ones it rejects
   and on edge cases, compile's two refusals included. Since the code is
   the same bytes, DST against the interpreter (tests/dst.rs,
   tests/fuzz_native.rs) covers the tl0 generator too. **Done.**
7b. Interpreter in tl0: src-tl/interp.tl, a port of src/interp.rs (the
   executable spec) over parse.tl's flat AST: state as an open-addressing
   hash table in the arena keyed by (variable, k0, k1), a journal rolled
   back on revert or fault, checked U256 arithmetic on u256.tl's pool, and
   check_invariants over num.tl's I512. src-tl/drivers/interp.tl (built
   from rt.tl u256.tl num.tl lex.tl parse.tl interp.tl drivers/interp.tl)
   reads a program, a 0 byte and commands on stdin, and holds the DST
   generator itself (g SEED N: SplitMix64, a six-address pool favouring
   three so aliasing is common, edge amounts and existing cells); it prints
   each generated op and its outcome, cell count, order-free state hash and
   first failing invariant. tests/selfhost_interp.rs replays every printed
   op through tempolang::interp and requires identical lines and final
   dumps on examples/tip20_core.tl and tests/cover.tl. **Done.**
8. tl0 in tl0: the tl0 compiler itself (lexer, parser, codegen, ELF writer)
   ported to src-tl/, so src-tl/tlc.tl compiles both languages.
   Started: x86.tl holds every byte pattern stage0's emitter
   (src/tl0/mod.rs) produces as asm_* forms (call rel32, push/pop, cmp,
   imul imm32, setcc, movzx, syscall, disp32 frame slots, the depth guard,
   checked arithmetic, bounds checks, fuel steps), diffed by
   tests/selfhost_x86_stage0.rs against a mirror of Gen and against the
   code segment tlc build0 emits.
9. stage1 == stage2: build stage1 with stage0, stage2 with stage1, compare
   bytes. A mismatch means stage0 and the tl0 codegen disagree on semantics
   or on code shape; the fixed-point test pins both.
10. Rust = stage0 only: after the fixed point, src/ keeps only what builds
    stage1 from source (src/tl0/ and a minimal main), and everything else
    (parse, check, prover, interp, x86, exec) lives in .tl files. The Rust
    interpreter can stay as a test oracle under tests/ until the tl0 one is
    trusted by DST.

11. Test harnesses in tl: dst, native_cover, canaries, fuzz_checker,
    prover_props and the selfhost differential drivers move to src-tl/
    drivers (generators, runners and comparisons in tl0, using argc/argv,
    the arena, mprotect and call2 to run generated code), leaving in Rust
    only stage0 and the shim to Tempo's reference precompile.
12. Rust = 0 lines, seed bootstrap: delete src/tl0 and the Rust tests;
    tlc is rebuilt from a committed seed. tests/selfhost_seed.rs is the CI
    check (to become the seed's own script): seed/tlc build0
    $(cat seed/FILES) -o stage2 must be byte-identical to seed/tlc.
    Today it pins the precondition, that stage0's output depends only on
    the source bytes (not on paths, working directory or where the sources
    live), and stays dormant until seed/tlc exists.

### The seed

Two ways to bootstrap with no Rust:

- (a) A checked-in stage1 ELF (seed/tlc, with its sha256 in seed/SHA256)
  that rebuilds src-tl/ to itself, byte for byte, in CI. The trust root is
  that binary. It stays auditable: anyone can build stage1 with the Rust
  stage0 from git history (the last commit before rung 12) and compare
  bytes, which is diverse double-compiling with an independent compiler.
  tl0 emits static ELF with no libc and no linker, so the seed is one
  self-contained file, a few hundred KiB.
- (b) A hex0-style chain: a hand-auditable seed of a few hundred bytes that
  assembles a minimal tl0 subset, which compiles a larger subset, up to
  full tl0. The trust root is tiny, but it needs a chain of 3 to 5
  intermediate compilers written in ever-smaller tl0 subsets, each kept in
  sync with the language.

Pick (a). It needs nothing beyond the fixed point, its audit path (DDC
against the Rust stage0 in history) is concrete, and tl0's ELF output
already makes the binary small and dependency-free. (b) stays open: it can
be added later as an extra way to produce the same seed/tlc bytes, which
(a)'s CI check would then confirm.

src-tl/ layout: rt.tl (stdin buffer, buffered stdout, put_num), lex.tl
(lex() into a token table), u256.tl (limbs), parse.tl (the parser and the
AST dump), x86.tl (the encoder), elf.tl (the ELF writer), gen.tl (the
code generator), and the drivers: lexer.tl, and drivers/ (parse.tl, gen.tl
and the x86 test drivers), each holding a main. Each program is the runtime plus the pieces it needs,
concatenated by stage0.

What needs to grow in tl0 before rung 8: a type checker and local arrays
(or typed arena slices). Landed (lane selfhost2-lang): the bump arena with
raw load/store, mmap, argc/argv (_start saves the initial rsp in a hidden
word after the globals) and wrapping/signed intrinsics, so x86.tl can
write two's complement directly. Each has a test in tests/selfhost.rs.

## Decisions

- Everything is tempolang: every compiler module, test harness and tool
  (benchmarks, fuzzers, DST, the canary runner, dumps, the oracle's driver,
  generator and comparison) is to live in .tl. Rust exists only as stage0
  and is deleted after the stage1 == stage2 fixed point, replaced by a
  committed bootstrap seed (rung 12, option (a) of The seed), checked by
  tests/selfhost_seed.rs. The only non-tempolang code left is Tempo's
  reference precompile behind a small pipe-protocol shim. New Rust is
  allowed only for differential tests against the existing Rust during the
  port (as tests/selfhost_*.rs are); they go when their Rust module does.
- stage0 emits the runtime routines (arena, mmap, argv) and the rsp save in
  _start only for programs that call arena_alloc, mmap, argc or argv, so
  every other program compiles to the same code as before those
  intrinsics; x86.tl's stage0 forms (tests/selfhost_x86_stage0.rs) and the
  coming fixed point depend on that code shape.
- The checker port keeps the Rust Ctx clone-per-branch semantics by
  giving each path depth (0..=MAX_PATH) its own facts, scalars, entries,
  locals and comparisons in fixed tables; a fork copies depth d to d + 1.
  A rejection is a return value of 1 propagated to check_op, and the
  current line is one global updated where Rust's self.line is, so limit
  diagnostics report the same line.
- Lins live in check.tl's own limb pool (200 words each) with I512 checked
  add and subtract written there; they are copied into prover.tl's table 0
  only to prove. num.tl and prover.tl are used unchanged.
- The checker differential compares kind, line, op, invariant, alias case
  and path, plus stats; message text waits for a renderer (render, the
  Lin printer), like the parser's error messages.
- Each parser-based program has its own main in src-tl/drivers/ (parse.tl,
  check.tl), so parse.tl is a library shared by both.

- tl0 lives in the tlc binary (src/main.rs declares mod tl0), not in the
  library: stage0 is a tool, and keeping it out of lib.rs keeps the
  tl-ledger library unchanged. Tests drive it through tlc build0.
- Fuel is mandatory on every while: totality is checkable syntactically,
  and a runaway loop traps instead of hanging a build.
- Every value is a u64 word in v0; u8 exists only in storage. This keeps the
  stage0 codegen to one register class and makes the later tl0-in-tl0 port
  small.
- The tl0 lexer prints tokens as text (tag start end line), so a
  differential test needs no shared binary format.
- tl0 has no imports: stage0 concatenates the files it is given, so the
  shared runtime and lexer are written once (src-tl/rt.tl, lex.tl) and
  each program lists its pieces. Imports can come with tl0-in-tl0.
- Rung 5 needed no tl0 growth: stdin, globals and fixed tables carry the
  whole parser, so argc/argv, the arena and the type checker wait for the
  checker port (rung 6), where the alias enumeration first needs scratch
  memory that grows with the program.
- The parse differential compares errors by kind and line, not message
  text: messages embed formatted names and are diagnostics for people,
  while kind and line pin which check fired where. Messages are a later
  rung's concern, with the checker's diagnostics.
- The tl0 parser's tables are fixed (4096 ops and invariants, 65536
  statements, atoms and expressions, src/parse.rs's MAX_STATES,
  MAX_PARAMS and MAX_LOCALS); past them it reports a limit error where the
  Rust parser, which has no table bounds, would go on. No real program is
  near them.
- parse.tl has no main: drivers/parse.tl holds the parse-and-dump main, so
  interp.tl (and later the checker) include the parser unchanged.
- The interpreter's DST generator lives in tl0 (drivers/interp.tl), not
  in the Rust test: the test only replays what the tl0 program printed
  through the Rust oracle, which goes when the oracle does.
- trim_end in the tl0 parser trims ASCII whitespace only; Rust's trims
  Unicode whitespace too, which differs only for a statement or invariant
  head ending in a comment that ends in non-ASCII whitespace.
- parse.tl holds no main: its driver is drivers/parse.tl, so gen.tl's
  build (rt.tl u256.tl lex.tl parse.tl x86.tl gen.tl drivers/gen.tl) reuses
  the parser unchanged. Every program is library files plus one driver.
- The tl0 code generator compiles whatever parses, without a checker
  (rung 6 is not done): the differential runs it on rejected programs too,
  against tempolang::x86::compile, which widens it from the ~6% of random
  programs the checker accepts to all of them. tlc gen itself still refuses
  rejected programs, so the checked ones are diffed against the binary.
- gen.tl packs an operand (frame cell, argument, cell or immediate) and a
  slot (scalar, or map entry with its keys) into one u64 each, so they
  compare with == and pass as plain tl0 values; an immediate is its
  expression id, whose limbs parse.tl already keeps in the u256 pool.
