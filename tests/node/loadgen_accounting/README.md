# Loadgen application-write accounting regression

Validation: all five native cases passed at `ed1863c2fe67ffa6988af2c3953df70af1bd0fca`
with the foundation seed, both for this raw driver and an externally clock-started
driver. This is accounting correctness evidence, not a throughput result.
Run the commands below only in an authorized build/test environment.
Here “root” means the supervising task agent, not the OS superuser. Loadgen is
`src-tl/drivers/loadgen.tl`, the pre-signed transaction HTTP blaster. This test
never signs transactions or contacts a blockchain node.

## Output contract

A legacy `B <unix timestamp>` line reports per-second `sent`, `ok`, `err`, and
`wait_ms`, in that order. The final `T` line starts with the unchanged ordered
keys `sent ok err batches ms offered acked wait_ms wait_max short`. In `T`,
`sent` counts calls scheduled for writing, `batches` requests scheduled; `ok`/`err` count
response outcomes, including connection losses as errors. The parser sums `B`
`sent`/`ok`/`err` and compares each with `T`. Per-second `B sent` advances after
the request-write function returns, not before it.

New keys must appear only on `T`, appended in this exact order:

```text
wr_bytes wr_calls wr_reqs wr_txs wr_retry0 wr_retryp wr_pbytes
wr_rreqs wr_rtxs wr_preqs wr_ptxs wr_sat
```

- `wr_bytes`: bytes accepted by positive application socket `write(2)` returns,
  including HTTP headers/body and repeated prefixes; `wr_calls`: those positive
  returns, not necessarily one per request.
- `wr_reqs`/`wr_txs`: fully written positive-length requests / contained JSON-RPC
  calls. “Fully written” means all request bytes were accepted by `write(2)`.
- `wr_retry0`: failed/zero-return attempt resets with no accepted prefix;
  `wr_retryp`: resets abandoning a positive incomplete prefix; `wr_pbytes`: the
  sum of those abandoned prefix lengths. Each reset resends from byte zero.
- `wr_rreqs`/`wr_rtxs`: completed requests/calls whose write operation had any
  retry; `wr_preqs`/`wr_ptxs`: the subset whose retries abandoned a positive
  prefix. Zero-only retries must not inflate accepted bytes, completed writes,
  or partial resends.
- `wr_sat`: sticky 1 if any new unsigned 64-bit counter sum overflows and clamps
  at its maximum, otherwise 0. A 1 invalidates exact arithmetic.

These are not physical wire traffic, TCP delivery, server receipt, RPC admission,
unique submissions, or landed throughput. Server-received bytes are recorded
separately. Equality with `wr_bytes` is expected only in the complete,
no-write-retry fixtures below.

## Checks allowed without a native fixture

From the repository root:

```sh
PYTHONDONTWRITEBYTECODE=1 python3 tests/node/loadgen_accounting/check.py --self-test
python3 -c 'import ast,pathlib; ast.parse(pathlib.Path("tests/node/loadgen_accounting/check.py").read_text())'
sh -n tests/node/loadgen_accounting/run.sh
git diff --check
```

`--self-test` exercises only the output parser, HTTP request framing/response
construction, and synthetic server-record-derived expectations. It does not open
sockets, launch a compiler/driver, or exercise real syscall return values. It
rejects missing/duplicate/negative/overflowed counters, changed counter order,
changed legacy `B` fields, mismatched `B`/`T` totals, wrong request/call/byte
counts, and nonzero retries/saturation in the no-write-failure fixtures. Multiple
positive writes per request are accepted. Counter transition/overflow model
controls belong to separately maintained
`tests/node/loadgen_accounting/static_controls.py`, not this parser test;
neither kind of synthetic control proves native instrumentation.

## Native commands — authorization required

The commands below reproduce the raw-driver suite. `TLC` names an
executable bootstrap compiler: running it with `build0` reads concatenated
TempoLang source on standard input and writes an ELF executable on standard
output. `tests/crypto/tlc.sh` adapts file arguments to that interface; `TL0C`
selects its compiler, defaulting here to `TLC`. Passing file arguments directly
to the seed is wrong. `run.sh` sets `SHIPPY_REMOTE_BUILD=0` to disable remote
build delegation; it preserves installed remote/Rust wrapper settings
(`SHIPPY_REMOTE` and `CARGO_BUILD_RUSTC_WRAPPER`).

```sh
# From the repository root, AFTER the explicit native/build grant:
TLC="$PWD/seed/tlc"
sh tests/node/loadgen_accounting/run.sh "$TLC"
```

Equivalent explicit commands, also requiring authorization:

```sh
TLC="$PWD/seed/tlc"
OUT=$(mktemp -d "${TMPDIR:-/tmp}/tl-loadgen-accounting.XXXXXX")
export SHIPPY_REMOTE_BUILD=0
TL0C=${TL0C:-$TLC} sh tests/crypto/tlc.sh build0 \
  src-tl/rt.tl src-tl/drivers/loadgen.tl -o "$OUT/loadgen"
python3 tests/node/loadgen_accounting/check.py "$OUT/loadgen" --out "$OUT/results"
```

To exercise an already built driver, the minimal authorized command is
`python3 tests/node/loadgen_accounting/check.py /absolute/path/to/loadgen`.
Without `--out`, it creates and prints a fresh temporary evidence directory.
With `--out`, that directory must not exist. The wrapper retains its own build,
raw logs, and results on success or failure; it never deletes a caller's output.
The compiler invocation is not governed by the Python runner's time limits
(defined under Bounds below);
root must separately bound/authorize the build in its execution environment.

