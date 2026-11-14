#!/usr/bin/env bash
# The test runner (no Rust, no cargo): builds every src-tl program with the
# seed (seed/tlc build0) and checks the tl drivers against golden outputs
# frozen from the Rust implementation before it was deleted
# (tests/golden/<driver>.tar.gz, scripts/golden.sh; the generator,
# scripts/golden-from-rust.sh with tests/common/golden.rs, ran the Rust
# differentials of main bbe6218 and is in lane/derust3-gold's history), the
# tl0 programs of tests/tl0 against their "// expect:" headers, the
# bootstrap (scripts/bootstrap.sh), the tl test drivers in src-tl/tests
# (goldens in tests/golden-tl) and the DST mutants.
#
#   TL0C=path  the compiler (default seed/tlc)
#   ONLY=word  run only tests whose name contains word
#   VERBOSE=1  show the first differing lines of a failing golden
#   TL_HEAVY=1 also run the longer src-tl/tests/NAME.heavy lists
#   UPDATE=1   rewrite each differing golden case (tests/golden/*.tar.gz)
#              with the tl driver's output; only after a reviewed change to
#              what a driver prints
set -u
cd "$(dirname "$0")/.."
ROOT=$PWD
if [ -z "${TL0C:-}" ]; then
  TL0C=$ROOT/seed/tlc
fi
[ -x "$TL0C" ] || { echo "FAIL no compiler: TL0C=$TL0C"; exit 1; }
T=$(mktemp -d "${TMPDIR:-/tmp}/tltest.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
pass=0; fail=0; failed=""
ok() { pass=$((pass + 1)); echo "PASS $1"; }
bad() { fail=$((fail + 1)); failed="$failed $1"; echo "FAIL $1${2:+: $2}"; }
want() { [ -z "${ONLY:-}" ] || case $1 in *"$ONLY"*) return 0 ;; *) return 1 ;; esac; }

# build NAME FILE...: concatenate (each file, a newline and the 0x1c file
# separator that scopes priv items) into tl0c.
build() {
  local name=$1 f; shift
  for f in "$@"; do cat "$f"; printf '\n\034'; done > "$T/$name.src" || return 1
  "$TL0C" build0 < "$T/$name.src" > "$T/$name" 2> "$T/$name.err" || return 1
  chmod +x "$T/$name"
}

# Programs and their build lists (src-tl/), as tests/selfhost_tl0c.rs has them.
PROGRAMS='
lexer      rt.tl lex.tl lexer.tl
parse      rt.tl u256.tl lex.tl parse.tl drivers/parse.tl
check      rt.tl u256.tl lex.tl parse.tl num.tl prover.tl check.tl drivers/check.tl
gen        rt.tl u256.tl lex.tl parse.tl x86.tl gen.tl drivers/gen.tl
num        rt.tl u256.tl num.tl drivers/num.tl
prover     rt.tl u256.tl num.tl prover.tl drivers/prover.tl
x86_asm    rt.tl x86.tl drivers/x86_asm.tl
x86_elf    rt.tl elf.tl drivers/x86_elf.tl
x86_exe    rt.tl x86.tl elf.tl drivers/x86_exe.tl
interp     rt.tl u256.tl num.tl lex.tl parse.tl interp.tl drivers/interp.tl drivers/interp_main.tl
dst        rt.tl u256.tl num.tl lex.tl parse.tl interp.tl x86.tl gen.tl dst/rng.tl dst/store.tl dst/native.tl dst/modes.tl dst/steer2.tl dst/main.tl dst/stdin.tl
tl0c       rt.tl x86.tl elf.tl tl0c/lex.tl tl0c/scope.tl tl0c/parse.tl tl0c/gen.tl tl0c/safety.tl tl0c/compile.tl tl0c/main.tl
progs      rt.tl tests/lib/progs.tl drivers/progs.tl
u256       rt.tl u256.tl ../tests/drivers/u256_limbs.tl
parse_tables rt.tl u256.tl lex.tl parse.tl drivers/parse_tables.tl
oracle_replay rt.tl u256.tl lex.tl parse.tl num.tl prover.tl check.tl interp.tl sys.tl x86.tl gen.tl oracle/trc.tl oracle/native.tl oracle/replay.tl drivers/oracle_replay.tl
'
# tlc is built from src-tl/tlc.files, as the seed is.
PROGRAMS="$PROGRAMS
tlc        $(tr '\n' ' ' < src-tl/tlc.files)"
echo "$PROGRAMS" | while read -r name files; do
  [ -n "$name" ] || continue
  set --; for f in $files; do set -- "$@" "src-tl/$f"; done
  if build "$name" "$@"; then echo "PASS build $name"; else echo "FAIL build $name: $(head -c 300 "$T/$name.err")"; fi
