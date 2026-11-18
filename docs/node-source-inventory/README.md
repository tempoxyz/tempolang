# Node source inventory

Snapshot: **2026-11-18 PST (America/Los_Angeles)**, merged source
`77054008f7341dd8bc5a3cf0543c44fd0af81bf5`. Its Git tree,
`1386b699574ff2b7c8e08326ff9615d2502059d9`, equals audited source
`a1581fc36e728e203b126b501851680c83adf9c5`.
This is a source-inventory milestone, not a performance result.

## Counts and ledger

Evidence for the landed TIP-403 counter-read change is the external JSON
validation record `counter-publication-20261118/counter-results.json`
(the “counter receipt” below); its location and gate commands are listed in
Reproduction and evidence. It records generation/proof checks and native
regressions for TIP-403 policy-ID counter reads in the guarded transfer-policy
update path, not execution-metrics counters.

TL means Tempolang. The core builds are the validator and `FIN=1` full-state
follower. The [scorecard](../scorecard.txt) uses `@legacy` for unchecked
function spans outside its checked subset; generated-marker functions are
classified by source-generation markers, which alone are not proof. Here
“generated/proven” means generated output accepted by the generation/proof gates.

The node scorecard's **62094 unchecked TL function-line spans** are
`@legacy` Tempolang spans excluding generated-marker functions: **not C/Rust
LOC and not total physical source lines**. Spans include comments/blanks within
functions. Physical counts below instead cover complete, unique input files.

| Landed change | Unchecked TL spans before → after | Generated/proven spans before → after | Samples | Interval |
| --- | --- | --- | --- | --- |
| [PR 657](https://github.com/tempoxyz/tempolang/pull/657), merged `77054008f7341dd8bc5a3cf0543c44fd0af81bf5` | 62108 → 62094 | 5892 → 5912 | 1 deterministic count | N/A |

The static inventory alone finds **5912 generated-marker function lines**; it
does not establish proof or regeneration. Separately, the counter
receipt records **5912 generated/proven function lines** after passing all five
historical gate commands listed in Reproduction and evidence (including generation, parity and checker gates). Its finite
regressions covered 698 native counter parity calls against handwritten
implementations and 1468 precompile-vector cases against recorded references,
not exhaustive semantic equivalence. Neither count measures runtime speed.

## Machine tables

These CSVs preserve every parsed row of the external static inventory;
only CRLF line endings are normalized to repository-style LF:

- [runtime-sources.csv](runtime-sources.csv): 200 unique TL inputs, 180456
  physical lines, including named optional helpers. The two core node builds
  use 195 unique inputs / 176972 physical lines. The build-written
  `sf_exec_full` adapter is separate, not an original input file.
- [runtime-orchestration.csv](runtime-orchestration.csv): **13 remaining shell
  files / 1059 physical lines**, including embedded jq/awk. Sorted largest
  first: `tl-validator-full.sh` 240, `fetch-live.sh` 157, `fetch_witness_fix.sh` 145;
  their roles and full paths are in the table.
  These run outside the node binaries; four of these files
  support optional sparse-state witness fetching and account for 295 lines.
  A separate draft TL replacement for the validator launcher is not activated:
  the original shell remains active, so it removes **zero production lines**
  and is not a landed ledger entry. Orchestration adapters and this roughly
  1200-line unvalidated TL draft are outside the core scorecard. A shell-to-TL
  port, especially `@legacy` TL, does not itself establish machine-checked
  coverage or proof.
- [foreign-boundary-sites.csv](foreign-boundary-sites.csv): lexical syscall and
  indirect executable-page call sites, not a complete dynamic-target proof.
- [opaque-x86-literals.csv](opaque-x86-literals.csv): 19 literal-word rows
  totaling 152 identified bytes embedded in TL; this is a lower bound on opaque
  machine-code content, not separate assembly files.

No standalone foreign-language linked inputs were identified in the default
validator/full-state follower input graph. That is **not zero non-TL runtime
code**: shell adapters, external programs and handwritten machine-code emitters
remain.

## Exceptions and scope gaps

Only the minimal OS/CPU ABI substrate (process entry, syscalls, instruction
encoding/call convention) and the hashed bootstrap are exceptions. Bootstrap compiler binary
`seed/tlc` SHA256:
`0524d16f992d465ff9f00e776e875de6e7e90c1a619dda51b5030b0e52931415`.
It starts the compiler trust chain and is not node-linked. There is no blanket
exception for curl, shell, JIT crypto algorithms or opaque cursor-walk payloads.

Default core inputs were captured using a compiler stub and sed wrapper that
record inputs rather than compile, not by building or inspecting node binaries.
Optional helpers are `p2p_fetch` (peer-to-peer fetching) and `WITNESS=1`
`node_state`/`grind` (sparse-state processing); their inputs
were added from static source lists. Arbitrary source/compiler/command
overrides are outside scope. Reachability, dead-code elimination, runtime
tracing, exhaustive indirect-target provenance and emitted-opcode semantics
were not established. External sh/jq/curl/coreutils/age, kernel sources,
bootstrap reproduction, foreign oracles and fixture generators are outside
node-linked counts, not absent from the trust chain.

## Reproduction and evidence

Static inventory: sample count N=1, deterministic; statistical interval N/A
because this is a source count, not a sampled runtime measurement. Original external artifacts
are under `/home/hand/pyramid-workspace/artifacts/`: source evidence is
`node-language-inventory-20261118/{conclusions.json,checks.json,summary.json}`;
verified counter evidence is `counter-publication-20261118/counter-results.json`
(gate receipt SHA256
`14fcbcfd048c6026ac560b729771ba2cab4b72dd373cda8fd9ec18d4702ba193`).
They are external evidence, not files shipped with this directory.

Exact external table-generation command:

```sh
python3 /home/hand/pyramid-workspace/artifacts/node-language-inventory-20261118/inventory.py
```

That script is **not a portable repository evaluation command**: it hardcodes
the audited `a1581fc` source in a worktree named `tempolang-counter-main656`
and consumes `scorecard-files.txt` beside the script: the earlier captured
per-build input lists. It is not included here. Copying these
tables does not rerun that capture or the compiler.

Exact scorecard command, from the repository root (`TL0C` selects the compiler;
`SHIPPY_REMOTE_BUILD=0` disables remote builds):

```sh
SHIPPY_REMOTE_BUILD=0 TL0C="$PWD/seed/tlc" sh scripts/scorecard.sh --check
```

The verified counter receipt records these additional full-gate commands,
also from the repository root: `gen0` generation/proof and parity checks,
`pcvec` precompile-vector regression, `check0` node checker, and `meter` ratchet:

```sh
SHIPPY_REMOTE_BUILD=0 TL0C="$PWD/seed/tlc" sh tests/gen0/run.sh
SHIPPY_REMOTE_BUILD=0 sh tests/node/pcvec/run.sh "$PWD/seed/tlc"
SHIPPY_REMOTE_BUILD=0 TL0C="$PWD/seed/tlc" sh tests/node/check0/run.sh
SHIPPY_REMOTE_BUILD=0 TL0C="$PWD/seed/tlc" sh scripts/meter.sh --check
```

These are historical receipt commands, **not rerun for this documentation**.
