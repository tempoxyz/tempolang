# tempolang v0: tl-ledger

tempolang aims to shrink the room for bugs in the Tempo node
([Hellerstein, "No Room for Bugs"](https://jhellerstein.github.io/blog/no-room-for-bugs/)):
small languages where Tempo's invariants are compiler checks, the spec runs, and
generated code is checked against it. See [docs/DESIGN.md](docs/DESIGN.md).

v0 is the smallest real slice: **tl-ledger**, a language for ledger state
transitions, with TIP-20's core as its first program
([examples/tip20_core.tl](examples/tip20_core.tl), mirroring zempo's
src/tempo/precompiles/tip20.zig). Std-only Rust, no dependencies. (The Zig
original is still in src/*.zig and tests/*.zig as the reference; the Rust port
replaces it.)

## What v0 proves

The compiler (`tlc`) rejects a program unless, for every operation, every alias
case of its address parameters (every set partition: `from == to`,
`from != to`, ...) and every path:

- **no overflow or underflow**: each `-` is implied >= 0 and each `+` <= max_u256
  by the path's requires, the invariants on the pre-state, and the bounds that
  `sum(m) == s` gives (distinct entries of `m` add up to at most `s`). Proofs use
  a small sound Fourier-Motzkin prover over the integers, which rejects when
  unsure.
- **invariants are preserved**: linear invariants over scalars, and conservation
  (`sum(balance) == total_supply`): the symbolic change of the map over the
  touched entries must equal the change of the scalar.
- **atomic reverts**: no `require` after a state write.
- **genesis**: every invariant holds in the all-zero state.
- **totality**: no loops, recursion or calls exist in the language.

Errors name the operation, the invariant, the alias case and the path:

    tip20_core.tl:46: error[conservation]: op `transfer` breaks invariant `conserve`
    (sum(balance) == total_supply): sum(balance) changes by amount but total_supply changes by 0
        aliasing: from == to

One source, two backends: an interpreter (the executable spec) and a native
x86-64 backend that emits machine code bytes itself (no assembler, LLVM or
libc): one straight-line SysV function per operation, `fn(cells, args) -> u64`,
where `cells` holds a pointer per cell the operation touches (`balance[from]`,
`balance[to]`, ...; aliased keys get the same pointer), `args` the 32-byte
little-endian arguments, and the result is 0 or the 1-based index of the failing
require's error. u256 arithmetic is add/adc and sub/sbb chains with a `ud2`
trap on the carry the checker proved impossible. The code is mapped with raw
mmap/mprotect syscalls (x86-64 Linux). `tlc gen file.tl out.bin` writes it.

## Build and test

    cargo build --release
    cargo test --release           # everything below
    cargo run --release --bin tlc -- check examples/tip20_core.tl
    cargo run --release --bin tlbench    # ns per transfer: interpreter vs x86-64

`cargo test --release` runs:

- the checker accepts tip20_core.tl (12 alias cases, 17 paths, 68 proof obligations);
- 11 mutation canaries (dropped require, double credit, cached reads that forget
  `from == to`, mint without cap, wrong cap, burn without supply change, swapped
  allowance keys, unchecked allowance, check after write, unbounded cap), each
  rejected with the expected error kind, operation, invariant and alias case;
- deterministic simulation: 32 seeds x 40,000 random operations (aliased
  addresses, zero and max amounts, infinite allowances) through the interpreter
  and the x86-64 code side by side, comparing outcomes, every state cell and
  every invariant after each operation. A failure prints its seed:
  `TL_SEED=0x5eed0007 cargo test --release --test dst` replays it;
  `TL_SEEDS=N TL_OPS=N` scale it;
- the same differential test on tests/cover.tl, which exercises every
  construct the backend emits (all comparisons, else-if, lets, address
  conditions, two-key maps).

The x86-64 tests and tlbench need x86-64 Linux; the checker and interpreter
run anywhere.

## What we learned about TIP-20

- zempo's transfer_from writes the allowance before the balance check and relies
  on the call frame to revert; tl-ledger's checks-before-effects rule rejects
  that order (a canary), so the tl program checks both first. Same result.
- A mint with `total_supply + amount > max_u256` panics with Panic(0x11) in the
  reference (checked_add before the cap check); tl models it as an explicit
  `UnderOverflow` require ahead of SupplyCapExceeded, so the revert reasons match.
- Recipient::validate (zero or TIP-20-prefixed target -> InvalidRecipient) runs
  before allowance, balance and cap checks; both examples check it first.
- `from == to` is a no-op in zempo by sequential debit then credit (the spec's
  exception is for `to == 0`, used by burn); tl proves conservation in that case.

## Not in v0

In tip20_core.tl: roles, pause, TIP-403 policies, virtual addresses, events,
memos, rewards and gas (examples/tip20.tl covers all 26 state-changing TIP-20
entry points, with rewards as they run from T8). The checker knows only linear facts (`!=` gives none).
The generated code is checked by simulation, not by translation validation.
The checker itself is not verified.

## Next

1. Authorization: roles and policies as checked paths (who may reach each write).
2. Panic as a revert reason, so tl matches zempo's revert data exactly.
3. Translation validation: prove each generated function equals its source.
4. Generate a drop-in for zempo's TIP-20 core and run it in zempo's VOPR and
   mainnet replay.
