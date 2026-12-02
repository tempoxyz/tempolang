#!/bin/sh
# Link the xe validator's sources with a test main, as refck_xein.sh does.
# Run the hot segment before any import can initialize xe.
set -eu
cd "$(dirname "$0")/../.."
TL0C=${TL0C:-seed/tlc}
T=$(mktemp -d "${TMPDIR:-/tmp}/x3_first_hot.XXXXXX")
if [ -n "${KEEP:-}" ]; then echo "x3_first_hot: work directory $T"
else trap 'rm -rf "$T"' EXIT; fi
STATE_FILES=xe KEEP_SRC="$T/val.src" sh scripts/node-devnet/build-validator.sh true "$T/val.none"
[ "$(grep -c '^fn main() -> u64 {$' "$T/val.src")" = 1 ] ||
  { echo "x3_first_hot: expected one validator main" >&2; exit 2; }
{
  sed -e 's/^fn main() -> u64 {$/fn x3fh_vmain() -> u64 {/' -e 's|^[[:space:]]*//.*$||' "$T/val.src"
  printf '\n\034'
  cat src-tl/tests/x3_first_hot.tl
  printf '\n\034'
} > "$T/check.src"
"$TL0C" build0 < "$T/check.src" > "$T/check"
chmod +x "$T/check"
status=0
TL_XE=3 "$T/check" || status=$?
case "$status" in
  0) echo "x3_first_hot: first proposal accounted for its candidate" ;;
  1) echo "x3_first_hot: skipped the hot segment"; exit 1 ;;
  *) echo "x3_first_hot: unexpected test exit $status" >&2; exit 2 ;;
esac
