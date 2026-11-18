# Node source inventory

This inventories source and launch orchestration for `tempoxyz/tempolang`.
Tempolang is the language used to implement the node. The fetcher polls an RPC
endpoint and streams blocks and optional state proofs to the node follower.
An ABI exception covers an unavoidable operating-system or CPU interface,
not an application or orchestration algorithm.

Baseline snapshot: **2026-11-18 PST (America/Los_Angeles)**, merged source
`77054008f7341dd8bc5a3cf0543c44fd0af81bf5`. Its Git tree,
`1386b699574ff2b7c8e08326ff9615d2502059d9`, equals audited source
`a1581fc36e728e203b126b501851680c83adf9c5`.
This is a source-inventory milestone, not a performance result.

The fetch-only candidate addendum below describes the current unmerged working
tree on `76628c9e3dd6d6417d703ff6ef66f06beb2c4659` (the baseline tables were
unchanged by that merge). It records local test evidence, not publication or
live deployment. The separately developed launcher port is not included.

## Counts and ledger

TIP-403 is the token transfer-policy registry: tokens refer to numbered rules
that control which transfers are allowed. The counter-read change replaces a
guarded lookup of that registry's policy-ID allocation counter.
Evidence for this landed change is the external JSON
validation record `counter-publication-20261118/counter-results.json`
(the “counter receipt” below); its location and gate commands are listed in
Reproduction and evidence. It records generation/proof checks and native
regressions for TIP-403 policy-ID counter reads in the guarded transfer-policy
update path, not execution-metrics counters.

TL means Tempolang. The core builds are the validator and `FIN=1` full-state
follower. The [scorecard](../scorecard.txt) uses `@legacy` for unchecked
function spans outside its checked subset; generated-marker functions are
classified by generated-source comments emitted by `gen0`, which alone are not proof. Here
“generated/proven” means generated output accepted by the generation/proof gates.

The node scorecard's **62094 unchecked TL function-line spans** are
`@legacy` Tempolang spans excluding generated-marker functions: **not C/Rust
LOC and not total physical source lines**. Spans include comments/blanks within
functions. Physical counts below instead cover complete, unique input files.
Checked, declared-trusted and unchecked spans are separate categories. A
declared-trusted contract is assumed, not proved.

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

The original inventory rows are preserved, with the fetch-only scoped additions
and build-membership updates below. CSV line endings are repository-style LF.

- [runtime-sources.csv](runtime-sources.csv): **205 unique TL inputs / 181312
  physical lines**, including named optional helpers and the separate fetcher.
  The two core node builds remain **195 unique inputs / 176972 physical lines**.
  The build-written `sf_exec_full` adapter remains separate, not an input file.
- [runtime-orchestration.csv](runtime-orchestration.csv): the original **13 shell
  entrypoints now total 936 physical lines**: only `fetch-live.sh` changes,
  **157 → 34**. A new **10-line `build-fetch-live.sh` recipe** is classified
  separately as `runtime_bootstrap_build_nonlinked`; the expanded table has
  **14 files / 946 physical lines**. The launcher remains the baseline
  240-line entrypoint in this fetch-only ledger. Four optional sparse-state
  witness shell helpers still account for 295 lines. These are nonlinked
  runtime/build dependencies, not automatically ABI exceptions.
- [foreign-boundary-sites.csv](foreign-boundary-sites.csv): **652 lexical sites**,
  the original 620 plus 32 new `syscall6` sites (25 Linux adapter, 2 live loop,
  5 driver). This is metadata, not a complete dynamic-target or correctness proof.
- [opaque-x86-literals.csv](opaque-x86-literals.csv): unchanged, 19 literal-word
  rows totaling 152 identified bytes embedded in TL; a lower bound on opaque
  machine-code content, not separate assembly files.

### Fetch-only candidate addendum

The former 157-line fetch shell algorithm moves to a separate handwritten TL
ELF; its 34-line shell entrypoint still performs root/content-key/cache/build/exec
control. The cold-cache 10-line build recipe is additional shell, not erased code.
The complete frozen new-source accounting is:

| New input | Physical lines | Unchecked function spans |
| --- | ---: | ---: |
| `src-tl/fetch_live/config.tl` | 136 | 0 |
| `src-tl/fetch_live/linux.tl` | 298 | 255 |
| `src-tl/fetch_live/live.tl` | 340 | 289 |
| `src-tl/drivers/fetch_live.tl` | 80 | 72 |
| `src-tl/fetch_live/state_units.tl` | 2 | 0 |
| **Total** | **856** | **616** |

These are current-source lexer counts, not the earlier draft span estimate.
The first four files use the unchecked `@legacy` classification; the config
file contains data declarations but no functions to count. The last is only the optional witness
`Nonce` unit declaration. They add **zero checked, trusted or generated/proven
function spans**. They are outside the default core input graph: the core
**62094 unchecked / 5912 generated-proven** ledger is unchanged. Moving shell
algorithms to unchecked TL is not a proof gain or a reduction in total unchecked
implementation. Existing `rt.tl`/`sys.tl` fetcher dependencies are not counted
again. Existing shared `rlp.tl` gains the two optional witness memberships;
`state_units.tl` belongs only to `witness_node_state`.

