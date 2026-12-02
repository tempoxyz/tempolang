#!/bin/sh
# xe_cdprop: the hot record's calldata offset (src-tl/tests/xe_cdprop.tl)
# built over a STATE_FILES=xe validator's own source, as tests/xe/
# refck_xein.sh builds its check (scripts/node-devnet/build-validator.sh
# writes the source, its main is renamed and the driver appended), so the
# front worker's walk, admission's verdict flags, the sealer's memo slice and
# the node's codec are the validator's. Runs: random 0x76 transfer and
# transferWithMemo transactions over every RLP length class around the call's
# input, three seeds. Canaries (each must exit 1): admission's old flag mask
# (0xfffefffb: it cleared the offset's low bit) and the front worker packing
# the offset one byte late.
#   tests/xe/cdprop.sh        env: TL0C (default seed/tlc), KEEP=1
set -u
cd "$(dirname "$0")/../.."
TL0C=${TL0C:-seed/tlc}
case $TL0C in /*) ;; *) TL0C=$(pwd)/$TL0C ;; esac
T=$(mktemp -d "${TMPDIR:-/tmp}/xe_cdprop.XXXXXX")
[ -n "${KEEP:-}" ] && echo "xe_cdprop: work directory $T" || trap 'rm -rf "$T"' EXIT INT TERM
STATE_FILES=xe KEEP_SRC="$T/val.src" sh scripts/node-devnet/build-validator.sh true "$T/val.none" > "$T/val.log" 2>&1 ||
  { echo "xe_cdprop: FAIL the validator's source: $(tail -n 2 "$T/val.log" | tr '\n' ' ')"; exit 1; }
n=$(grep -c '^fn main() -> u64 {$' "$T/val.src")
[ "$n" = 1 ] || { echo "xe_cdprop: FAIL the validator's source has $n mains"; exit 1; }
# build NAME [SED]: the validator's source (edited by SED), then the driver
build() {
  { if [ -n "${2:-}" ]; then sed "$2" "$T/val.src"; else cat "$T/val.src"; fi | sed 's/^fn main() -> u64 {$/fn xcp_vmain() -> u64 {/'; printf '\n\034'
    sed 's|^[[:space:]]*//.*$||' src-tl/tests/xe_cdprop.tl; printf '\n\034'; } > "$T/$1.src"
  if [ -n "${2:-}" ] && cmp -s "$T/$1.src" "$T/xe_cdprop.src"; then echo "xe_cdprop: FAIL canary $1: the edit did not apply"; return 1; fi
  if ! "$TL0C" build0 < "$T/$1.src" > "$T/$1" 2> "$T/$1.log"; then
    e=$(grep -m1 '^tl0c: error' "$T/$1.log")
    ln=$(echo "$e" | sed -n 's/^tl0c: error [0-9]* line \([0-9]*\).*/\1/p')
    echo "xe_cdprop: FAIL build $1: ${e:-$(tail -n 2 "$T/$1.log" | tr '\n' ' ')}: $(sed -n "${ln:-0}p" "$T/$1.src" | cut -c1-160)"; return 1
  fi
  chmod +x "$T/$1"
}
fail=0
build xe_cdprop || exit 1
for a in "1 20000" "2 20000" "3 100000"; do
  # shellcheck disable=SC2086
  if "$T/xe_cdprop" $a > "$T/out" 2>&1; then echo "ok   xe_cdprop $a: $(tail -n 1 "$T/out" | cut -c1-260)"
  else echo "FAIL xe_cdprop $a: exit $?"; sed 's/^/  /' "$T/out" | head -n 12; fail=1; fi
done
# canary NAME SED: the validator's source edited by SED must fail (exit 1)
canary() {
  build "$1" "$2" || { fail=1; return; }
  "$T/$1" 1 20000 > "$T/$1.out" 2>&1; c=$?
  if [ "$c" = 1 ]; then echo "ok   canary $1 caught: $(head -n 1 "$T/$1.out" | cut -c1-120)"; else echo "FAIL canary $1: exit $c, want 1"; fail=1; fi
}
canary admmask 's/^const XAD_FLKEEP = 4294902011;/const XAD_FLKEEP = 4294901755;/'
canary feoff 's/(ino << XR_CD_SHIFT)/((ino + 1) << XR_CD_SHIFT)/'
[ $fail = 0 ] && echo "xe_cdprop: ok"
exit $fail
