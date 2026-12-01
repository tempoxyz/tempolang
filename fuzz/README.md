# Fuzzing tempolang

Coverage-guided fuzzing of tl0 code with LibAFL, using instrumentation that
tl0c's own x86-64 code generator emits (there is no LLVM in the build, so
the "pass" lives in the compiler: `src-tl/tl0c/san.tl`).

```
scripts/fuzz-build.sh rlp                 # target/fuzz/rlp{,.cov,.asan,.dict}
fuzz/libafl/target/release/tl-fuzz --target target/fuzz/rlp.cov \
    --corpus fuzz/corpus/rlp --dict target/fuzz/rlp.dict --out out/rlp --cores 0-3
target/fuzz/rlp out/rlp/crashes/<id>      # reproduce on the plain build
```

The compiler must know `TL_COV` / `TL_ASAN`: build tlc from this tree
(`scripts/build0.sh -o tlc $(sed 's|^|src-tl/|' src-tl/tlc.files)`, or
`scripts/bootstrap.sh --update`) and pass it as `TL0C=`. Without either
variable the compiler's output is byte-identical to before.

## Instrumentation (`tlc build0` environment)

| Variable | What the ELF gets |
|---|---|
| `TL_COV=1` | An 8-bit hit counter on every function entry, then arm, else arm (an else is made for an if without one, so the if's critical edge has its own counter), loop body and loop exit. IDs are assigned 1, 2, … in code order: collision-free, like AFL++ PCGUARD/LTO rather than hashed `prev ^ cur` edges. Each counter is `add byte [map+id],1; adc byte [map+id],0` (NeverZero), no registers; the map is a fixed 256 KiB at 0x0f000000 that `_start` maps. `ct_` (constant-time) functions get none. |
| `TL_ASAN=1` | ASan-style shadow memory (1 byte per 8, at `0x1000_0000_0000 + addr/8`, reserved with `MAP_NORESERVE`). Every raw access (`load8/32/64`, `store8/32/64/64_nt`, `vcopy/vzero/viszero/veq`) calls a check first; a 32-byte poisoned redzone follows each global and each `arena_alloc` (plus 256 bytes of the not-yet-allocated arena). A bad access prints `==TLSAN== invalid R/W of size … at … (shadow …)` and aborts (SIGABRT). |
| `TL_ASAN=2` | As 1, and the compiler prints the globals' layout (`addr size name`) on stderr, to map a report's address to a global. |

ASan exemptions (ASan's `no_sanitize_address`) are listed in `san.tl`
(`ts_nosan_s`): today only the secp256k1 JIT's `kj_word`/`kj_find`, which
read across a global boundary on purpose (it finds a table through the
8-byte anchor laid out just before it) and check what they read.

## Runtime and harnesses (`src-tl/tests/fuzz/`)

- `fz_rt.tl`: `main`, the AFL++ forkserver protocol v1 over fds 198/199
  (what LibAFL 0.16 and afl-fuzz 4.20+ speak), test cases on stdin (the
  fuzzer's input file, read from its start each case: fz_rt does not offer
  shared-memory test cases, so the fuzzer writes each case to that file),
  persistent mode (`__AFL_PERSISTENT`, 1000 cases per child). Run by hand it
  reads a file (`argv[1]`, found in /proc/self/cmdline) or stdin. A harness
  defines `@span(p, n) @pre(n <= 1048576) fn fz_one(p: u64, n: u64) -> u64`
  and calls `fz_fail(code)` when a property fails (SIGABRT); a tl0 trap is
  SIGILL. The coverage map is not fz_rt's: under `TL_COV` the compiler's
  `_start` maps it and, when `__AFL_SHM_ID` is set, attaches the fuzzer's
  segment over it (`shmat(id, 0x0f000000, SHM_REMAP)`, san.tl
  ts_start_attach) before `main`.
- `zalloc.tl`: a Zig-DebugAllocator-style allocator for code that frees:
  double free, invalid free, wrong-size free, use after free (freed memory
  poisoned under `TL_ASAN`, never reused, filled with `0xaa`), new memory
  filled with `0xaa` (Zig's undefined), leak report (`za_leaks`), and
  ASan's manual poisoning (`za_poison` / `za_unpoison`) for pools with their
  own free lists.
- Harnesses are checked test code: every function passes the checker as
  other code under src-tl/tests does (spans on the input and buffers,
  bounded loops, typed syscalls, guarded indices). Two functions stay
  `@trusted`, each with its reason: asan_selftest.tl's `as_bad` (the
  out-of-bounds accesses TL_ASAN must report, wrong on purpose) and
  zalloc.tl's `za_shadow` (writes TL_ASAN's shadow, a fixed mapping no span
  names). json.tl reads hex nodes through lib/json_span.tl's `j_hex_span`
  (an m-byte span, m checked against `j_hex_len`) and looks keys up through
  node/rpc_json_key.tl's `rq_getn` (rq_get's walk with a key span: a
  `@cstr` key is proven only for constant strings); the node builds link
  neither file.
  Harnesses (`NAME.tl` + `NAME.files`, seeds in `fuzz/corpus/NAME`,
  dictionaries in `fuzz/dict/NAME.dict`), each checking round trips
  (decode → encode → decode, byte-exact for canonical codecs), the
  structure-aware direction (value → encode → decode) and differentials
  against an independent reference:

| Target | Code under test |
|---|---|
| `rlp` | `rlp.tl` (rlp_check/_at, rlp_hdr, typed readers, span writers) and `node/rlp.tl` against a reference parser |
| `rlp_diff` | value generator through both RLP encoders, typed read-back, truncation/extension, the node encoder's fault injection |
| `hex` | `node/hex.tl` and `node/vectors.tl` get_hex |
| `snappy` | `net/snappy.tl` compress/decompress |
| `cons_codec` | `consensus/codec.tl` votes and certificates against a reference decoder |
| `node_codec` | `node/codec.tl` RLP trees, dec_field fast vs strict, every schema struct, transactions, lazy vs eager tx lists, `node/enc_bnd.tl`, signatures |
| `bls_codec` | `crypto/bls12381_codec.tl` G1/G2 compress/decompress, flags, infinity, subgroup |
| `tx` | `node/codec.tl` + `node/tempo.tl` EIP-2718 and Tempo 0x76 transactions, signing payloads, `node/rpc_tx.tl` JSON |
| `abi` | `node/pc_abi.tl` precompile calldata checks against a reference ABI checker/encoder |
| `json` | `lib/json.tl` and `node/rpc_json.tl` |
| `asan_selftest`, `zalloc_selftest`, `smoke` | self-tests of the instrumentation and the runtime |

## Driver (`fuzz/libafl`)

See `fuzz/libafl/README.md`. ForkserverExecutor over SysV shared memory
(map 262,144 bytes), hit-count edge feedback plus time, crash/timeout
objectives deduplicated by coverage, a power schedule with calibration,
havoc + token mutations (the harness dictionary plus constants and strings
pulled from the sources by `fuzz/dict-from-src.py`), multi-core through
LibAFL's Launcher.