done > "$T/builds"
while read -r line; do
  case $line in
    PASS*) ok "${line#PASS }" ;;
    FAIL*) l=${line#FAIL }; bad "${l%%:*}" "${l#*: }" ;;
  esac
done < "$T/builds"

# Golden files: tests/golden/<driver>.tar.gz (scripts/golden.sh) holds
# <driver>/<case>.in, which through the driver must give
# <case>.out (stdout then "exit N"); "#reject-error" means exit 1 with a last
# line starting "error ", "#nonzero" any nonzero exit. A case with
# <case>.args instead runs the driver with those arguments (shell words) in a
# fresh directory holding <case>.in as p.tl, stdin from <case>.stdin or
# /dev/null; its .out is stdout, "--stderr" and stderr, "--out.bin" and the
# hex of out.bin when the run left one, then "exit N".
sh scripts/golden.sh unpack "$T/golden" || bad golden "unpack failed"
for d in "$T"/golden/*/; do
  [ -d "$d" ] || continue
  drv=$(basename "$d")
  [ -x "$T/$drv" ] || { bad "golden $drv" "driver not built"; continue; }
  n=0; nbad=0; first=""
  for o in "$d"*.out; do
    c=${o%.out}; case_=$(basename "$c")
    want "golden $drv/$case_" || continue
    n=$((n + 1))
    if [ -f "$c.args" ]; then
      S=$T/case; rm -rf "$S"; mkdir -p "$S"; cp "$c.in" "$S/p.tl"
      sin=/dev/null; [ -f "$c.stdin" ] && sin=$c.stdin
      read -r -a A < "$c.args"
      (cd "$S" && exec "$T/$drv" "${A[@]}") < "$sin" > "$T/got" 2> "$T/err"
      code=$?
      { echo "--stderr"; cat "$T/err"
        if [ -f "$S/out.bin" ]; then echo "--out.bin"; od -An -tx1 -v "$S/out.bin" | tr -d ' \n'; echo; fi
      } >> "$T/got"
    else
      { "$T/$drv" < "$c.in" > "$T/got"; } 2> /dev/null
      code=$?
    fi
    exp=$(head -c 32 "$o" | tr -d '\0')
    case $exp in
      "#reject-error"*) [ $code = 1 ] && tail -n 1 "$T/got" | grep -q '^error ' ;;
      "#nonzero"*) [ $code != 0 ] ;;
      *) printf 'exit %s\n' "$code" >> "$T/got"; cmp -s "$T/got" "$o" ;;
    esac || {
      nbad=$((nbad + 1)); first="$first $case_"
      [ -z "${VERBOSE:-}" ] || diff "$o" "$T/got" | head -5
      case $exp in "#"*) ;; *) [ -z "${UPDATE:-}" ] || { cp "$T/got" "$o"; refrozen=1; } ;; esac
    }
  done
  [ $n = 0 ] && continue
  if [ $nbad = 0 ]; then ok "golden $drv ($n cases)"; else bad "golden $drv" "$nbad of $n differ:$(echo $first | cut -c1-300)"; fi
done
if [ -n "${refrozen:-}" ]; then
  sh scripts/golden.sh pack "$T/golden" > /dev/null && echo "UPDATE: refroze the differing golden cases from the tl drivers"
fi

# tl0 programs: tests/tl0/*.tl with "// expect:" headers (exit N, stdout "..",
# stdin "..", args .., trap, reject).
for f in tests/tl0/*.tl; do
  [ -f "$f" ] || continue
  name=tl0/$(basename "$f" .tl)
  want "$name" || continue
  exp_exit=0; exp_out=; has_out=0; stdin=; args=; mode=run
  while IFS= read -r line; do
    case $line in
      "// expect: exit "*) exp_exit=${line#// expect: exit } ;;
      "// expect: trap"*) mode=trap ;;
      "// expect: reject"*) mode=reject ;;
      "// expect: args "*) args=${line#// expect: args } ;;
      "// expect: stdout "*) has_out=1; exp_out=${line#// expect: stdout }; exp_out=${exp_out#\"}; exp_out=${exp_out%\"} ;;
      "// expect: stdin "*) stdin=${line#// expect: stdin }; stdin=${stdin#\"}; stdin=${stdin%\"} ;;
    esac
  done < "$f"
  b=tl0_$(basename "$f" .tl)
  if build "$b" "$f"; then
    [ $mode = reject ] && { bad "$name" "compiled, expected reject"; continue; }
  else
    [ $mode = reject ] && { ok "$name"; continue; }
    bad "$name" "compile failed: $(head -c 200 "$T/$b.err")"; continue
  fi
  printf '%b' "$stdin" > "$T/stdin"
  # shellcheck disable=SC2086
  { (cd "$T" && exec "./$b" $args) < "$T/stdin" > "$T/out"; } 2> /dev/null
  code=$?
  if [ $mode = trap ]; then
    [ $code = 132 ] && ok "$name" || bad "$name" "exit $code, expected SIGILL (132)"
    continue
  fi
  [ "$code" = "$exp_exit" ] || { bad "$name" "exit $code, expected $exp_exit"; continue; }
  if [ $has_out = 1 ]; then
    printf '%b' "$exp_out" > "$T/exp"
    cmp -s "$T/out" "$T/exp" || { bad "$name" "stdout differs"; continue; }
  fi
  ok "$name"
done

# Bootstrap: seed builds tl0c, tl0c builds itself, both equal seed/tlc.
if [ -f scripts/bootstrap.sh ] && want bootstrap; then
  if bash scripts/bootstrap.sh > "$T/boot" 2>&1; then ok bootstrap; else bad bootstrap "$(tail -n 3 "$T/boot")"; fi
fi

# HOOK: tl test drivers in src-tl/tests/. Each src-tl/tests/NAME.files (one
# build list, paths relative to src-tl/) builds NAME; src-tl/tests/NAME.run
# then lists its runs, one per line ("#" lines are comments):
#
#   ARGS                 passes when it exits 0
#   ARGS => FILE         and its stdout equals FILE (relative to the root)
#   ARGS => sha256 HEX   and its stdout's sha256 is HEX
#
# "!N ARGS ..." expects exit N instead of 0, and compares stdout followed by
# stderr. ARGS may end with "< FILE" (relative to the root): FILE on stdin, else
# /dev/null.
# ARGS is shell words, expanded with $ROOT (the checkout) and $B (the
# directory of the programs built above, such as $B/check and $B/tlc).
# Without NAME.run, NAME runs once with no arguments. TL_HEAVY=1 also runs
# the lines of NAME.heavy (longer runs, same format).
B=$T
for fl in src-tl/tests/*.files; do
  [ -f "$fl" ] || continue
  nm=$(basename "$fl" .files)
  want "tests/$nm" || continue
  set --; for f in $(cat "$fl"); do set -- "$@" "src-tl/$f"; done
  if ! build "t_$nm" "$@"; then bad "tests/$nm" "build: $(head -c 200 "$T/t_$nm.err")"; continue; fi
  runs=src-tl/tests/$nm.run
  { if [ -f "$runs" ]; then cat "$runs"; else echo; fi
    if [ -n "${TL_HEAVY:-}" ] && [ -f "src-tl/tests/$nm.heavy" ]; then cat "src-tl/tests/$nm.heavy"; fi
  } > "$T/t_$nm.runs"
  while IFS= read -r line <&3; do
    case $line in "#"*) continue ;; esac
    want_code=0
    case $line in "!"*) want_code=${line%% *}; want_code=${want_code#!}; line=${line#* } ;; esac
    args=${line%%=>*}; gold=
    [ "$args" = "$line" ] || gold=${line#*=> }
    label="tests/$nm${args:+ $(echo $args)}"
    # shellcheck disable=SC2086
    inp=/dev/null
    case $args in *" < "*) inp=$ROOT/$(echo ${args##*< }); args=${args% < *} ;; esac
    eval "set -- $args"
    (cd "$ROOT" && exec "$T/t_$nm" "$@") > "$T/t_$nm.out" 2> "$T/t_$nm.err2" < "$inp"
    code=$?
    [ $want_code = 0 ] || cat "$T/t_$nm.err2" >> "$T/t_$nm.out"
    if [ $code != $want_code ]; then
      bad "$label" "exit $code: $(tail -n 3 "$T/t_$nm.out" "$T/t_$nm.err2" | tr '\n' ' ' | cut -c1-300)"; continue
    fi
    case $gold in
      "") ok "$label" ;;
      "sha256 "*) h=$(sha256sum < "$T/t_$nm.out" | cut -d' ' -f1)
        if [ "$h" = "${gold#sha256 }" ]; then ok "$label"; else bad "$label" "stdout sha256 $h"; fi ;;
      *) if cmp -s "$T/t_$nm.out" "$gold"; then ok "$label"; else
           bad "$label" "stdout differs from $gold"; [ -z "${VERBOSE:-}" ] || diff "$gold" "$T/t_$nm.out" | head -5; fi ;;
    esac
  done 3< "$T/t_$nm.runs"
done

# DST mutants (tests/dst.rs's): the DST must catch a code generator bug.
# Each builds src-tl/tests/dst.files with gen.tl edited (perl -0pe EXPR) and
# needs exit 1 with PATTERN in stdout.
mutant() { # name expr args input pattern
  want "mutant/$1" || return 0
  perl -0pe "$2" src-tl/gen.tl > "$T/gen_$1.tl"
  cmp -s src-tl/gen.tl "$T/gen_$1.tl" && { bad "mutant/$1" "edit did not apply"; return; }
  local nm=$1 args=$3 inp=$4 pat=$5 f
  set --; for f in $(cat src-tl/tests/dst.files); do
    if [ "$f" = gen.tl ]; then set -- "$@" "$T/gen_$nm.tl"; else set -- "$@" "src-tl/$f"; fi
  done
  build "m_$nm" "$@" || { bad "mutant/$nm" "build: $(head -c 200 "$T/m_$nm.err")"; return; }
  # shellcheck disable=SC2086
  "$T/m_$nm" $args < "$inp" > "$T/m_$nm.out" 2> /dev/null
  local code=$?
  if [ $code = 1 ] && grep -q "$pat" "$T/m_$nm.out"; then ok "mutant/$nm"; else bad "mutant/$nm" "exit $code: $(head -c 200 "$T/m_$nm.out")"; fi
}
if [ -f src-tl/tests/dst.files ]; then
  # Frame slots not zeroed: a let in a skipped branch reads stale stack.
  mutant stale 's/    if op_nl\[o\] != 0 \{
        asm_xor_eax_eax\(\);/    if 0 {
        asm_xor_eax_eax();/' "1 1 5000" tests/dst/stale.tl "cells differ after op f"
  # Only three of four limbs copied back.
  mutant limbs 's/while i < 4 fuel 4 \{
        if kind == G_FRAME \{/while i < 3 fuel 4 {
        if kind == G_FRAME {/' "0x5eed0001 1 1000" examples/tip20_core.tl "^DST FAILURE seed=0x5eed0001 op#"
fi

# HOOK: translation validation (lane backend's scripts/tv.sh: every op of
# examples, tests/*.tl and tests/golden/gen/*.in, gen.tl's code against the
# tl0 interpreter), when present.
if [ -f scripts/tv.sh ] && want tv; then
  if TL0C="$TL0C" bash scripts/tv.sh > "$T/tv" 2>&1; then ok tv; else bad tv "$(tail -n 3 "$T/tv")"; fi
fi

# HOOK: the tl-ledger language tests (scripts/lang2-test.sh: tests/lang2
# against tests/golden-tl/lang2; FEES=1 adds the long fees programs).
if [ -f scripts/lang2-test.sh ] && want lang2; then
  if TL0C="$TL0C" OUT="$T/lang2" bash scripts/lang2-test.sh > "$T/lang2.log" 2>&1; then ok "lang2 ($(tail -n 1 "$T/lang2.log"))"; else bad lang2 "$(grep FAIL "$T/lang2.log" | head -5 | tr '\n' ' ') $(tail -n 1 "$T/lang2.log")"; fi
fi

# tl-exec against the vendored GeneralStateTests subset (tests/evm/run.sh):
# every case must pass.
if [ -f tests/evm/run.sh ] && want evm; then
  TL0C="$TL0C" JOBS=2 OUT="$T/evm" bash tests/evm/run.sh > "$T/evm.log" 2>&1
  tot=$(grep '^TOTAL' "$T/evm.log" | sed 's/ (details.*//')
  if echo "$tot" | awk '{ split($3, a, "/"); exit !(a[2] > 0 && a[1] == a[2] && NF == 4) }'; then ok "evm ($tot)"; else bad evm "${tot:-no TOTAL line}: $(grep -m3 '^FAIL' "$T/evm/cases.txt" 2>/dev/null | tr '\n' ' ')"; fi
fi

# tl-exec's block importer against the vendored EEST blockchain tests subset
# (tests/evm/blocktest.sh smoke): every test passes and every mutant of its
# last block is rejected (or accepted, for the valid ones).
if [ -f tests/evm/blocktest.sh ] && want evm-bc; then
  if TL0C="$TL0C" JOBS=2 OUT="$T/evm-bc" bash tests/evm/blocktest.sh smoke > "$T/evm-bc.log" 2>&1; then ok "evm-bc ($(grep '^EEST-BC TOTAL' "$T/evm-bc.log" | sed 's/^EEST-BC TOTAL //; s/ (details.*//'))"; else bad evm-bc "$(grep -m3 '^FAIL\|^BROKEN\|^no test' "$T/evm-bc.log" | tr '\n' ' ') $(grep '^EEST-BC TOTAL' "$T/evm-bc.log")"; fi
fi

# The oracle's gate (tests/oracle/run.sh): every trace of tests/oracle
# replayed on interp.tl and on native code, the trace mutator and the
# planted bugs of tests/oracle/mutants.txt.
if [ -f tests/oracle/run.sh ] && want oracle; then
  if TL0C="$TL0C" bash tests/oracle/run.sh > "$T/oracle" 2>&1; then ok "oracle ($(grep -c '^PASS' "$T/oracle") checks)"; else bad oracle "$(grep '^FAIL' "$T/oracle" | head -n 3)"; fi
fi

# The node's offline import checks over the pinned chain vectors
# (tests/node/run.sh; summaries must equal tests/node/expected.txt).
if [ -f tests/node/run.sh ] && want node; then
  if TL0C="$TL0C" sh tests/node/run.sh tests/crypto/tlc.sh > "$T/node.log" 2>&1; then ok "node ($(tail -n 1 "$T/node.log"))"; else bad node "$(tail -n 3 "$T/node.log" | tr '\n' ' ')"; fi
fi

# The node's groups (tests/node/<group>/run.sh): chain vectors per area, a
# T15 devnet from genesis through the live follower (devnet), the
# TIP-20 precompile against the tl0 interpreter (pc), the DEX precompile
# against chain receipts (pc/dex) and P-384 vectors (pc/p384.sh).
for g in ca chan devnet dkg fee fin keychain paths state state_full pc pc/dex pc/p384; do
  case $g in
    pc) set -- env TLC="$ROOT/tests/crypto/tlc.sh" sh tests/node/pc/run.sh ;;
    pc/p384) set -- sh tests/node/pc/p384.sh "$ROOT/tests/crypto/tlc.sh" ;;
    *) set -- sh "tests/node/$g/run.sh" "$ROOT/tests/crypto/tlc.sh" ;;
  esac
  [ -d "tests/node/${g%/p384}" ] && want "node/$g" || continue
  l="$T/node_$(echo "$g" | tr / _).log"
  if TL0C="$TL0C" "$@" > "$l" 2>&1; then ok "node/$g ($(tail -n 1 "$l"))"; else bad "node/$g" "$(tail -n 3 "$l" | tr '\n' ' ')"; fi
