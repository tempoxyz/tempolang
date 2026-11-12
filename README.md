# tempolang v0: tl-ledger

tempolang aims to shrink the room for bugs in the Tempo node
([Hellerstein, "No Room for Bugs"](https://jhellerstein.github.io/blog/no-room-for-bugs/)):
small languages where Tempo's invariants are compiler checks, the spec runs, and
generated code is checked against it. See [docs/DESIGN.md](docs/DESIGN.md).

v0 is the smallest real slice: **tl-ledger**, a language for ledger state
transitions, with TIP-20's core as its first program
([examples/tip20_core.tl](examples/tip20_core.tl), mirroring zempo's
src/tempo/precompiles/tip20.zig). Pure Zig 0.16.0 (zempo's pin), no dependencies.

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

    tip20_core.tl:34: error[conservation]: op `transfer` breaks invariant `conserve`
    (sum(balance) == total_supply): sum(balance) changes by amount but total_supply changes by 0
        aliasing: from == to

One source, two backends: an interpreter (the executable spec) and a Zig
generator emitting straight-line, allocation-free functions that assert the
invariants on entry and exit, including a run-time conservation frame
(`zig build gen` writes it to zig-out/gen/).

## Build and test

    ./zig/download.sh              # Zig 0.16.0, checksum-verified (zempo's script)
    ./zig/zig build test           # everything below
    ./zig/zig build run -- check examples/tip20_core.tl

`zig build test` runs:

- the checker accepts tip20_core.tl (12 alias cases, 17 paths, 68 proof obligations);
- 11 mutation canaries (dropped require, double credit, cached reads that forget
  `from == to`, mint without cap, wrong cap, burn without supply change, swapped
  allowance keys, unchecked allowance, check after write, unbounded cap), each
  rejected with the expected error kind, operation, invariant and alias case;
- deterministic simulation: 32 seeds x 40,000 random operations (aliased
  addresses, zero and max amounts, infinite allowances) through the interpreter
  and the generated code side by side, comparing outcomes, every state cell and
  every invariant after each operation. A failure prints its seed:
  `zig build test -Dseed=0x5eed0007` replays it; `-Dseeds=N -Dops=N` scale it.
- with `-Dzempo=/path/to/zempo`: a differential test of the interpreter against
  zempo's own tip20.zig (through its TestEnv), same outcome, revert reason and
  storage after every operation.

## What we learned about TIP-20

- zempo's transfer_from writes the allowance before the balance check and relies
  on the call frame to revert; tl-ledger's checks-before-effects rule rejects
  that order (a canary), so the tl program checks both first. Same result.
- A mint with `total_supply + amount > max_u256` panics with Panic(0x11) in zempo
  but reverts SupplyCapExceeded in tl (the differential test counts this one
  known difference). Both revert; the revert data differ.
- `from == to` is a no-op in zempo by sequential debit then credit (the spec's
  exception is for `to == 0`, used by burn); tl proves conservation in that case.

## Not in v0

Roles, pause, TIP-403 policies, recipient validation, virtual addresses, events,
memos, rewards and gas. The checker knows only linear facts (`!=` gives none).
The generated code is checked by simulation and assertions, not by translation
validation. The checker itself is not verified.

## Next

1. Authorization: roles and policies as checked paths (who may reach each write).
2. Panic as a revert reason, so tl matches zempo's revert data exactly.
3. Translation validation: prove each generated function equals its source.
4. Generate a drop-in for zempo's TIP-20 core and run it in zempo's VOPR and
   mainnet replay.
