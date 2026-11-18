# Node source inventory

This ledger separates TL node inputs, external shell orchestration, and
compiler/OS trust boundaries. It is for node/compiler maintainers. Historical
core counts are carried forward; the mixnet addendum records a narrower,
locally tested candidate, not a new audit of every build.

Terms used below:

- TL is Tempolang. `check0` is its compiler's static safety report. A violation
  is a failed required check; zero violations does not mean all legacy code
  was proved. An unproven site is a check not discharged; a raw site is a
  low-level access the checker did not establish as span-safe.
- Checked, legacy (`@legacy`) and trusted (`@trusted`) are source-meter
  categories. Trusted contracts are assumed rather than proved; lexical
  checked line counts alone are not acceptance evidence. A generated marker
  is a comment identifying generated source, not proof of regeneration.
- The global meter counts all TL function spans and enforces the existing
  minimum checked share (the ratchet) and the approved trusted-function table.
  It is distinct from the narrower core-node scorecard.
- External artifact paths below are relative to
  `/home/hand/pyramid-workspace/artifacts/`; these records are not shipped
  with the repository. Commands in this document are evidence/reproduction
  instructions, not commands rerun for the documentation refresh.

Historical baseline: **2026-11-18 PST (America/Los_Angeles)**, merged source
`77054008f7341dd8bc5a3cf0543c44fd0af81bf5`. Its Git tree,
`1386b699574ff2b7c8e08326ff9615d2502059d9`, is identical to the tree of
audited commit `a1581fc36e728e203b126b501851680c83adf9c5`.
The mixnet candidate addendum below extends that historical ledger on a frozen
main snapshot. Neither section is a performance result.

## Counts and ledger

Evidence for the landed TIP-403 counter-read change is the external JSON
validation record `counter-publication-20261118/counter-results.json`
(the “counter receipt” below); its location and gate commands are listed in
Reproduction and evidence. It records generation/proof checks and native
regressions for TIP-403 policy-ID counter reads in the guarded transfer-policy
update path, not execution-metrics counters.

The core builds are the validator and the full-state follower with
finalization verification enabled (`FIN=1`). The [scorecard](../scorecard.txt) uses `@legacy` for unchecked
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
not exhaustive semantic equivalence. Neither count measures runtime speed. The 14-line unchecked reduction and
20-line generated increase are separate function-span counts, not a
line-for-line source replacement.

## Mixnet follower candidate: native acceptance on main snapshot 943

This unpublished candidate moves the RPC follower supervisor from shell into
TL behind the same `scripts/mixnet/tl-follow.sh` entry point. The supervisor
selects an RPC, resumes snapshots and restarts the follower after its block
stream ends. “Main snapshot 943” is a short label for commit
`94376129e5d4ae5729ae25fd2e843f663b33bb4f`, not a pull-request number.
Only the mixnet-owned files were transferred onto that commit; separate DEX
precompile, live-fetch and validator-launcher port candidates were excluded.
This is finite local acceptance, not a merge, deployed system or exhaustive
shell/TL equivalence result. Live GitHub status was not checked for this update.

The original 76-line shell policy is retained only as a test reference.
Production now has a 26-line bootstrap that keys its cached executable by
compiler/source hashes. A separate 10-line recipe builds it on a cache miss:
**26 + 10 = 36 remaining shell lines; 76 - 36 = 40 removed**.
There is no shell fallback. The TL port still calls external genesis, fetch,
jq, curl and build helpers; moving supervision into TL does not remove them.

The five new TL input files total **615 physical lines**, including the shared
202-line `src-tl/fetch_live/bytes.tl` module exactly once. Their lexical
function-line counts are **246 checked, 244 legacy, zero trusted**. These
490 lines lie inside function spans; the 615 physical lines also include
module-level declarations, comments and blanks. The files are:

- `src-tl/fetch_live/bytes.tl`: 202 physical lines.
- `src-tl/mixnet_follow/checked.tl`: 80.
- `src-tl/mixnet_follow/process.tl`: 162.
- `src-tl/mixnet_follow/follow.tl`: 168.
- `src-tl/drivers/mixnet_follow.tl`: 3.

