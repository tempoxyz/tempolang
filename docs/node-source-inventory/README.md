# Node source inventory

This inventories node source and the shell scripts that start it in `tempoxyz/tempolang`.
Tempolang is the language used to implement this blockchain node. A follower
replays blocks received from another node; its live fetcher polls an RPC
endpoint and streams blocks and optional state proofs to that follower. This
inventory distinguishes checked implementation from code still requiring trust.
An ABI exception to that accounting covers an unavoidable operating-system or
CPU interface, not an application or orchestration algorithm.

Baseline snapshot: **2026-11-18 PST (America/Los_Angeles)**, merged source
`77054008f7341dd8bc5a3cf0543c44fd0af81bf5`. That commit's Git tree,
`1386b699574ff2b7c8e08326ff9615d2502059d9`, is identical to the tree of the
source commit originally inventoried, `a1581fc36e728e203b126b501851680c83adf9c5`.
This is a source-inventory milestone, not a performance result.

The fetch-only candidate addendum below records the accepted fetch sources in
commit `f2552c71` and their local validation receipts. The baseline inventory is
preserved except for the scoped fetch additions; these tables are not a fresh
capture of every intervening main-branch change. This is not live-deployment
evidence. A separate effort to move validator-launch shell orchestration into
Tempolang is not included.

## Counts and ledger

TIP-403 is the token transfer-policy registry: tokens refer to numbered rules
that control which transfers are allowed. The historical
counter-read change in PR 657 concerns reading that registry's policy-ID
allocation counter.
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
declared-trusted function contract (not a smart contract) is assumed, not proved.
`@total` marks a function for checking even inside an `@legacy` module; a
checked leaf here means a scoped helper, not the entire calling algorithm.
File-level physical counts also include declarations and text outside functions,
so they need not equal the sum of checked and unchecked function spans.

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
A foreign-boundary site is a textual invocation of an external interface found
by the static inventory lexer described under Reproduction and evidence; `syscall6` invokes Linux with up to six arguments. These
are static source occurrences, not counts of calls made during execution.

- [runtime-sources.csv](runtime-sources.csv): **206 unique TL inputs / 181526
  physical lines**, including named optional helpers and the separate fetcher.
  The two core builds use a subset: **195 unique inputs / 176972 physical lines**.
  The build-written `sf_exec_full` adapter remains separate, not an input file.
- [runtime-orchestration.csv](runtime-orchestration.csv): the original **13 shell
  entrypoints now total 936 physical lines**: only `fetch-live.sh` changes,
  **157 → 34** because the fetch algorithm moves to TL. A new **10-line `build-fetch-live.sh` recipe** is classified
  separately as `runtime_bootstrap_build_nonlinked` (build-time shell, not
  node-linked source); the expanded table has
  **14 files / 946 physical lines**. The validator launcher
  (`scripts/node-devnet/tl-validator-full.sh`) remains its baseline 240 lines.
  The totals include four optional sparse-state witness shell helpers
  accounting for 295 lines. These are nonlinked
  runtime/build dependencies, not automatically ABI exceptions.
- [foreign-boundary-sites.csv](foreign-boundary-sites.csv): **652 lexical sites**,
  the original 620 plus 32 new `syscall6` sites (25 in `fetch_live/linux.tl`, 2 in
  `fetch_live/live.tl`, 5 in `drivers/fetch_live.tl`, all under `src-tl/`). This is metadata, not a complete dynamic-target or correctness proof.
- [opaque-x86-literals.csv](opaque-x86-literals.csv): unchanged, 19 literal-word
  rows totaling 152 identified bytes embedded in TL; a lower bound on opaque
  machine-code content, not separate assembly files.

### Fetch-only candidate addendum

The former 157-line fetch shell algorithm moves to a separate handwritten TL
ELF (native executable); its 34-line shell entrypoint locates the repository,
hashes build inputs, reuses or builds a cached ELF, then executes it. The cold-cache 10-line build recipe is additional shell, not erased code.
The six-file accounting for accepted commit `f2552c71` is:

| Fetch input | Physical lines | Checked function spans | Unchecked function spans |
| --- | ---: | ---: | ---: |
| `src-tl/fetch_live/config.tl` | 136 | 0 | 0 |
| `src-tl/fetch_live/bytes.tl` | 202 | 174 | 0 |
| `src-tl/fetch_live/linux.tl` | 301 | 64 | 195 |
| `src-tl/fetch_live/live.tl` | 355 | 53 | 247 |
| `src-tl/drivers/fetch_live.tl` | 74 | 0 | 66 |
| `src-tl/fetch_live/state_units.tl` | 2 | 0 | 0 |
| **Total** | **1070** | **291** | **508** |

These are static lexer function-line counts, not physical lines of proved
behavior. The `bytes.tl` kernels are checked; Linux/live modules retain
`@legacy` with explicitly checked leaves. The config file has no functions;
the last file is only the optional witness `Nonce` unit declaration. There are
**zero new trusted or generated/proven function spans**. These inputs are
outside the default core graph: the historical core **62094 unchecked / 5912
generated-proven** ledger is unchanged by this fetch-only change, not re-proven.
Existing runtime/syscall adapters (`rt.tl`/`sys.tl`) are not counted again. Existing shared
`rlp.tl` is included in the two optional witness build input lists; `state_units.tl` belongs
only to `witness_node_state`.

