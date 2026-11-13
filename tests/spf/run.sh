#!/usr/bin/env bash
# SPF fixture runner (docs/spf/DESIGN.md, Fixtures and tests).
#   tests/spf/run.sh [NAME_GLOB]      default: every fixture (tests/spf/fixtures/ or fixtures.tar.xz)
# Builds the core with stage0 (src-tl/spf/build.d/*.list + drivers/spf_main.tl), runs
# tests/spf/purity.sh, then runs every fixture through the binary and compares its stdout
# with <name>.expected byte for byte. Prints each mismatch (name, expected, actual) and
# 'spf: N/M fixtures pass'; exits 1 on any mismatch or build / purity failure.
# Environment:
#   TLC=path        stage0 compiler (default target/release/tlc, built with cargo -j2 if missing)
#   JOBS=2          fixtures in parallel     TIMEOUT=120   seconds per fixture
#   OUT=dir         keep the binary and per-fixture outputs (default a fresh mktemp dir)
#   PREBUILT=path   use this spf binary instead of building one
# While another lane's seam file is not in build.d, its src-tl/spf/drivers/stub_<seam>.tl
# is linked after the core (tests/spf/files.sh --stubs); stubs never enter the core lists.
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
JOBS=${JOBS:-2}
TIMEOUT=${TIMEOUT:-120}
OUT=${OUT:-$(mktemp -d /tmp/spf-run.XXXXXX)}
mkdir -p "$OUT/res"
if [ -z "${TLC:-}" ]; then
    TLC=$root/target/release/tlc
    [ -x "$TLC" ] || cargo build --release --bin tlc -j2 >&2 || { echo "spf: cannot build tlc" >&2; exit 1; }
fi
BIN=$OUT/spf
if [ -n "${PREBUILT:-}" ]; then
    cp "$PREBUILT" "$BIN"
else
    if ! "$TLC" build0 $(tests/spf/files.sh --stubs src-tl/spf/drivers/spf_main.tl) -o "$BIN" > "$OUT/build.log" 2>&1; then
        echo "spf: build FAILED"; cat "$OUT/build.log"; echo "spf: 0/0 fixtures pass"; exit 1
    fi
fi
if ! tests/spf/purity.sh; then
    echo "spf: purity FAILED"; exit 1
fi
# Unit checks of the driver+assembly lane (fast): assemble.tl's ordered trie root against
# tl-store's mpt.tl, and sa_assemble against TempoBlockAssembler vectors (header.tl encodes).
unit_fail=0
U=src-tl/spf
ub() { "$TLC" build0 "$@" > "$OUT/unit.log" 2>&1; }
if ub src-tl/rt.tl $U/out.tl src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/crypto/sha256.tl \
      src-tl/rlp.tl src-tl/store/mpt.tl $U/assemble.tl $U/spf.tl $U/drivers/stub_input.tl $U/drivers/stub_header.tl \
      $U/drivers/stub_zone_db.tl $U/drivers/stub_tempo_db.tl $U/drivers/spf_t_assemble.tl -o "$OUT/t_root" \
   && "$OUT/t_root" > "$OUT/t_root.out"; then :; else echo "spf unit: ordered root FAILED"; cat "$OUT/unit.log" "$OUT/t_root.out" 2>/dev/null | tail -20; unit_fail=1; fi
if [ -f $U/header.tl ] && [ -f $U/rlp.tl ]; then
    if ub src-tl/rt.tl $U/out.tl src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/crypto/sha256.tl \
          src-tl/crypto/sha512.tl src-tl/crypto/ed25519.tl src-tl/rlp.tl $U/rlp.tl $U/header.tl $U/assemble.tl $U/spf.tl \
          $U/drivers/stub_zone_db.tl $U/drivers/stub_tempo_db.tl $U/drivers/spf_t_assemble_vec.tl -o "$OUT/t_asm" \
       && "$OUT/t_asm" < $U/drivers/spf_t_assemble_vec.bin > "$OUT/t_asm.out"; then :; else echo "spf unit: assembler vectors FAILED"; cat "$OUT/unit.log" "$OUT/t_asm.out" 2>/dev/null | tail -20; unit_fail=1; fi
fi
[ $unit_fail = 0 ] && echo "spf unit: ok"
# Fixtures: tests/spf/fixtures/ when present (fresh oracle output), else the committed
# tests/spf/fixtures.tar.xz (tests/spf/pack-fixtures.sh), unpacked into $OUT.
FX=tests/spf/fixtures
if [ ! -d "$FX" ]; then
    tar -xJf tests/spf/fixtures.tar.xz -C "$OUT" || { echo "spf: cannot unpack fixtures" >&2; exit 1; }
    FX=$OUT/fixtures
fi
glob=${1:-*}
shopt -s nullglob
fx=("$FX"/$glob.spfw)
M=${#fx[@]}
one() {
    local f=$1 name exp act st
    name=$(basename "$f" .spfw)
    exp=$FX/$name.expected
    if timeout "$TIMEOUT" "$BIN" < "$f" > "$OUT/res/$name.out" 2> "$OUT/res/$name.err"; then st=0; else st=$?; fi
    if [ -f "$exp" ] && [ $st = 0 ] && cmp -s "$exp" "$OUT/res/$name.out"; then
        echo pass > "$OUT/res/$name.res"
    else
        {
            echo "FAIL $name (exit $st)"
            echo "  expected: $(cat "$exp" 2>/dev/null || echo '<missing .expected>')"
            echo "  actual:   $(head -c 400 "$OUT/res/$name.out")"
        } > "$OUT/res/$name.res"
    fi
}
export -f one
export BIN OUT TIMEOUT FX
if [ $M -gt 0 ]; then
    printf '%s\n' "${fx[@]}" | xargs -P "$JOBS" -I{} bash -c 'one "$1"' _ {}
fi
N=0
for f in "${fx[@]}"; do
    name=$(basename "$f" .spfw)
    if [ "$(cat "$OUT/res/$name.res")" = pass ]; then N=$((N + 1)); else cat "$OUT/res/$name.res"; fi
done
echo "spf: $N/$M fixtures pass"
[ $N = $M ] && [ $unit_fail = 0 ] || exit 1
exit 0
