# tempolang architecture

## Goal

A Tempo node written entirely in tempolang: one small language per layer of the
node, each built so that Tempo's own invariants are checked by its compiler, and
the compiler itself written in tempolang.

## Principles

1. **Decidable by design.** No unbounded loops or general recursion in the
   checked languages, bounded integers, fixed-size state and explicit effects.
   The properties that matter become compiler checks, not hand proofs.
2. **The spec is the code.** One source gives an interpreter (the executable
   spec, used as the oracle) and native code. A model can't drift from code
   that is compiled from it.
3. **Deterministic by construction.** Time, I/O and randomness go only through
   the runtime, so every run replays from a seed and simulation covers the
   whole program.
4. **Compilation is checked, not trusted.** Generated code is checked against
   its source by translation validation: the native code must agree with the
   interpreter.

## Languages by layer

| Layer | Language | What its compiler checks |
|---|---|---|
| Payment and token state (TIP-20, fee manager) | tl-ledger | totality, no overflow or underflow, invariants such as conservation of supply, atomic reverts, two-state specs |
| EVM execution and gas | tl-exec | every path terminates and is charged gas per the fork's schedule |
| Consensus | tl-proto | safety invariants of the protocol's state machines over bounded instances; handlers never block |
| Storage | tl-store | crash consistency under a fault model, bounded memory |
| Crypto | tl0 today, generated later | functional correctness against reference vectors; constant time, by a lint on `ct_` functions |
| Systems code (the compiler, runtime, drivers) | tl0 | names and types resolve; overflow, bounds, loop fuel and recursion depth trap at run time |

### tl-ledger

A program declares state (scalars and maps), extern inputs, invariants and
operations. Operations have no loops, recursion or calls. The checker rejects
a program unless, for every operation, every aliasing of its address
parameters (`from == to`, `from != to`, ...) and every path:

- each `-` stays >= 0 and each `+` stays <= max_u256, proved from the path's
  requires and the invariants by a small sound prover over the integers that
  rejects when unsure;
- every invariant is preserved, including conservation (`sum(balance) ==
  total_supply`);
- no `require` follows a state write, so reverts are atomic;
- `ensures` and `modifies` clauses hold;
- every invariant holds in the all-zero genesis state.

Errors name the operation, the invariant, the alias case and the path.

The native backend emits x86-64 machine code itself, with no assembler, LLVM or
libc: one straight-line function per operation over pointers to the cells it
touches. u256 arithmetic is carry chains that trap on the overflow the checker
proved impossible.

### tl0

tl0 is the smallest systems subset of tempolang that can express a compiler:
u64 values, u8 storage, fixed arrays and structs, functions, `while ... fuel N`
loops, one bump arena, and intrinsics for Linux syscalls. It compiles straight
to a static x86-64 ELF. What it can't prove statically it checks at run time
and traps: arithmetic overflow, out-of-bounds indexing, exhausted loop fuel and
recursion deeper than a fixed limit.

## Bootstrap

- **stage0** is a Rust compiler for tl0 (`tlc build0`, in `src/tl0/`). It is
  the only part of the toolchain meant to stay outside tempolang until the seed
  replaces it.
- **tlc in tl0** (`src-tl/`) is the tl-ledger compiler: lexer, parser,
  checker, prover, interpreter, x86-64 code generator and ELF writer, built by
  stage0 from the files `src-tl/tlc.files` lists. It provides `check`,
  `gen`, `run` and `dst`; `check` and `gen` are tested against the Rust
  tlc's output.
- stage0's output depends only on the source bytes, so any rebuild is
  comparable byte for byte.
- **Fixed point**: once tlc in tl0 compiles tl0, stage1 (tlc built by stage0)
  builds stage2 from the same sources, and stage1 == stage2. stage1 is then
  committed as the seed (`seed/tlc`), CI checks that it rebuilds itself from
  `src-tl/`, and the Rust tree is deleted.

## Verification

- **Checker**: proof obligations per operation, alias case and path, plus
  mutation canaries: known bugs (a dropped require, a double credit, a check
  after a write, ...) that must each be rejected with the expected error.
- **DST**: a seeded generator draws long random operation sequences with
  aliased addresses and edge values. Each operation runs through the
  interpreter and the native code side by side, and outcomes, every state cell
  and every invariant must agree after each one. A seed replays a run. The DST
  is written in tl0.
- **Native fuzzing**: random programs go through the checker, and for each
  accepted operation the native code must match the interpreter from random
  and extreme states. Checker fuzzing and prover property tests cover the
  checker itself.
- **Oracle**: `oracle/` runs tip20_core.tl and every operation of tip20.tl,
  in the interpreter and as native code, against Tempo's own Rust TIP-20
  precompile, pinned as a cargo dependency. Outcomes, revert reasons and every
  state cell are compared after every operation, across forks.
- **Crypto**: each primitive in `src-tl/crypto/` is checked against reference
  test vectors (`tests/crypto/run.sh`), and its `ct_` functions pass the
  constant-time lint (`ctlint.tl`).

## Next

- tlc in tl0 compiles tl0 itself; reach the fixed point, commit the seed and
  delete the Rust tree.
- tl-ledger for the rest of the payment state (TIP-403, the fee manager).
- tl-exec, tl-proto and tl-store, each with its checker, interpreter and
  native backend.
- The oracle extended to each new language.