Shared runtime/system modules `src-tl/rt.tl` and `src-tl/sys.tl` already occur
in `runtime-sources.csv`'s baseline ledger. Only their
CSV build-membership tags gain `mixnet_follow`; their source/hash counts are
not added again. The core scorecard remains **62094 unchecked / 5912 generated/proven**;
the mixnet supervisor is not a new core-node scorecard reduction. Separate
fetch, launcher and DEX candidate reductions are not landed counts here.

The external native acceptance record is
`mixnet-main943-native-v1/FINAL.json` under the artifact root defined above. It records exit 0 with unchanged frozen source.
The actual production and edge-test translation units passed `check0` with
zero violations. All 22 scoped production helpers (15 shared byte helpers and
seven mixnet kernels), and those helpers plus the edge-test main, had zero
unproven/raw sites. That is a scoped result: the whole production composition
still reports **125 unproven / 11 raw sites** in legacy/runtime code, not zero.
No new trusted contract or ratchet change was used.

The gate built the full production Linux executable (ELF format), ran all
24 TL edge assertions, and passed all 17 bounded offline shell-versus-ELF
fixtures. The actual global meter passed with **102691 checked / 8942 trusted /
182346 legacy / 293979 total**, a checked/total share
floored to **34.9%, meeting the unchanged 34.9% minimum**, with its trusted
table current. These meter totals cover all source files, not just the
five-file inventory addition. No performance or live-RPC claim follows.

The independent `mixnet-main943-native-v1/ROOT-RELEASE.json` record verified
3973 frozen source hashes and found no surviving identities among 14
observed processes (PID plus start time avoids PID-reuse ambiguity). It also
confirmed release of the original exclusive workload lock, its owner marked
clean, and no recorded resource events.
The default node test dispatcher reaches the acceptance gate's test body in
the second of three CI node jobs (shard 2/3). It passes the raw compiler,
without setting or bypassing `MF_ROOT_GO`, the explicit authorization guard
on the separate local entry point.
That wiring was checked statically; this record is a local gate run, not a
new remote CI result.

Canonical `src-tl/fetch_live/bytes.tl` module SHA256:
`36ed05e072937a8a465a832af83b881d0fee9ebe79f417ebb76a4a02cb3e5202`.
Main snapshot 943 did not contain this path. Future fetch/launcher merges
must share that path so all consumers use the same byte contracts. Retain the checked span-returning prefix helper
`flb_prefix` and extended helpers `flb_copy_bytes`/`flb_proof_tail` (byte copy
and complete-record boundary scanning). Do not replace it with an older
175-line version used by earlier candidates, fork an alias or count it again. The older copy's SHA256 is
`faf261c2af98203bb961a40251ee0bb635ae297eba9f164b0186da9321289378`. Refresh the tests' expected source hashes and revalidate the
combined translation units. Historical native acceptance of the 175-line
module does not certify this 202-line composition.

Remaining limits include legacy handling of process arguments/environment,
regular-file snapshot assumptions and the legacy wait helper, which can
report success after a non-EINTR wait error. Tests
do not cover signal shutdown, a follower exiting while its producer blocks,
EAGAIN or short-I/O failure paths. The trailing-newline trim test accepts a
65536-byte input but exits on a non-newline byte; it does not exercise 65536
consecutive trim iterations. The gate's finite stubs do not establish
live follower finality or complete equivalence over every input.

## Machine tables

The historical `runtime-sources.csv` has 200 rows: 195 core inputs plus five
non-core optional-helper inputs. Those rows are retained, with a `mixnet_follow` build tag
added to existing runtime/system rows and five new source rows. The mixnet
shell row is refreshed and its separate build recipe added. This is an
incremental ledger extension, not a fresh capture of every current-main build:

