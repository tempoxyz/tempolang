# Mixnet follower orchestration in TL (locally validated candidate)

The stable entry point remains `scripts/mixnet/tl-follow.sh GENESIS RPCS [COUNT]`.
The original 76-line shell policy is preserved byte-for-byte in
`tests/mixnet/follow/reference.sh`, solely as the test oracle. Production
has no shell fallback: the entry point hashes the actual compiler bytes,
build scripts, and every source in its seven-file translation unit, builds
into a private temporary directory, then atomically installs the content-keyed
executable. `TL0C` is the raw stdin-build0 compiler. `TLC` is independently the
unchanged file-list compiler for building `node_follow`; do not conflate them.
Caller cwd, argument boundaries, and inherited helper environment survive.

`src-tl/mixnet_follow/follow.tl` owns RPC selection (600 full rounds, 599
one-second pauses on exhaustion), snapshot resume, rejection/rebuild, and
continuous restart. `process.tl` is a deliberately small Linux adapter over
existing `rt.tl`/`sys.tl`; it does not copy the launcher supervisor or the live
fetcher's full runtime. It streams a genesis producer and fetch helper into a
concurrently running follower, returns the follower's status (not pipefail),
removes a rejected snapshot on status 9 even for finite COUNT, and retries a
cleanly ended infinite stream after five seconds. `PRE=0`, `EPOCH`, `TLC`,
`STATE_FILES=full` in the build child, and snapshot P/U records are retained.
Genesis generation, jq JSON projection, curl HTTP, the follower build, and
fetch-live remain explicit external helpers. This port does not claim those
helpers became TL, nor that a follower finalization proof was newly checked.

## Checked-span scope and provenance

`checked.tl` contains the actual RPC delimiter scanning, newline trimming,
little-endian snapshot-height decoding/overflow rejection, chunk-safe
`grep -v '^G '` transducer, and exit/restart decision. The transducer consumes
at most 65536 owned input bytes and at most 65537 owned output bytes; it
preserves a pending initial G across reads. These functions have `@total`
and actual caller-owned `@span` contracts, not fabricated whole-arena spans.

The build links the entire canonical `src-tl/fetch_live/bytes.tl` module
exactly once, at the same repository path as the fetcher and launcher. There
is no `mixnet_follow/bytes.tl` fork. The module itself declares `FL_STR` (and
its other bounds) once; `MF_CAP` aliases `FL_STR`. Source file SHA256:
`36ed05e072937a8a465a832af83b881d0fee9ebe79f417ebb76a4a02cb3e5202`.
The exact 202-line module was transferred from the fetch publication worktree,
including the checked prefix and both extended helpers, not reconstructed
from the five functions this port calls. Its first 175 lines are byte-identical
to the previously captured shared module; that older module must not replace
the extension when integrating the launcher or mixnet lane. This is a shared
source dependency on the fetch candidate PR
https://github.com/tempoxyz/tempolang/pull/661, not a second implementation
or a claim that the module already exists on main. A future fetch revision
must reconcile this same path/hash on integration, not introduce a fork.
No new `@trusted` annotation, trust-table entry, meter exemption, blanket
classification change, or ratchet adjustment is introduced. Allocation,
unknown C-string length discovery, envp/argv provenance, and OS effects remain
explicit legacy obligations. Annotations and mock tests are not check0 evidence.

This transfer worktree starts at the frozen main snapshot
`94376129e5d4ae5729ae25fd2e843f663b33bb4f` on branch
`feat/mixnet-follow-tempo-20261118`. Only the mixnet-owned files and the
extended canonical byte module were copied from the original detached
`7ec6722683abf6713ae9e2ebe0042969d86c3b5b` worktree. That original is
preserved; its old DEX candidate, seed and unrelated changes were not
transferred. Live main/PR state was not checked. The local native gate passed
on this frozen main-943 candidate; this is not a current-main integration
acceptance claim. Future integrations must rerun the unchanged actual meter
on their frozen source; do not lower the threshold or pad source to pass it.

## Deployment limits

- Linux x86-64 with `/proc/self/environ`, `/usr/bin/env`, jq, curl, sleep,
  dirname, mkdir, and the existing helper scripts. Standard fds 0/1/2 must be
  open. `sys.tl`'s existing pipe/wait and signal semantics are reused, not
  claimed hardened by this port. Stop the *whole caller process group*, as
  for the shell pipeline; there is no new private child supervisor here.
- Strings are below 1 MiB; CLI arguments retain `sys_argv`'s 4095-byte limit;
  inherited environment below 1 MiB and at most 8192 entries; jq scalar
  projection below 65536 bytes; argv below 128 entries. The orchestration
  pool is 16 MiB and reclaims per-restart allocations. Genesis is streamed,
  not bounded by the pool size. Loops have explicit large fuel bounds.
- RPC tokens use commas, space, tab, and LF. Literal URL tokens are supported;
  accidental shell globbing and `echo` escape/option interpretation are not.
  Do not rely on exported shell scratch variables G/R/RPCS/COUNT/NEXT/RPC/
  n/u/st; this implementation does not emulate their accidental side effects.
  Existing exported MIXNET/BIN/SNAP/SNAP_EVERY retain assignment behavior.
