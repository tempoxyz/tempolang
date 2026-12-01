# tl-fuzz: LibAFL fuzzer for tempolang harnesses

A LibAFL 0.16.1 coverage-guided fuzzer for tl0 fuzz harnesses: static ELFs
built with `TL_COV=1` from `src-tl/tests/fuzz/fz_rt.tl` + a harness that defines
`fz_one(p, n)`. It talks fz_rt's AFL++ forkserver protocol (version 1), hands
test cases over the input file on the target's stdin (fz_rt offers no
shared-memory test cases; a target that does, such as tests/fs_target.c,
gets them over SysV shared memory), and maps the 262144-byte coverage map
(8-bit hit counters) from SysV shm, which the target's `_start` attaches. Its own Cargo workspace; not part of any
other.

## Build

    cd fuzz/libafl && cargo build --release      # -> target/release/tl-fuzz

## Run

    tl-fuzz --target BIN --out OUT [--corpus DIR]... [--dict FILE]...
            [--timeout-ms 1000] [--persistent] [--max-len 65536]
            [--cores 0-3] [--broker-port 1337] [--tui]
            [--schedule fast|explore|exploit|coe|lin|quad] [--mopt] [--stack-pow 3]
            [--iterations N] [--seed N] [--cmin-only] [--debug-child]
            [-- TARGET_ARGS...]

- Without `--cores`: one process, no broker. With `--cores` (LibAFL syntax:
  `0-3`, `0,2`, `2` = core #2, `all`): a broker plus one client per core,
  sharing finds over LLMP. Two runs at once need different `--broker-port`s.
- `--persistent` sets `__AFL_PERSISTENT`: fz_rt runs up to 1000 cases per child.
- `--dict` takes AFL dictionaries; make one from a harness's sources with
  `fuzz/dict-from-src.py src-tl/tests/fuzz/NAME.files -o fuzz/dict/NAME.dict`.
- `--stack-pow P`: havoc applies 2, 4, .. 2^P stacked mutations per run. The
  default 3 (LibAFL's is 7) found the C test target's nested `FUZZ!` in about
  a minute, where 7 often had not in three.
- No `--corpus` (or nothing in it runs): 8 random inputs to start from.
- `--iterations N`: stop after N fuzzer iterations per client (each takes one
  queue entry through calibration and a power-scheduled havoc stage).
- `--cmin-only`: run every `--corpus` file once and copy an afl-cmin style
  minimal set (smallest input per edge and hit-count bucket) to OUT/cmin.
- Ctrl-C (or SIGTERM) stops it; the forkserver and its children are killed and
  no SysV segments are left behind.

Example, 2 cores, persistent, with a dictionary:

    fuzz/dict-from-src.py src-tl/tests/fuzz/rlp.files -o fuzz/dict/rlp.dict
    tl-fuzz --target ./rlp_cov --corpus fuzz/corpus/rlp --dict fuzz/dict/rlp.dict             --out /tmp/rlp-out --persistent --cores 0-1

## OUT layout

    OUT/queue/<hash>            inputs that found new coverage (+ .<hash>*.metadata)
    OUT/crashes/crash-<hash>    a SIGABRT (fz_fail) or SIGILL (tl0 trap) run with new coverage
    OUT/crashes/timeout-<hash>  a run past --timeout-ms with new coverage
    OUT/cmin/                   with --cmin-only: the minimized corpus
    OUT/clients.log             with --cores --tui: the clients' output

Only solutions that add coverage are kept, so OUT/crashes holds one input per
new crashing path, not every crashing input.

## Reproduce a crash

    tl-fuzz repro --target BIN OUT/crashes/crash-*     # or a directory
    ./BIN < OUT/crashes/crash-<hash>                    # by hand; also ./BIN FILE

`repro` spawns the target with the file on stdin and no fuzzer env and prints
each file's exit code or signal (SIGABRT = property violation, SIGILL = tl0
trap) with the target's stderr; it exits 1 when any input crashed or timed out.

## Tests

`tests/fs_target.c` is a C stand-in for an fz_rt harness (same protocol,
shmem test cases, persistent mode; aborts on input starting `FUZZ!`):

    gcc -O2 -o /tmp/fs_target tests/fs_target.c
    tl-fuzz --target /tmp/fs_target --out /tmp/fs-out --timeout-ms 200 [--persistent] [--cores 0-1]
