# Node source inventory

This inventories source and launch orchestration for `tempoxyz/tempolang`,
whose node is implemented in the Tempolang language. The validator launcher
(`scripts/node-devnet/tl-validator-full.sh`) builds the validator, prepares
its input and supervises its process.

Core inventory snapshot: **2026-11-18 PST (America/Los_Angeles)**, merged source
`77054008f7341dd8bc5a3cf0543c44fd0af81bf5`. Its Git tree,
`1386b699574ff2b7c8e08326ff9615d2502059d9`, equals the tree of audited commit
`a1581fc36e728e203b126b501851680c83adf9c5` in the external static inventory
`node-language-inventory-20261118` (evidence location below).
This is a source-inventory milestone, not a performance result. The core
snapshot above is unchanged. The addendum below documents a separate unmerged change: replacing the
launcher's shell orchestration with a compiled TL launcher in the local
checkout used to integrate that change. It is not a merge or a deployment
claim. The live block-fetching helper (`scripts/node-follow/fetch-live.sh`) remains
at its original inventory entry; this addendum changes only the launcher.
For the goal of implementing runtime logic in TL, an ABI (application binary
interface) exception permits only an unavoidable operating-system or CPU
interface, not orchestration or application logic.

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
classified by comments emitted by `gen0`, the source generator exercised by
`tests/gen0/run.sh`; those comments alone are not proof. Here
“generated/proven” means generated output accepted by the generation/proof gates.

The node scorecard's **62094 unchecked TL function-line spans** are
`@legacy` Tempolang spans excluding generated-marker functions: **not C/Rust
LOC and not total physical source lines**. Spans include comments/blanks within
functions. Physical counts below instead cover complete, unique input files.
Checked, declared-trusted and unchecked spans are separate categories, not
subsets of each other. Declared-trusted means a stated contract is assumed,
not proved. A port need not remove and emit the same number of lines.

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

A lexical function span runs from its first attribute through its closing
brace, including internal comments and blanks; globals and file-level comments
are not function spans. `@total` selects checker-enforced bounded obligations;
`@trusted` records an assumed contract instead. The exact trusted contracts
are in `docs/ARCHITECTURE.md`. Neither a lexer classification nor a generated
source marker establishes that a checker or generation gate passed.


These CSVs retain the external static inventory as their baseline, with LF
line endings. The launcher addendum updates its shell row, adds the cold-build
recipe and four TL inputs, extends shared-input build memberships, and appends
launcher syscall sites. Core source measurements and fetch rows are unchanged:

- [runtime-sources.csv](runtime-sources.csv): the original 200 unique TL inputs /
  180456 physical lines, plus four inputs newly recorded for the separate launcher / 1793 physical
  lines: **204 unique inputs / 182249 physical lines** in this expanded table.
  The two core node builds still use **195 unique inputs / 176972 physical
  lines**; the other five baseline inputs serve optional helper builds. Shared `rt.tl`, `sys.tl`, `exec/span.tl` and `lib/json.tl` gain a
  `validator_launcher` build membership, not duplicate rows or lines. The
  one-line `sf_exec_full` function written by the full-state build remains
  a separate generated adapter, not a tracked source file.
- [runtime-orchestration.csv](runtime-orchestration.csv): the original 13
  entrypoint/helper shell files now total **848 physical lines**, including
  embedded jq/awk: only `scripts/node-devnet/tl-validator-full.sh` changes,
  **240 → 29** lines (**211 fewer shell lines**). The 29-line bootstrap stays
  visible. The newly invoked `scripts/node-devnet/build-launcher.sh` is a
  separate **35-line cold-cache build recipe**, not an automatic ABI exception;
  its distinct table classification makes **14 rows / 883 physical lines**.
  This does not count every pre-existing transitive build script. Fetch-live
  stays **157 lines**, with no activation or reduction credited here. Four
  optional sparse-state witness shell files still account for 295 lines.
- [foreign-boundary-sites.csv](foreign-boundary-sites.csv): the original 620
  lexical syscall/indirect-call sites plus **72 launcher syscall sites = 692**.
  New rows identify noncore launcher provenance; shared runtime rows are not
  duplicated. These are not a complete dynamic-target or foreign-behavior proof.
- [opaque-x86-literals.csv](opaque-x86-literals.csv): 19 literal-word rows
  totaling 152 identified bytes embedded in TL; this is a lower bound on opaque
  machine-code content, not separate assembly files.

No standalone foreign-language linked inputs were identified in the default
validator/full-state follower input graph. That is **not zero non-TL runtime
code**: shell adapters, external programs and handwritten machine-code emitters
remain.

## Launcher-only local activation addendum

The stable `scripts/node-devnet/tl-validator-full.sh` path now selects a
content-keyed cache entry and execs a separate native TL program. Existing
callers still invoke that shell path with `sh`; they never pass the ELF to
`sh`. This activates launcher orchestration, not the separate fetch-live port,
a node deployment, or a merge. The core inventory above remains historical.