For optional witness builds, the `TLC` environment variable names a compiler
frontend accepting `build0 FILES... -o OUTPUT` arguments. The `TL0C` variable
instead names a compiler accepting framed source on standard input. Nonempty
`TLC` retains the original argument-based contract. Only explicit `TL0C` with
no `TLC` selects the framed-input adapter `scripts/build0.sh`; there is no
compiler-name guessing or failed-build retry in another mode.
The shared RLP and Nonce declarations are build inputs, not new proofs.

Local external receipts record the 17-case offline shell/TL differential and
real witness assembly/build/exec in both compiler modes, plus a fresh CI-entry
run (`node/fetch_live`: 1 passed, 0 failed). The latter records 38 owned process
identities, no survivors, TERM 0 / KILL 0, unchanged frozen sources, preserved
wrapper environment, and verified lease release. They do not establish live
RPC/onchain behavior or exhaustive semantic equivalence. Receipt locations:

- `artifacts/fetch-live-current-source-agent30-1-supervision/FINAL.json`
  and `gate.stdout` (17 cases and both real witness compiler modes).
- `artifacts/fetch-publication-ci-entry-1-supervision/FINAL.json`
  and `gate.stdout` (fresh production CI entrypoint).

From the repository root, re-run the finite fetch gate with:

```sh
SHIPPY_REMOTE_BUILD=0 sh tests/node/fetch_live/run.sh "$PWD/seed/tlc"
```

This command builds the fetcher, compares the original shell and TL output,
and compiles and executes both real witness helpers through both compiler
interfaces using offline fixture RPC/fetch responses. The recorded gate ran
once on 2026-11-18 PST; statistical intervals do not apply to this finite check.
The fresh-current-compiler CI-entry receipt is
`artifacts/fetch-publication-ci-entry-2-supervision/FINAL.json`; earlier receipt
paths above bind their historical compiler and source hashes.

`tests/node/fetch_live/reference.sh` is the original 157-line test oracle,
not an active fallback; test fixtures are excluded from runtime counts.

No standalone foreign-language linked inputs were identified in the default
validator/full-state follower input graph. That is **not zero non-TL runtime
code**: shell adapters, external programs and handwritten machine-code emitters
remain.

## Exceptions and scope gaps

Only the minimal OS/CPU ABI substrate (process entry, syscalls, instruction
encoding/call convention) and the hashed bootstrap compiler are exceptions.
The current `seed/tlc` SHA256 is
`bf4a1e9eaef1b7b09ec4878439978f3d671d457d00b3659d6ef02e93ba2a80ca`.
It starts the compiler trust chain and is not node-linked. The old seed hash
`0524d16f992d465ff9f00e776e875de6e7e90c1a619dda51b5030b0e52931415`
is historical counter-gate evidence only, not the current bootstrap identity.
There is no blanket exception for shell bootstrap policy, build recipes,
curl/jq/sleep/env, external helper algorithms, JIT crypto algorithms or opaque
cursor-walk payloads. Syscall use does not exempt the fetcher's orchestration,
retry/timeout/cancellation, parsing or state-selection policies; embedded jq
program strings still execute jq semantics, not machine-checked TL semantics.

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

Historical external baseline table-generation command:

```sh
python3 /home/hand/pyramid-workspace/artifacts/node-language-inventory-20261118/inventory.py
```

That script is **not a portable repository evaluation command**: it hardcodes
the audited `a1581fc` source in a worktree named `tempolang-counter-main656`
and consumes `scorecard-files.txt` beside the script: the earlier captured
per-build input lists. It is not included here. Copying these
tables does not rerun that capture or the compiler.

The fetch addendum reuses only that script's `TOKEN`, `lex` and `functions`
definitions against the five hash-pinned new inputs; it does not rerun its
hardcoded baseline graph capture. It adds the 32 scoped lexical syscall sites
and refreshes only the fetch shell/bootstrap metadata. Exact source hashes and
per-file counts are in the CSVs. External before copies, lexer verification
metadata and a four-file patch are under
`artifacts/fetch-ledger-agent31/`; no compiler/native gate was run to count these
sources. Unchanged core scorecard values are carried forward, not re-proven.

Historical scorecard command, from the repository root (`TL0C` selects the compiler;
`SHIPPY_REMOTE_BUILD=0` disables remote builds):

```sh
SHIPPY_REMOTE_BUILD=0 TL0C="$PWD/seed/tlc" sh scripts/scorecard.sh --check
```

Together with the scorecard command above, the verified counter receipt
records five full-gate commands. The four additional commands are
also from the repository root: `gen0` generation/proof and parity checks,
`pcvec` precompile-vector regression, `check0` node checker, and `meter` ratchet:

```sh
SHIPPY_REMOTE_BUILD=0 TL0C="$PWD/seed/tlc" sh tests/gen0/run.sh
SHIPPY_REMOTE_BUILD=0 sh tests/node/pcvec/run.sh "$PWD/seed/tlc"
SHIPPY_REMOTE_BUILD=0 TL0C="$PWD/seed/tlc" sh tests/node/check0/run.sh
SHIPPY_REMOTE_BUILD=0 TL0C="$PWD/seed/tlc" sh scripts/meter.sh --check
```

These are historical receipt commands, **not rerun for this documentation**.