The current fetch checker receipt (`check0.stdout` in the accepted-run directory
listed below) accepts **27 scoped helpers**, each with zero
unproved safety obligations and zero raw operations (unchecked memory or
low-level operations): 15 byte/number kernels, six Linux
leaves (error classification, environment parsing, read/write, clock and signal
handling), and six live-loop leaves (line/space scanning, seen-cache access and
updates, proof normalization and selection). That does not make the whole
fetcher checked: the full composition still reports 377 unproven obligations
and 33 raw operations. In particular, the real token-extraction and trailing-newline-trimming
wrappers (`fl_token`/`fl_trim`) remain legacy despite their byte-span annotations; their five native
regressions are tests, not proofs. Process supervision, allocation adapters,
external curl/jq behavior and orchestration policy remain outside this checked
scope. No new trusted contracts are added.

For optional witness builds, the `TLC` environment variable names a compiler
frontend accepting `build0 FILES... -o OUTPUT` arguments. The `TL0C` variable
instead names a compiler accepting framed source on standard input. Nonempty
`TLC` retains the original argument-based contract. Only explicit `TL0C` with
no `TLC` selects the framed-input adapter `scripts/build0.sh`; there is no
compiler-name guessing or failed-build retry in another mode.
The shared RLP and Nonce declarations are build inputs, not new proofs.

The accepted fetch validation run, separate from the historical counter gates,
records a production checker run, full fetcher ELF
build, 22 byte-kernel assertions, 31 native edge assertions, real nonblocking
write retry, 17 shell/TL differential cases, both real witness compiler modes,
and the repository-wide meter ratchet (the minimum checked-source percentage
and declared-trusted table). The 22 cases live in `bytes_cases.tl`. The 31
edge cases comprise 26 checked-helper cases (1–25 and 31) in
`bounded_cases.tl` and the five legacy token/trim regressions (26–30) in
`write_retry.tl`, all under `tests/node/fetch_live/`. The write-retry case exercises Linux
EAGAIN (a nonblocking write that must be retried), a zero-descriptor 10 ms poll
used as a retry delay,
and an unchanged 256-byte buffer. All stages passed. These finite offline tests
do not establish live RPC/onchain behavior, exhaustive semantic equivalence or
performance.

Current external receipts (paths relative to
`/home/hand/pyramid-workspace/`, outside the repository). Directory names are
run identifiers; the supervision records track cleanup as well as exit status:

- `artifacts/fetch-checked-kernels-native-agent30-10-supervision/FINAL.json`
  and `gate.stdout`: PASS, command exit 0, unchanged frozen inputs, preserved
  wrapper environment, 33 process identities belonging to the run, no survivors,
  no TERM/KILL cleanup signals, and release of the file lock that serializes
  validation runs.
- `artifacts/fetch-checked-kernels-native-agent30-10/{check0.stdout,meter.stdout}`:
  checker details and global meter PASS; `fetch-live.sha256` in that same
  directory binds the full ELF
  to SHA256 `53b14857977ddca0937ebb66032c2164e87000be842ceb8b89f7268ca88843a8`.
- `artifacts/fetch-checked-kernels-native-agent30-10-supervision/ROOT-RELEASE.json`:
  independent release check of 579 source hashes and 34 process identities
  (the same 33 plus the supervisor), all absent, with the original lock free.

From the repository root, the finite fetch regression command uses the committed
bootstrap compiler `seed/tlc` and disables remote builds with
`SHIPPY_REMOTE_BUILD=0`:

```sh
SHIPPY_REMOTE_BUILD=0 sh tests/node/fetch_live/run.sh "$PWD/seed/tlc"
```

It runs the static bootstrap/model controls, builds and executes the edge
fixtures and fetcher, then compares offline fixture output and builds/executes
both real witness helpers through both compiler interfaces. The production
checker and repository-wide meter were additional stages of the accepted gate,
not part of this command. The accepted gate ran once on 2026-11-18 PST;
statistical intervals do not apply to this finite check. Earlier
`artifacts/fetch-live-current-source-agent30-1-supervision/` and
`artifacts/fetch-publication-ci-entry-{1,2}-supervision/` receipts describe historical
source/compiler snapshots, not the newly checked helper extension.

`tests/node/fetch_live/reference.sh` preserves the original 157-line fetch shell
as the output-comparison oracle,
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
definitions (tokenization and function-span counting) against the six
hash-pinned fetch inputs; it does not rerun the
hardcoded baseline graph capture or invoke a compiler to count source. It
refreshes the 32 scoped lexical syscall sites and fetch shell/bootstrap
metadata. Exact source hashes and per-file counts are in the CSVs. Historical
before copies and lexer metadata are under
`/home/hand/pyramid-workspace/artifacts/fetch-ledger-agent31/`;
that record predates the checked-helper extension. Checker/native evidence for
the extension is the accepted gate listed above. Unchanged baseline core
scorecard values are carried forward, not re-proven.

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