- Missing/empty snapshots start from genesis. A nonempty file must expose a
  complete 24-byte header and height at most 9223372036854775806. Truncated,
  unreadable-after-open, or overflowing headers fail closed (64/74), rather
  than reproducing `od`/shell-arithmetic accidents. Authentication remains
  the follower's job; a rejected snapshot still triggers removal/rebuild.
- No deployment/activation, production RPC, network fetch, or benchmark has
  been performed for this candidate. The local compiler/ELF, bounded offline
  native and unchanged global-meter results below apply only to this frozen
  main-943 candidate, not live main or a deployed system.

## Tests and bounded native command

Static/mock-only checks (no TL compiler or native executable):

```sh
python3 tests/mixnet/follow/bootstrap_contract.py
python3 tests/mixnet/follow/differential.py --self-test
python3 tests/mixnet/follow/check_receipt.py --self-test
```

The bootstrap mock validates exact seven-source order and the existing
`build0` stdin framing (`file bytes + LF + FS`), cold/warm/content-key cache
behavior (each source, including the canonical module, invalidates the key),
caller cwd, literal argv/TLC, and refusal to cache a failed build. Static
composition checks require the same canonical module once in production and
edge TUs, unique helper definitions, and exactly one `FL_STR` declaration.
Its output is deliberately a shell sentinel, never represented as an ELF.
The reference-only controls exercise genesis filtering across 64 KiB,
failover/whitespace/retry/exhaustion, snapshot resume/zero/empty/rejection,
finite/default/infinite counts, follower and ignored producer failures,
empty SNAP_EVERY default, and missing follower build success/failure.

Root ran the following bounded native gate once inside the existing
*sole-heavy resource supervisor*. Any rerun requires a new explicit root GO:

```sh
MF_ROOT_GO=1 timeout --signal=TERM --kill-after=5s 180s \
  /bin/sh tests/mixnet/follow/native-gate.sh \
  "$PWD/seed/tlc" "$PWD/target/mixnet-follow-gate"
```

The local guarded entry delegates to `tests/mixnet/follow/run.sh`, the same
body used by the default node CI adapter. The body frames the exact
production and edge TUs, calls actual raw-compiler
`check0` first (requires one summary with zero violations, no violation rows,
and exactly one row with zero unproven/raw sites for each of 15 shared helpers
and seven mixnet kernels; the edge TU also requires its main row). The gate
rejects malformed or duplicate function rows and any scoped trusted helper.
It builds the actual
production ELF via the production build script, builds/runs twenty-four TL edge
assertions, then compares seventeen bounded offline shell/TL fixtures. The
native differential requires ELF magic and never builds implicitly. Finally
it runs the actual global meter unchanged and hashes the compiler/TUs/ELFs.
Future source integrations require a fresh run on their exact composition.
Inspect check0 diagnostics and supervise resources and descendant cleanup
externally; scoped kernel discharge is not a whole-port proof.


## Readiness review and local native acceptance

The original authoring worktree preserves earlier receipts under
`.mixnet-follow-static/`; those remain historical mock-only evidence, not a
compiler result for the amended source. The new receipt-parser self-test
uses synthetic text only. The canonical-source update adds no mixnet policy
change. Static review found a certain checker blocker: `mf_trim` reassigned
its `@span` length parameter, which the region checker rejects (violation 60).
It now keeps the owned extent immutable and trims with a separate bounded
cursor, following the canonical trim kernel. Four extra TL assertions cover
empty/all-LF/non-LF/maximum-length inputs. The repaired source is included
in the local checker and native acceptance below; this does not extend
checked-kernel guarantees to legacy process and OS behavior.

The local receipt `artifacts/mixnet-main943-native-v1/` (outside the
repository) records PASS: both check0 summaries have zero violations; all
22 scoped production helper rows and 23 scoped edge rows have zero
unproven/raw sites. The whole production TU still reports 125 unproven
and 11 raw sites; the edge TU reports 3 unproven and 4 raw sites outside
the required scope. Actual production and edge ELF builds, all twenty-four
TL assertions, all seventeen offline shell-vs-ELF fixtures, and the unchanged
actual meter passed (checked 34.9% at the 34.9% floor, trusted table current).
The source-unchanged receipt covers 3973 paths, and root independently
confirmed descendant cleanup and lease release. Later changes are limited
to this document and the four inventory documents; runtime sources, build
scripts and test harnesses remain pinned to that receipt. Future integration
must preserve the canonical byte extensions and revalidate its composition.

The parity fixtures use external stubs, not a live node/RPC. They do not
exercise signal-driven shutdown, early consumer rejection while a producer
is blocked, syscall-failure injection, EAGAIN/short I/O, malformed snapshot
native rejection, or all possible genesis chunk splits. Existing `sys_wait`
can also report zero on non-EINTR wait errors; this port does not harden it.
The snapshot path is expected to be a regular file (opening a FIFO can
block); inherited `/proc`/ABI semantics remain outside checked kernels.
These are retained risks, not claims of full equivalence or process safety.
The default `scripts/test.sh` node-group dispatcher now includes
`mixnet_follow` explicitly in shard 2/3 and passes the raw `$TL0C` compiler,
not the file-list wrapper. Its thin `tests/node/mixnet_follow/run.sh` adapter
runs the shared test body with a 180-second timeout and temporary outputs.
It does not set or bypass `MF_ROOT_GO`: only the local entry has that guard.
The local native gate is not a remote CI execution result. No new controller,
lease, scheduler or supervisor is added.
