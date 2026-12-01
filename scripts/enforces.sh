#!/bin/sh
# docs/ENFORCES.md, what the compiler enforces, generated from docs/BUGS.md's
# class table, tests/bugrev and the reject programs of src-tl/tests/*.run
# (scripts/enforces.py; class rows in scripts/enforces.classes, rule names
# in scripts/enforces.rules).
#
#   scripts/enforces.sh            check: the document is what the tree
#                                  generates, every bugrev case it names is
#                                  one tests/bugrev/run.sh lists, and every
#                                  reject program it names still stops
#                                  build0 with its error (its .out)
#   scripts/enforces.sh --update   rewrite docs/ENFORCES.md
# env: TL0C (default seed/tlc)
set -u
cd "$(dirname "$0")/.."
TL0C=${TL0C:-seed/tlc}
T=$(mktemp -d "${TMPDIR:-/tmp}/enforces.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
python3 -I scripts/enforces.py . > "$T/doc" || exit 1
if [ "${1:-}" = --update ]; then
  cp "$T/doc" docs/ENFORCES.md
  echo "enforces: docs/ENFORCES.md updated"
  exit 0
fi
bad=0
cmp -s "$T/doc" docs/ENFORCES.md || { echo "enforces: FAIL: docs/ENFORCES.md is not what scripts/enforces.sh --update writes"; bad=1; }
python3 -I scripts/enforces.py . --tests > "$T/tests" || exit 1
LIST=1 SHARD= ONLY= sh tests/bugrev/run.sh > "$T/listed"
nb=0; nr=0
while read -r kind a b c; do
  case $kind in
    bugrev)
      nb=$((nb + 1))
      grep -qx "$a" "$T/listed" || { echo "enforces: FAIL: bugrev/$a is not a case tests/bugrev/run.sh runs"; bad=1; } ;;
    reject)
      nr=$((nr + 1))
      [ -f "$a" ] || { echo "enforces: FAIL: $a is missing"; bad=1; continue; }
      "$TL0C" build0 < "$a" > /dev/null 2> "$T/err"
      if [ "$(head -n 1 "$T/err")" != "$(head -n 1 "$b")" ]; then
        echo "enforces: FAIL: $a: build0 said '$(head -n 1 "$T/err")', want '$(head -n 1 "$b")' (error $c)"; bad=1
      fi ;;
  esac
done < "$T/tests"
[ $bad = 0 ] || exit 1
echo "enforces: ok: docs/ENFORCES.md current; $nb bugrev cases listed, $nr reject programs fail with their errors"
