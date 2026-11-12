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
| Aggregates | fixed arrays [T; N] (N a number or const), structs, nested freely | yes, as globals |
| Variables | let locals (u64), global var of any type, const | yes |
| Functions | fn f(a: u64, ...) -> u64, recursion | yes, every value is a u64 |
| Control | if / else if / else, while cond fuel N { }, break, return | yes |
| Memory | no heap but one bump arena (arena_alloc(bytes) over an mmap'd region) | not yet: globals only |
| OS | intrinsics read(fd, buf, off, len), write(fd, buf, off, len), exit(code), mmap | read, write, exit |
| Files | one program from several files: tlc build0 a.tl b.tl ... -o out concatenates them in order (no imports) | yes |

Grammar (src/tl0/parse.rs holds the exact one):

    program := item*
    item    := "const" ident "=" number ";"
             | "struct" ident "{" (ident ":" type ",")* "}"
             | "var" ident ":" type ["=" string] ";"
             | "fn" ident "(" params ")" ["->" type] block
    type    := "u64" | "u8" | "[" type ";" (number | ident) "]" | ident
    stmt    := "let" ident [":" type] "=" expr ";"
             | "if" expr block ["else" (block | if-stmt)]
             | "while" expr "fuel" (number | ident) block
             | "return" [expr] ";" | "break" ";"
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
fields), call arity, assignability (only u64/u8 places), break inside a loop,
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
6. Checker in tl0: U256 limb arithmetic as a tl0 library (started:
   src-tl/u256.tl, tested against tempolang::num on 2000 random pairs), the prover's
   interval reasoning, the alias-case enumeration. Differential test: the
   diagnostics of every canary.
7. x86 codegen in tl0: port src/x86.rs. Differential test: byte-identical
   code with tlc gen on every example, and DST against the interpreter.
   Groundwork (branch lane/tl0-x86 at 2f3999d, built on this lane's rung
   5): src-tl/x86.tl, the Asm layer with all 16 instruction forms
   byte-identical to src/x86.rs on random sequences, and src-tl/elf.tl,
   byte-identical to stage0's ELF writer, together emitting a runnable
   executable that adds u256 values. Neither needed tl0 growth; tl0 has no
   negative values, so x86.tl carries i32 displacements and immediates as
   u64 in 0..2^32 holding two's complement. Next: src/x86.rs's Gen (the
   per-op code generator over the flat AST) as src-tl/gen.tl, lane tl0-gen.
8. tl0 in tl0: the tl0 compiler itself (lexer, parser, codegen, ELF writer)
   ported to src-tl/, so src-tl/tlc.tl compiles both languages.
9. stage1 == stage2: build stage1 with stage0, stage2 with stage1, compare
   bytes. A mismatch means stage0 and the tl0 codegen disagree on semantics
   or on code shape; the fixed-point test pins both.
10. Rust = stage0 only: after the fixed point, src/ keeps only what builds
    stage1 from source (src/tl0/ and a minimal main), and everything else
    (parse, check, prover, interp, x86, exec) lives in .tl files. The Rust
    interpreter can stay as a test oracle under tests/ until the tl0 one is
    trusted by DST.

src-tl/ layout: rt.tl (stdin buffer, buffered stdout, put_num), lex.tl
(lex() into a token table), u256.tl (limbs), and one driver per program
(lexer.tl, parse.tl). Each program is the runtime plus the pieces it needs,
concatenated by stage0.

What needs to grow in tl0 before rung 8: the bump arena and mmap intrinsic,
a type checker, local arrays (or arena slices), and command-line arguments
(argc/argv from the initial stack) so the compiler reads a path rather than
stdin. Each lands with a test in tests/selfhost.rs.

## Decisions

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
- trim_end in the tl0 parser trims ASCII whitespace only; Rust's trims
  Unicode whitespace too, which differs only for a statement or invariant
  head ending in a comment that ends in non-ASCII whitespace.