- [runtime-sources.csv](runtime-sources.csv): **205 unique TL inputs / 181071
  physical lines**, including the five-file, 615-line mixnet addition. The
  historical core builds still account for 195 inputs / 176972 physical lines;
  their graph was not recaptured here. The build-written `sf_exec_full` adapter
  selects full-state execution; it is separate, not an original input file.
- [runtime-orchestration.csv](runtime-orchestration.csv): **14 shell files /
  1019 physical lines** across the whole orchestration ledger. The original
  76-line production shell row was part of its historical 1059 lines; the
  new build-recipe file raises the file count from 13 to 14. The mixnet
  change alone contributes 36 of those lines, not the whole total:
  1059 - 76 + 26 + 10 = 1019. Excluding the separate 10-line recipe leaves
  1009 runtime-adapter lines. The historical total was 13 files / 1059 lines. The largest unchanged files remain
  `tl-validator-full.sh` 240, `fetch-live.sh` 157 and `fetch_witness_fix.sh` 145.
  Four optional sparse-state witness adapters still account for 295 lines.
  No other candidate port's shell reduction is included.
- [foreign-boundary-sites.csv](foreign-boundary-sites.csv): lexical syscall and
  indirect executable-page call sites: 632 rows, including 12 new mixnet
  syscall sites. This is not a complete dynamic-target proof.
- [opaque-x86-literals.csv](opaque-x86-literals.csv): 19 literal-word rows
  totaling 152 identified bytes embedded in TL; this is a lower bound on opaque
  machine-code content, not separate assembly files. This table is carried
  forward unchanged, not refreshed by the mixnet amendment.

No standalone foreign-language linked inputs were identified in the default
validator/full-state follower input graph. That is **not zero non-TL runtime
code**: shell adapters, external programs and handwritten machine-code emitters
remain.

## Exceptions and scope gaps

Only the minimal OS/CPU ABI substrate (process entry, syscalls, instruction
encoding/call convention) and the hashed seed compiler are exceptions. The historical baseline seed,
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


Mixnet acceptance command, from the candidate repository root under the
existing supervisor that permits one heavy workload at a time, with explicit
local authorization (`MF_ROOT_GO=1`):

```sh
MF_ROOT_GO=1 timeout --signal=TERM --kill-after=5s 180s \
  /bin/sh tests/mixnet/follow/native-gate.sh \
  "$PWD/seed/tlc" "$PWD/target/mixnet-follow-gate"
```

That guarded entry and the default node CI adapter invoke the same offline
test body. The gate gives `check0` each source followed by LF plus file-separator byte
0x1c, exactly as the production build does. It builds the production and
edge-test executables, runs
24 assertions and 17 parity fixtures, then checks the unchanged actual meter.
Its accepted compiler SHA256 is
`bf4a1e9eaef1b7b09ec4878439978f3d671d457d00b3659d6ef02e93ba2a80ca`;
this is the frozen snapshot 943 seed, not the historical baseline seed
above. The mixnet gate did not rerun compiler bootstrap reproduction. The production ELF
SHA256 is `b54408b5d18a80d86945b5cbabb2b7c7ef4f3fdde2b59bcfc3e4bfcf325be223`.

Mixnet external receipt hashes:

- `FINAL.json`: `63ad07ceab28572456eb4a02a1fbcdefaa0ac3bd86a7de7977c339e9b5f19780`.
- `ROOT-RELEASE.json`: `53904dc6001fd7e136fac09a0d33b78e17435b6aff78d6308882951aa7ea6156`.

Only `README.md`, `runtime-sources.csv`, `runtime-orchestration.csv` and
`foreign-boundary-sites.csv` were refreshed after the mixnet native gate without
changing source, compiler, harness or build pins. The scorecard and
`opaque-x86-literals.csv` were carried forward unchanged. The historical table script
above was not rerun: only its lexer/function definitions were extracted with Python AST and run
on the five added inputs to record function spans and lexical syscall sites;
its captured-build and main program were not executed. The native gate ran once before this documentation update;
it was not rerun by the documentation editor. The unchanged core baseline was carried forward, not
newly proved by the mixnet gate.
