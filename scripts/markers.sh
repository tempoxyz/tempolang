#!/bin/sh
# markers.sh: exit 1 when a tracked text file has a merge conflict marker
# line ("<<<<<<< ", "||||||| ", ">>>>>>> ", or one alone on its line).
# The push gates run it first (scripts/meter.sh --check, scripts/scorecard.sh
# --check) and so does scripts/lint-tree.sh: 0b400075, 8b99db8 and 9f98930a7
# reached main with conflict markers (9f98930a7's in scripts/bench/ab.sh,
# from a sync whose conflict was pushed unresolved), and lint-tree ran only
# in test.sh's core group, which a lane need not run before a push.
#
#   sh scripts/markers.sh [ROOT]
set -u
R=${1:-$(cd "$(dirname "$0")/.." && pwd)}
cd "$R" || exit 2
if git rev-parse --is-inside-work-tree > /dev/null 2>&1; then
  files=$(git ls-files)
else
  files=$(find . -type f ! -path './.git/*' | sed 's|^\./||')
fi
m=$(printf '%s\n' "$files" | grep -v '^seed/\|\.gz$\|\.tgz$\|\.bin$' | while read -r f; do [ -f "$f" ] && printf '%s\0' "$f"; done |
  xargs -0 grep -HnIE '^(<<<<<<<|\|\|\|\|\|\|\||>>>>>>>)( |$)' 2> /dev/null | head -5)
if [ -n "$m" ]; then
  echo "markers: FAIL: merge conflict markers (resolve them before pushing):" >&2
  printf '%s\n' "$m" | cut -c1-160 | sed 's/^/  /' >&2
  exit 1
fi
exit 0