done

# tl-store (tests/store/run.sh, built by the seed through tests/store/tlc,
# no cargo): the trie, RLP and genesis vectors, the recorded alloy-trie
# roots, the trie, state, trie_db and KV crash DSTs with their canaries and
# mutants. The KV crash DST runs 40 seeds here, its default 200 with
# TL_HEAVY=1 (STORE_KV_DST="seeds ops" overrides).
if [ -f tests/store/run.sh ] && want store; then
  kvd=${STORE_KV_DST:-40 2000}
  [ -z "${TL_HEAVY:-}" ] || kvd=${STORE_KV_DST:-200 2000}
  if TL0C="$TL0C" ORACLE=off JOBS=2 KV_DST="$kvd" sh tests/store/run.sh > "$T/store" 2>&1; then
    ok "store ($(grep -c -E ' ok| caught|: ok$|ok$' "$T/store") checks)"
  else
    bad store "$(grep -E 'FAIL|crashed' "$T/store" | head -n 3 | tr '\n' ' ')"
  fi
fi

# The full-state validator offline (tests/node/val_full/run.sh): usage exit,
# catch-up over 200 pinned devnet blocks, its canaries and propose_match.
if [ -f tests/node/val_full/run.sh ] && want val_full; then
  if TL0C="$TL0C" sh tests/node/val_full/run.sh "$TL0C" > "$T/val_full.log" 2>&1; then ok "val_full"; else bad val_full "$(tail -n 3 "$T/val_full.log" | tr '\n' ' ')"; fi