## Native fixtures and exact expectations

Each case uses one loopback listener bound to port zero, one connection at a
time, at most one outstanding request (depth 1), three calls per batch, no
rate cap (rate 0), a 2-second driver stop-new-work option, and seven finite
invalid-but-hex transaction strings. The strings are not valid Ethereum
transaction envelopes; `lg_render`, the driver’s request-rendering function, only
checks a nonempty `0x` prefix before rendering them. The fake
server decodes each complete raw HTTP request, checks JSON-RPC IDs and payloads,
and verifies batch cardinalities 3, 3, 1 and IDs 0 through 6 exactly once.

| Case | Server action after reading each full request | Legacy expectation |
| --- | --- | --- |
| `normal200` | HTTP 200; one result per observed JSON-RPC call | Every call `ok`, none `err` |
| `rpc_errors` | HTTP 200; one JSON-RPC error per observed call | None `ok`, every call `err` |
| `http_non200` | HTTP 503 with a complete response body | None `ok`, every call `err` |
| `closed` | Close without any response | None `ok`, every call `err` |
| `truncated` | Send a response with Content-Length 17 bytes longer than its body, then close | None `ok`, every call `err` |

Closing happens only after the server reads a full request. Depth 1 prevents a
new request from being written before the previous response/loss is handled.
All cases explicitly ignore SIGPIPE in the Python parent and retain that
ignored disposition in the child with `restore_signals=False`, so a failed
socket write can return an error rather than terminating the driver.

Accounting expectations come from the complete recorded raw requests, not a
configured request count: `wr_reqs` equals their count, `wr_txs` equals their
contained call count, and `wr_bytes` equals their total HTTP header-plus-body
bytes. Legacy `sent` equals that call count and `batches` that request count.
The persistent-response cases (`normal200`, `rpc_errors`, `http_non200`)
expect no write-side reset/retry: their retry/partial/resend counters must be
zero and their accepted bytes equal complete recorded request bytes.

For `closed`/`truncated`, retry counts remain observations, not exact TCP
expectations. After requiring every finite request/call to complete with no
extra or incomplete server input, the checker reconciles
`wr_bytes = complete recorded request bytes + wr_pbytes`. That equality relies
on those all-completed preconditions; it is not valid with an unresolved final
accepted prefix. Retry subset and positive-prefix bounds are checked, without
claiming to cause any retries. Every case rejects `wr_sat=1` and permits
`wr_calls` between the completed request count and accepted byte count,
inclusive: each request needs at least one positive return, each such return
accepts at least one byte. No one-write-per-request assumption is made.

Each case keeps `stdout`, `stderr`, the finite input, `request-N.http` files,
per-connection `.received` bytes (including incomplete input), and a receipt with
IDs, decoded calls, byte counts, counters, and child/server cleanup status. A
suite `summary.json` reports success or the first failure. Check the failed
case's receipt as well: failed cases are not appended as passing summary rows.

## Bounds, ownership, and noncoverage

Native cases have a 5-second work deadline, the suite a 40-second work deadline,
and socket operations a 0.1-second timeout. Cleanup can add two 0.5-second
child waits; an exceptional double-close path can attempt two 1-second
server-thread joins after the deadline. Input is capped at 131072 bytes and
eight complete requests. Timeouts fail; no retries of a case
or alternate service/port occur. The driver's own seconds option is 2, but does
not bound response drain or a blocking write; the outer deadline does.

Only the directly owned non-forking loadgen PID is terminated/killed/reaped;
its session is created by this runner. No process-group search, broad kill,
unrelated listener cleanup, or external service shutdown occurs. Signal
handlers record cancellation so repeated INT/TERM cannot interrupt cleanup.
Cleanup errors fail the receipt. This relies on the reviewed driver remaining
non-forking and the OS completing ordinary socket/process operations; SIGKILL,
host death, uninterruptible kernel states, and inherited changes to that driver
are outside the cooperative cleanup guarantee.

A fake HTTP server cannot deterministically control the client's `write(2)`
returns. These cases do **not** prove zero-return retry, partial-prefix retry,
repeated-prefix resend, retry subset, saturation, or write-loop exhaustion
branches. No such native coverage is claimed. There is no optional reset stress
case pretending to fill that gap. Synthetic controls elsewhere model those
branches; a future deterministic syscall-level facility would be needed for
native branch coverage.

`.received` records actual bytes read by this fake server, not accepted writes.
The native checks reject `wr_sat=1`; the close/truncated byte reconciliation
above does not treat server receipt as proof of accepted abandoned prefixes.

The parser preserves the legacy final `T` prefix and `B` schema and requires the
new keys appended only to `T`. It does not establish unchanged pacing. In the
uninstrumented driver at commit `6b2933376dd1b303cafd7ad07e310ba12b517264`, the
main loop increments its cumulative local `sent` before `lg_write` (the
socket-write function), unlike per-second `lg_ssent`, which advances afterward.
The loop gates a whole
batch against elapsed milliseconds, and polls for 1 ms when rate-limited or
1000 ms otherwise. These are source-reading observations, not timing results;
no per-call timing/logging or scheduling change is proposed by this harness.
