# Differential fuzzing against tempo with tuner

tuner is Tempo's differential fuzzing library (tempoxyz/tuner): it generates
and mutates Tempo inputs (transactions, pre-states, blocks), runs them on
several harnesses at once and compares their outcomes with its oracle
(error class, receipts, gas, logs, state root). A harness is a shared
library that exports tuner's C ABI (tempo_fuzz_capabilities_v1,
tempo_fuzz_execute_with_result_v1, tempo_fuzz_last_rejection_v1) and
exchanges bincode-encoded tempo-fuzz-types values (TempoHarnessInput in,
TempoHarnessOutcome out). tempo builds its own harness (crates/fuzz-harness).

tempolang emits static ELF programs, not shared libraries, so its harness
has two halves:

- src-tl/drivers/tuner_harness.tl (here, checked like every driver): one
  input on stdin as line records, the outcome on stdout. It runs the node's
  own import pipeline (node/import.tl in build mode over the full state,
  STATE_FILES=full), so everything tuner compares is the node's: decoding,
  sender recovery, header and body checks, execution, receipts, gas used,
  logs and the state root. Its header comment is the protocol.
- a thin shared library in tuner's tree (harness/tempolang) that speaks
  tuner's ABI: it turns each bincode input into the driver's request, runs
  the driver once per input and turns its response into the outcome. It
  holds only what tempo's own harness contract does outside the node: the
  dev genesis allocation with the input's accounts over it, context headers
  built as tempo's fuzz engine builds them, the hardfork schedule and block
  order checks, and each receipt's effective gas price from its transaction.

## Build

    sh scripts/tuner/build.sh tests/crypto/tlc.sh target/tuner_harness

(the compiler argument is any tlc build0 front, as for the node builds).
In tuner's checkout, build the shared library and point it at the program:

    cargo build --release --manifest-path harness/tempolang/Cargo.toml
    export TEMPOLANG_TUNER_HARNESS=$PWD/../tempolang/target/tuner_harness

## Run

Any tuner command that takes harness libraries takes the tempolang one, with
tempo's harness (built from a tempo revision with the same tempo-fuzz-types
schema as tuner's pin) first:

    tuner tempo replay state <tempo harness .so> harness/tempolang/target/release/libtempolang_tuner_shim.so <input.bin> --diff-hardforks all

Campaigns run under Rift, tuner's campaign runner, with the tempolang
library among the harnesses. For a host without Rift, tuner's branch with
the shim also has tl-campaign (crates/tuner-runner/src/bin/tl-campaign.rs):
tuner's generated seeds mutated with tuner's moves, run on every harness and
judged by tuner's oracle, keeping inputs that reach new edges in the first
(edge-instrumented) harness:

    tl-campaign state out/state 20000 1 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15 <tempo .so> <tempolang .so>

Each new divergence signature is kept once under out/state/div/<n>/
(input.bin replays with tuner tempo replay; reason.txt is the oracle's
verdict); out/state/stats.json counts inputs run, edges covered and
divergences. Modes: transaction (decode and recover only), state (one
transaction on a pre-state), blockchain (blocks on a pre-state).

## What the tempolang harness does not report

- A transaction's return data: the node keeps none per transaction, so
  every receipt's output is empty and output differences are the
  harness's, not divergences.
- Exact pre-states (a block's partial pre-state from a node): the shim
  refuses them; the node's witness mode would need its own seam.
- Halts are reported as reverts (tuner compares only success).
- Invariant failures: none are checked on the tempolang side.

## Lean vs. the tl0 compiler

This is a separate differential test: the Lean evaluator and the x86-64
program built by tl0c must agree on exit status or trap and every stdout byte.
Run `sh scripts/lean-diff.sh 200 1 OUT` with the pinned Lean toolchain.
It checks the exact-source regressions (D2, D3, D5, D6), random core grammar,
focused edge-case suites (places, enums, vectors, calls, call depth, overflow
traps, arena/fuel bounds and layout/range propagation), unmutated real
functions from `src-tl/` (`exec/word.tl`, `u256.tl`, `lib/mem.tl`, `std/`,
`crypto/`, `rlp.tl`, ledger `pc_lg_*.tl`, `xe_sys.tl`) across `tl0c`
optimization levels and pass toggles (`TL_OPT=0/1/2`, `TL_OPT_OFF=...`), and
mutants of real tl0 functions. Use `lean/.lake/build/bin/tl0lean realcode`
directly to sweep larger `src-tl/` corpora (3,808 loadable functions) or run
`--checked` mode. `OUT/div<N>.tl` contains a minimized disagreement.

For the emitted-forms inventory, corpus selection and a complete vector
width sweep, see [Lean differential fuzzing](../lean/README.md#differential-fuzzing).