### Current source snapshot

The three launcher files and the canonical shared byte kernels (bounded
copy, concatenation, formatting and parsing helpers) are outside
the original validator/follower core scorecard. Counts below are physical
source lines and lexical function spans, not measured runtime or proof counts:

| New TL input | Physical lines | Checked-class spans | Unchecked spans | Declared-trusted spans |
| --- | ---: | ---: | ---: | ---: |
| `src-tl/launcher/linux.tl` | 806 | 193 | 480 | 16 |
| `src-tl/launcher/config.tl` | 341 | 181 | 14 | 0 |
| `src-tl/drivers/validator_launcher.tl` | 471 | 0 | 438 | 0 |
| `src-tl/fetch_live/bytes.tl` | 175 | 152 | 0 | 0 |
| Total | 1793 | 526 | 932 | 16 |

The three launcher files retain file-level `@legacy`; their `@total` and
`@trusted` functions override that classification. The byte-kernel file has
no legacy or trusted exception. Its canonical SHA256 is
`faf261c2af98203bb961a40251ee0bb635ae297eba9f164b0186da9321289378`.
This is the shared `src-tl/fetch_live/bytes.tl`, not a launcher fork. A future
merge of the separate fetch port must retain its extensions and the checked
prefix rather than replacing the file with this older snapshot; composition
hash pins must then be explicitly refreshed and validated.

The source CSV records all eight ordered launcher compiler inputs exactly
once: `rt.tl`, `sys.tl`, `fetch_live/bytes.tl`, `exec/span.tl`, `lib/json.tl`,
`launcher/linux.tl`, `launcher/config.tl`, `drivers/validator_launcher.tl`.
The four pre-existing shared rows gain build membership, not duplicate lines.
The build recipe's `--key` hashes itself, `seed/tlc` and that same ordered input
list. The cache defaults to `$XDG_CACHE_HOME/tempolang/launcher` or
`$HOME/.cache/tempolang/launcher`; `TL_LAUNCHER_CACHE` overrides it. The
entrypoint locks the content key, rechecks it before and after a
cold build, and execs the cached ELF. The slot, genesis and journal paths remain relative
to the caller;
the repository root is resolved from the actual script, not inherited cwd,
PATH or a stale exported root. Compiler input is stdin `build0`, not the
file-list frontend used by some other tests.

The entrypoint SHA256 remains
`47ff11e90454b43ebf4b0fc88c506b5c015ac04c51d1d8aac15df294d98af1ff`.
The CSVs bind current source/build-recipe rows to exact hashes.

### Recorded native7 acceptance; current-main meter passed, full CI pending

The global meter lexically counts checked, trusted and legacy function spans
across `src-tl` excluding tests and benchmarks. Its checked share is
checked / (checked + trusted + legacy); the ratchet floors this to tenths of
a percent and requires at least 34.9%. It also compares every trusted contract
with the architecture table. This broader scope is not the core scorecard.


