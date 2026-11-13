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
- `ensures` and `modifies` clauses hold (in the deleted Rust checker only;
  check.tl does not have them yet);
- every invariant holds in the all-zero genesis state.

Errors name the operation, the invariant, the alias case and the path.
What tl-ledger expresses beyond scalars, maps and linear arithmetic:

- Value types: u256, u128 (bounded on every write), bool, and opaque
  address and bytes32 values in scalars and maps (map2 values too), compared
  only with `==`/`!=` against values of their type or 0. Externs may also
  hold u64, and a u64 extern keys a u64 map with no fit proof.
- Map keys: parameters, constants, scalar cells, and map cells up to three
  levels deep (`seen[ring[ptr]]`, `slot[index_of[a]]`). A key is read at its
  pre-state value, and a u256 cell keying a u64 map carries a proof that it
  fits.
- Arithmetic: `+`, `-`, and `*`/`/` by constants (floor). A quotient gets
  floor facts, so a rounding direction can be proved.
- Invariants: linear facts over scalars and `sum(m)`, conservation, and keyed
  invariants `invariant N[t: address]: ...` over `m[t]` and `sum(m[t])`,
  which state per-entry bounds and per-token conservation.
- Guards: `guard g: cond before states;` must hold on every path that writes
  those states, discharged by the path's facts, including `!=` on opaque
  values. A path whose opaque facts contradict each other is dead.
- Bounds: 32 states, 12 parameters (u256, u128, u64, address, bytes32), 16
  key terms per operation; the prover works with up to 64 symbolic values and
  256 facts per path.

With lang3:

- Checked `var * var` and `var / var`: the product must be proved not to
  overflow and the divisor nonzero; constants past 2^64 may be Mul/Div
  operands; a rejection prints a counterexample.
- `cost N` on an operation bounds the storage reads and writes of its
  worst path (`tlc cost` prints each op's count).
- Zones: states and parameters may be labeled `secret(Z)`, and an op marked
  `zone(Z)` or `declassifier(Z)`. `src-tl/flow.tl` checks information
  flow over the lattice public <= secret(Z): an op reads only its own zone's
  secrets; no secret value, map key or branch condition reaches a public
  write; an op that can revert on a secret condition writes nothing public;
  and only a declassifier lowers a label, with `declassify(...)`. Programs
  without labels check as before.

Tests for these are `scripts/lang2-test.sh` (`tests/lang2/` against
`tests/golden-tl/lang2/`), run by `scripts/test.sh`.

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

A program is several files concatenated in order (no imports), each followed
by the separator byte 0x1c; `priv` before an item (fn, var, const, struct)
keeps its name private to its file. Intrinsic names (the syscalls, the arena,
`mulhi`, `adc`, `sbb`, `carry`, `rotl`, `rotr`, `not`, ...) are
reserved. An argument naming a global array or struct passes its address.
tl0c keeps each function's nine hottest locals in registers (rbx, r12-r15,
r8-r11), weighted by loop depth, and the adc/sbb carry in r11.

#### tl0 safety: past bug classes as compile errors

Attributes on a function turn on checks that run after the program compiles
(`src-tl/tl0c/safety.tl`; `tlc check0` reports costs, trap sites and
allocation), so a program without them compiles as before:

- `@run` (a run-phase entry: nothing it reaches allocates) and `@init`;
- `@bound(N)`: worst-case steps, callees included, at most N (loops count
  by fuel or a proven iteration bound);
- `@total`: every trap site in it is proven unreachable and it calls only
  `@total` functions; `@consensus` is `@run` and `@total`;
- `@must`: its result is never dropped, overwritten unread or shadowed;
- `@rec(N)`: recursion whose first parameter drops at every call, depth at
  most N, with a cost bound through it;
- `@pre(...)`: preconditions assumed in the body and proven at each call;
  `@range(N)` on a var: every store is proven to keep it at most N;
- `@trusted`: audited primitives (`src-tl/lib/mem.tl`'s typed arena
  accessors) that `@total` code may call.

u256.tl's limb functions carry `@total`/`@bound` contracts.

## Bootstrap

- **tlc** (`src-tl/`, the files `src-tl/tlc.files` lists) is the whole
  toolchain in tl0: the tl-ledger lexer, parser, checker, prover,
  interpreter, x86-64 code generator and ELF writer, plus tl0's own compiler
  (`src-tl/tl0c/`). It provides `check`, `gen`, `run`, `dst` and
  `build0` (tl0 source on stdin, a static ELF on stdout).
- **The seed** (`seed/tlc`, pinned by `seed/SHA256`) is tlc built by
  itself. `scripts/bootstrap.sh` checks seed == stage1 == stage2: the seed
  compiles `seed/FILES` to stage1, which compiles them to stage2, byte for
  byte. tl0c's output depends only on the source bytes. After a change to
  `src-tl/`, `scripts/bootstrap.sh --update` rebuilds until a fixed point
  and the new seed is committed with the change.
- There is no Rust in the build. The Rust stage0 and the Rust tlc are in git
  history only: the seed's ancestry starts from a tl0c that the Rust stage0
  built, and was checked byte-identical with it before Rust was deleted
  (diverse double-compiling remains possible from that commit).
- **Tests** are `scripts/test.sh`: every src-tl program built by the seed;
  goldens frozen from the deleted Rust differentials
  (`tests/golden/<driver>.tar.gz`, `scripts/golden.sh`); tl0 programs with
  `// expect:` headers (`tests/tl0/`); the tl test drivers in
  `src-tl/tests/` with their goldens in `tests/golden-tl/`; DST mutants;
  translation validation; and the bootstrap. The one Rust crate left is
  `oracle/`, a thin shim around Tempo's own Rust precompiles.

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
- **Consensus**: `src-tl/consensus/` holds a Simplex voter (`simplex.tl`),
  the commonware Vote/Certificate wire codec (`codec.tl`) and BLS
  verification of votes and certificates (`verify.tl`). `simplex_dst` runs
  the voter under DST with a byzantine node and differentially against
  `proto/simplex.tl`; `simplex_codec` decodes, checks and re-encodes golden
  bytes printed by commonware (`consensus/fixtures/`). The passive observer
  (`drivers/simplex_observe.tl`) replays a capture of channel 0 (votes) and 1
  (certificates) payloads as `0 <hex>` / `1 <hex>` lines, plus `I <identity>`
  and `P <i> <share pk>`, and prints finalized digests in order. Watching a
  live network also needs the commonware stream handshake and framed
  transport, and a peer slot in the validators' tracked set.

## Next

- Two-state specs (`ensures`, `modifies`) in check.tl.
- tl-ledger for the rest of the payment state (TIP-403, the fee manager).
- tl-exec, tl-proto and tl-store, each with its checker, interpreter and
  native backend.
- The oracle extended to each new language.
