# tempolang: design

Goal: a Tempo node that is fast on Tempo's own hardware and has as little room for bugs as we can manage.
Framing from Hellerstein, "No Room for Bugs" (Oct 2026): the language raises the floor, formal verification
pushes a wall in from the side, and deterministic simulation testing (DST) catches bugs in what is left.

## The bet

A general-purpose language can't put application invariants into its type system without becoming the
application. tempolang does become the application: one small language per part of the node, each built so
that Tempo's own invariants are checked by its compiler.

Four rules apply to every tempolang language:

1. **Decidable by design.** No general recursion or unbounded loops, fixed-size state, bounded integers,
   explicit effects. The properties we care about become compiler checks, not hand proofs.
2. **The spec is the code.** One source file gives the interpreter (the executable spec, used as the oracle)
   and the optimized code. A model can't drift from code it is compiled into.
3. **Deterministic by construction.** Time, randomness, I/O and scheduling go only through the runtime, so
   every run replays from a seed and DST covers the whole node.
4. **Compilation is checked, not trusted.** Every compile is checked against its source by translation
   validation (and later by a verified compiler), down to the instructions for the target CPU.

## The languages, one per layer of the node

| Layer | Language | Checked by construction | Lowered to |
|---|---|---|---|
| Payment and token state (TIP-20, fee manager, payment lane) | tl-ledger | totality, no overflow, conservation of supply, authorization paths | straight-line Zig, no allocation |
| EVM execution and gas | tl-exec | gas totality, every path charged, matches the gas schedule per fork | Zig interpreter + specialized fast paths |
| Consensus (Simplex, DKG) | tl-proto (I/O automata, P / Ivy style) | safety invariants (no two finalized blocks at one height), checked over bounded instances; message handlers can't block | Zig state machines on zempo's I/O interfaces |
| Storage (LSM, state root) | tl-store | crash consistency under a fault model, bounded memory | io_uring / O_DIRECT plans per NVMe layout |
| Crypto (BLS12-381, secp256k1, keccak) | generated, Fiat-Crypto / Jasmin style | functional correctness, constant time | AVX-512 / ADX assembly for Zen 4 and 5 |

The glue (RPC, devp2p, CLI) stays plain Zig in zempo, covered by DST and fuzzing.

## Starting point: zempo, not a blank page

zempo (tempoxyz/zempo) already has what tempolang needs underneath: a pure-Zig node, TigerStyle, injectable
I/O and time, the VOPR simulators, continuous fuzzing (CFO), and a replay of 2,479,516 mainnet blocks that
matched the reference. tempolang generates modules that replace zempo modules one at a time, behind the same
interfaces, and each replacement is accepted only when:

- its source passes the tempolang checker,
- its generated code agrees with its interpreter under DST seeds,
- the whole node still matches the reference on the mainnet replay and the Rift differential runs
  (Rust reference, zempo in Zig and ocampo in OxCaml).

That three-way differential matters: Rift has already caught real divergences between the reference and zempo,
such as 2,600 gas per account first touched (dev-dst, Nov 3). Moving gas accounting into tl-exec's per-fork
schedule makes that whole class of bug a compile error.

## The room that is left

- **The specs themselves.** A wrong spec gives code that is wrong and proven so. Mitigation: write each spec
  small, check it against the reference on mainnet replay, and add Rift runs.
- **The compiler and the hardware.** Mitigation: translation validation on every build; run the same
  binaries on the exact CPU generations we deploy (see HARDWARE.md).
- **Glue code.** DST, CFO fuzzing and the differential runs.

## Milestones

1. tl-ledger v0: TIP-20 core with conservation checked by the compiler, an interpreter, a Zig backend and
   DST of one against the other. (In progress.)
2. tl-ledger for the full TIP-20 surface, TIP-403 and the fee manager; swapped into zempo; matches on
   mainnet replay.
3. tl-exec gas schedule per fork (T11 to T15) as data the checker uses; the Rift gas diff class can't happen.
4. tl-proto for Simplex finalization; the safety invariant model-checked; DST on dev-dst.
5. Crypto and storage backends tuned for Zen 4 and 5 and NVMe; benchmark on the validator machine class.
