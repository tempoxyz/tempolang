#!/bin/sh
# Tree lints for the repository's own files, run by scripts/test.sh's core
# group (lint/tree) and, on trees with each bug put back, by
# tests/harness/guards.sh:
#
#   doc ends        a doc that carries an end line, "<!-- end: PATH -->",
#                   has it last; the long, often rewritten docs must carry
#                   one. Two rewrites of docs/REAL_STATE.md from a cut-off
#                   copy (e28baa34, a433e0cd8) dropped its last 2,364 and
#                   520 lines; a lost tail now fails here.
#   merge markers   no tracked text file has a conflict marker line
#                   (0b400075: tests/node/pc/p384.sh was committed with one)
#
# usage: sh scripts/lint-tree.sh [ROOT]   prints "lint-tree: ok" or each
# problem, exit 1
set -u
R=${1:-$(cd "$(dirname "$0")/.." && pwd)}
cd "$R"
bad=0
for f in docs/REAL_STATE.md docs/EXEC_ENGINE.md docs/ARCHITECTURE.md docs/BUGS.md docs/TYPES_LEDGER.md; do
  [ -f "$f" ] || continue
  grep -q "^<!-- end: $f -->\$" "$f" || { echo "lint-tree: $f has no end line '<!-- end: $f -->'" ; bad=1; continue; }
done
for f in docs/*.md docs/*/*.md; do
  [ -f "$f" ] || continue
  grep -q '^<!-- end: ' "$f" || continue
  last=$(tail -n 1 "$f")
  [ "$last" = "<!-- end: $f -->" ] || { echo "lint-tree: $f does not end with its end line (cut off?): its last line is '$(printf '%s' "$last" | cut -c1-80)'"; bad=1; }
done
if git -C "$R" rev-parse --is-inside-work-tree > /dev/null 2>&1; then files=$(git -C "$R" ls-files); else files=$(find . -type f ! -path './.git/*' | sed 's|^\./||'); fi
m=$(printf '%s\n' "$files" | grep -v '^seed/\|\.gz$\|\.tgz$\|\.bin$' | tr '\n' '\0' | xargs -0 grep -lIE '^(<<<<<<< |>>>>>>> )' 2> /dev/null | head -5)
[ -z "$m" ] || { echo "lint-tree: merge conflict markers in: $(echo $m)"; bad=1; }
[ $bad = 0 ] && echo "lint-tree: ok"
exit $bad