Native7 names the seventh local acceptance run. Its completed functional
gates and first meter check ran on base
`76628c9e3dd6d6417d703ff6ef66f06beb2c4659`, before current-main integration.
After acceptance, the worktree was fast-forwarded to
`94376129e5d4ae5729ae25fd2e843f663b33bb4f` ([PR 660](https://github.com/tempoxyz/tempolang/pull/660)). That integration changed
two RPC diagnostic files, not the launcher build inputs. A subsequent
isolated meter check on this integrated main also passed
(details below). **Full CI on the integrated launcher branch is pending**;
the base functional result and isolated meter do not stand in for full CI.
The original core thresholds remain **62094 maximum unchecked
/ 5912 minimum generated-proven spans**. The separate, unlanded DEX
code-generation candidate's 62046 / 6088 thresholds
are not part of this launcher result.

Native7 evidence is retained privately under the integration worktree's
`.launcher-reduction-agent50/`, not shipped as repository inputs. Paths in the
following bullets are relative to that private directory. The acceptance
supervisor bounds resource use and tracks process identities; its exclusive
run lock and status marker must be released after the workload ends:

- `native7/stages.json` records **PASS** for the actual production translation
  unit's `check0` source-checker mode, edge/lifecycle source checks, static
  composition and reduction
  checks, full production build, native fixtures and the global meter. The
  production checker and builder consumed byte-identical translation units
  (SHA256 `6e91e774d2757419d76d33f4c63ccc8e861ad1c38594dd7253f96ca23a1a37e7`).
  All **32 required launcher `@total` helpers** (the fixed list in
  `prep7/gate.py`) reported zero unproven and raw
  obligations. This is bounded source-checker evidence, not proof of the
  remaining legacy orchestration or external helpers.
- The built launcher ELF SHA256 is
  `f195d31c8ad1b9369febd241f90303d0199151e89f5f3f51204c55b802b007c9`.
  **53 native edge groups** passed (25 preserved, 28 reduction groups).
  **60 complete ownership receipts** record child processes and cleanup
  signals for 20 original-shell, 20 direct-TL
  and 20 actual-bootstrap cases. All 34 surviving fixture descendants and
  34 harness cleanup signals belong to the original shell; direct TL and
  bootstrap each had zero survivors, signals or failures.
- **26 production-adapter lifecycle cases** passed using genuine `strace`,
  synthetic keys and fake validators, not real signing credentials or age
  cryptography. Each case reports no cleanup needed. Outer supervision used
  **TERM 0 / KILL 0** (zero termination signals sent), with no resource
  violations or retained identities.
  `supervision7/FINAL.json` records unchanged source hashes;
  `supervision7/ROOT-RELEASE.json` independently verifies **631 source hashes**,
  **93 known process identities absent**, the original physical lock free
  and its marker **clean**. This was an observed release, not inferred from
  the fixture runner returning zero.
- `native7/globalmeter.stdout` records **102971 checked, 8958 declared-trusted,
  183025 legacy; total 294954**, with **34.9% >= the unchanged 34.9% ratchet**
  and an exact matching architecture trusted table. These are base-766
  (commit `76628c9e` above) lexical
  classifications, not all-input proof or current-main counts. The four narrow
  trusted ABI functions for the `age` key-decryption PTY bridge are
  `lp_age_dupfd_abi`, `lp_age_default`,
  `lp_age_waitid_abi` and `lp_age_kill_abi` (16 function lines), with exact
  contracts in [`docs/ARCHITECTURE.md`](../ARCHITECTURE.md). Guard, timing and
  ownership logic are not covered by a blanket trust exemption.

The subsequent current-main meter receipt is external:
`/home/hand/pyramid-workspace/artifacts/launcher-main943-meter-v1/` contains
`FINAL.json`, `stdout` and `ROOT-RELEASE.json`. It records **PASS** on
`94376129e5d4ae5729ae25fd2e843f663b33bb4f`: **102971 checked / 8958 trusted /
183034 legacy / 294963 total**, **34.9% >= 34.9%**, trusted table current.
The nine additional legacy lines are from that RPC diagnostic change, not
launcher changes.
The exact inner command was `TL0C=$PWD/seed/tlc sh scripts/meter.sh --check`.
Independent release verification matched **557 input hashes** before/after,
found both known process identities absent, and confirmed the original lock
free with the exact owner's marker clean. Resource violations and cleanup
signals were zero. This check ran once on 2026-11-18 PST (N=1, interval N/A).
It is an actual integrated-main meter result, not a new functional-suite run.

The global checked-share meter (`scripts/meter.sh`) scans all TL under
`src-tl` except tests and benchmarks,
not just the core node graph. Its legacy count therefore differs from the
core scorecard's 62094 unchecked spans. Neither shell-line deletion, lexical
classification nor native regression results add generated-proven coverage.
No meter exclusion, ratchet reduction or test fallback was added for this port.
Each recorded native7 stage ran once on 2026-11-18 PST: N=1, interval N/A
(finite fixtures and deterministic source counts, not performance samples).

### Behavioral limits and intentional changes

This is not an all-input parity claim. Separately from the compiled-launcher
build cache, the validator caches its startup input stream in `CACHE`
(default `JOURNAL.input`). The checked scanner reads that stream in chunks
and extracts the last `B` record's decimal block height to decide whether
startup can reuse the cached input. It deliberately
fixes the previous intermediate-overflow trap for near-max decimal cache
heights: `B 18446744073709551600` is accepted, while the old negative-control
ELF actually terminated with SIGILL (return code -4). The strict
digit threshold (accumulate only while the prior value is below
1844674407370955161) is retained; nonstandard awk numeric coercions are not.
Launcher decimal environment policy remains decimal-only full-u64, empty to
zero, distinct from the shared fetch parser's signed-63 decimal/hex policy.

Formatting comma-separated peer/gossip values as tagged input lines now
allocates one genuine LP_CAP-byte arena span (LP_CAP = 1 MiB)
per call, even for empty values, instead of repeated concatenation allocations.
Normal-domain bytes and output bounds are retained; allocation footprint and
failure timing are intentionally not identical. Explicit bounded loop counters
make progress obligations visible. Exhausting the 1073741824 write-attempt
budget returns failure rather than falling through to a fuel-exhaustion trap.
Strings remain bounded by LP_CAP (1 MiB), environment/argv tables by 8192
entries, and JSON bodies to less than the existing 268435456-byte parser
capacity; oversized JSON is an
explicit failure, not permission to select a lower RPC head. These limits and
legacy allocation/ownership policies prevent an exhaustive parity claim.

### CI wiring and reproduction

`scripts/test.sh` dispatches `node/launcher` with `$TL0C`, the environment
variable selecting a compiler that reads concatenated source on stdin;
the existing node shard rules place it in shard 3/3. The workflow's existing
node matrix reaches it without a new opt-in or exclusion. Its runner executes
static composition, real native edge fixtures, the full production build and
the 20-case shell/TL/bootstrap differential. The deeper lifecycle and static
reduction gates were run separately in native7, **not added to default CI**.
Current-main CI still must pass before merge.

From the repository root, with `SHIPPY_REMOTE_BUILD=0` disabling remote builds
(these are reproduction commands, not additional runs performed by this
documentation refresh; authorize the native workload before running):

```sh
SHIPPY_REMOTE_BUILD=0 sh tests/node/launcher/run.sh "$PWD/seed/tlc"
SHIPPY_REMOTE_BUILD=0 timeout -k 5 360 python3 -B tests/launcher/process_lifecycle.py \
  --authorized-run --compiler "$PWD/seed/tlc" --strace /usr/bin/strace \
  --source-root "$PWD" --artifacts /tmp/launcher-lifecycle-NEW --compile-timeout 90
SHIPPY_REMOTE_BUILD=0 TL0C="$PWD/seed/tlc" sh scripts/meter.sh --check
```

### Superseded historical failure

The earlier external receipt under
`/home/hand/pyramid-workspace/artifacts/launcher-globalmeter-1-supervision/`
failed:
102445 checked / 8983 trusted / 183224 legacy, total 294652, below the unchanged
34.9% ratchet, with five undocumented trusted functions. That was a real failed
gate for the initial three-file, 1419-line launcher snapshot, not the current
candidate's status. The current three launcher files total 1618 lines; adding
the shared 175-line byte kernel gives the 1793-line table above. Subsequent
reductions moved guard/ownership helpers into the checked subset and confined
trust to four documented syscall boundaries, producing native7 acceptance.
That historical meter failure no longer blocks this candidate; the
current-main meter has also passed. Full integrated-branch CI remains pending.

## Exceptions and scope gaps

An exception is an unavoidable interface to the target environment, not an
application algorithm. Only the minimal OS/CPU ABI substrate (process entry, syscalls, instruction
encoding/call convention) and the hashed bootstrap are exceptions. Bootstrap compiler binary
`seed/tlc` SHA256:
`bf4a1e9eaef1b7b09ec4878439978f3d671d457d00b3659d6ef02e93ba2a80ca`
(compiler after PR 659, used by all native7 stages above).
It starts the compiler trust chain and is not node-linked. There is no blanket
exception for curl, shell, JIT crypto algorithms or opaque cursor-walk payloads.
The launcher bootstrap's root/hash/cache/lock/build/exec duties and its shell
utilities remain visible in the ledger. The TL launcher still delegates to
`git`, `nice`, `mkdir`, `curl`, configured `age`, shell build/input/feed/follower
helpers and node ELFs. Their algorithms are not minimal-ABI exceptions; neither
are the launcher's unchecked retry, ownership, cache and key-handling policies.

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
tables does not rerun that capture or the compiler. The launcher addendum
reused only that script's lexer on the four exact new inputs, refreshed
72 lexical syscall rows and updated the named shell rows. The shared kernel
adds a source row but no syscall sites. This refresh did not run the hard-coded
old inventory, source-graph capture or any compiler gate. The completed native7
gates are separate earlier receipts recorded in the addendum above.

Exact scorecard command, from the repository root (`TL0C` selects the compiler;
`SHIPPY_REMOTE_BUILD=0` disables remote builds):

```sh
SHIPPY_REMOTE_BUILD=0 TL0C="$PWD/seed/tlc" sh scripts/scorecard.sh --check
```

Together with the scorecard command above, the verified counter receipt
records these five full-gate commands. The four additional commands are
also from the repository root: `gen0` generation/proof and parity checks,
`pcvec` precompile-vector regression, `check0` node checker, and `meter` ratchet:

```sh
SHIPPY_REMOTE_BUILD=0 TL0C="$PWD/seed/tlc" sh tests/gen0/run.sh
SHIPPY_REMOTE_BUILD=0 sh tests/node/pcvec/run.sh "$PWD/seed/tlc"
SHIPPY_REMOTE_BUILD=0 TL0C="$PWD/seed/tlc" sh tests/node/check0/run.sh
SHIPPY_REMOTE_BUILD=0 TL0C="$PWD/seed/tlc" sh scripts/meter.sh --check
```

These are the historical counter receipt commands, not new counter reruns.
The superseded launcher meter failure and accepted native7 base-766 result
are recorded separately above, along with the accepted current-main meter.
Full integrated-branch CI remains pending.
