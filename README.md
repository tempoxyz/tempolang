# tempolang

tempolang is a set of small languages, and their compiler, for building a Tempo
node in which Tempo's invariants are compiler checks. The compiler is written in
tempolang itself. Every program is checked first, then compiled to native x86-64
code. The interpreter for the same source is the executable spec, and native
code is tested against it.

## Status

- **tl-ledger**: the ledger language. Its checker proves no overflow, preserved
  invariants (such as conservation of supply), atomic reverts and two-state
  specs. It has an interpreter and a native x86-64 backend.
- **TIP-20**: [examples/tip20.tl](examples/tip20.tl) holds the full token surface and
  [examples/tip20_core.tl](examples/tip20_core.tl) the core ledger.
- **Self-hosted compiler**: tlc's lexer, parser, checker, prover, interpreter,
  code generator and ELF writer, written in tl0 under [src-tl/](src-tl). The
  Rust stage0 (`tlc build0`) builds them.
- **DST**: deterministic simulation runs the interpreter and the native code side
  by side from a seed, plus native fuzzing and checker fuzzing.
- **Crypto in tl0**: keccak, SHA-256, secp256k1, P-256, WebAuthn and BLS12-381
  under [src-tl/crypto/](src-tl/crypto), with a constant-time lint.
- **Oracle**: [oracle/](oracle) runs tip20_core.tl and all of tip20.tl against
  Tempo's own Rust TIP-20 precompile.

## Build and test

    cargo build --release
    cargo test --release -j2
    cargo run --release --bin tlc -- check examples/tip20.tl
    (cd oracle && cargo test --release -j2)

The native backend, tl0 and the DST need x86-64 Linux.

## Layout

- `src/`: the Rust tlc (checker, prover, interpreter, x86-64 backend) and the tl0 stage0
- `src-tl/`: tlc in tl0, plus its DST and test drivers
- `examples/`: tl-ledger programs
- `tests/`: canaries, DST, fuzzers and self-hosting tests
- `oracle/`: the differential oracle against Tempo's reference
- `docs/ARCHITECTURE.md`: the design