fi

# Catch-up over the resolver (tests/node/sync_bench/run.sh): the node at
# genesis fetches the 200 blocks from 4 loopback tl peers by the parent walk
# and by the Finalized window, then with one peer serving corrupt
# finalizations.
if [ -f tests/node/sync_bench/run.sh ] && want sync_bench; then
  if sh tests/node/sync_bench/run.sh "$TL0C" > "$T/sync_bench.log" 2>&1; then ok "sync_bench ($(grep -c '^sync_bench mode' "$T/sync_bench.log") runs)"; else bad sync_bench "$(tail -n 3 "$T/sync_bench.log" | tr '\n' ' ')"; fi
fi

# The live follower's finality through a descendant's certificate
# (tests/node/fin/follow.sh): pinned devnet and presto streams with heights
# lacking their own certificate, and its canaries.
if [ -f tests/node/fin/follow.sh ] && want fin_follow; then
  if TL0C="$TL0C" BIN= sh tests/node/fin/follow.sh tests/crypto/tlc.sh > "$T/fin_follow.log" 2>&1; then ok "fin_follow"; else bad fin_follow "$(tail -n 3 "$T/fin_follow.log" | tr '\n' ' ')"; fi
fi

echo "summary: $pass passed, $fail failed"
[ $fail = 0 ] || { echo "failed:$failed"; exit 1; }
