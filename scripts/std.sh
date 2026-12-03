#!/bin/sh
# The standard library's module resolver (docs/STD.md). tl0 has no imports:
# a program is a list of files. A file names the std modules it calls with
#
#   use std::ring;
#   use std::{span, u256};
#
# at item level; tl0c's desugarer drops those lines (tl0c/lex.tl ds0_use) and
# this script links the modules: each module's file goes into the list once,
# just before the first file that uses it, after the modules it uses itself
# (dependency order). A module already in the list (named by hand) is not
# added again. std::NAME is src-tl/std/NAME.tl unless src-tl/std/MODULES maps
# it to an existing shared file (std::mem is src-tl/lib/mem.tl).
#
#   scripts/std.sh expand [--prefix P] FILE...  the files in order with the
#                                               modules they use put in
#   scripts/std.sh deps [--prefix P] FILE...    only the modules expand adds
#   scripts/std.sh path NAME                    a module's file
#
# A module's file prints as its absolute path, or with --prefix P as P and
# its path under src-tl/ (--prefix '' from src-tl/: std/ring.tl, as
# scripts/list.sh prints). The files given print as given. A file list with
# no use line prints unchanged. Exit 2 on an unknown module or a cycle.
# The modules come from the working directory's src-tl/std when it has one,
# or from its std when it is itself a src-tl (a copy of the tree being built,
# as tests/bugrev/run.sh makes and builds from), else from this checkout's;
# a module the list names by hand is the same file either way.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd -P)
S=$root/src-tl
[ ! -d src-tl/std ] || S=$(cd src-tl && pwd -P)
[ -d src-tl/std ] || [ ! -d std ] || [ "$(basename "$(pwd -P)")" != src-tl ] || S=$(pwd -P)
cmd=${1:-}
[ $# -gt 0 ] && shift
prefix=
haspfx=0
if [ "${1:-}" = --prefix ] && [ $# -ge 2 ]; then prefix=$2; haspfx=1; shift 2; fi
pat='^[[:space:]]*use[[:space:]][[:space:]]*std::'

# module table: "M name path-under-src-tl"
table() {
  for f in $(LC_ALL=C; printf '%s\n' "$S"/std/*.tl); do [ -f "$f" ] && echo "M $(basename "$f" .tl) std/$(basename "$f")"; done
  [ ! -f "$S/std/MODULES" ] || sed -e 's/#.*//' -e '/^[[:space:]]*$/d' "$S/std/MODULES" | awk '{ print "M " $1 " " $2 }'
}
# use edges: "U file name" (the file as given)
uses() {
  [ $# -gt 0 ] || return 0
  grep -H "$pat" "$@" 2> /dev/null | awk '{
    i = index($0, ":"); f = substr($0, 1, i - 1); l = substr($0, i + 1)
    sub(/^[[:space:]]*use[[:space:]]+std::/, "", l); sub(/;.*/, "", l); gsub(/[{}[:space:]]/, "", l)
    n = split(l, a, ","); for (k = 1; k <= n; k++) if (a[k] != "") print "U " f " " a[k] }'
}

case $cmd in
  path)
    p=$(table | awk -v n="${1:?usage: scripts/std.sh path NAME}" '$2 == n { p = $3 } END { print p }')
    [ -n "$p" ] || { echo "std.sh: unknown module std::$1" >&2; exit 2; }
    echo "$S/$p"; exit 0 ;;
  expand|deps) ;;
  *) echo "usage: scripts/std.sh expand|deps [--prefix P] FILE... | path NAME" >&2; exit 2 ;;
esac
[ $# -gt 0 ] || exit 0
# no use line anywhere: the list as it is
if ! grep -q "$pat" "$@" 2> /dev/null; then
  [ "$cmd" = deps ] || printf '%s\n' "$@"
  exit 0
fi
T=$(mktemp -d "${TMPDIR:-/tmp}/std.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
table > "$T/in"
# the modules' own use lines: "V path-under-src-tl name"
awk '{ print $3 }' "$T/in" | while read -r p; do [ ! -f "$S/$p" ] || echo "$S/$p"; done > "$T/modfiles"
uses $(cat "$T/modfiles") | awk -v s="$S/" '{ f = $2; if (index(f, s) == 1) f = substr(f, length(s) + 1); print "V " f " " $3 }' >> "$T/in"
# the files given: "F file canonical" (canonical: the path under src-tl/, or //absolute)
for f in "$@"; do
  c=$(realpath -- "$f" 2> /dev/null || echo "$f")
  case $c in "$S"/*) c=${c#"$S"/} ;; *) c=//$c ;; esac
  echo "F $f $c"
done >> "$T/in"
uses "$@" >> "$T/in"
awk -v cmd="$cmd" -v pfx="$prefix" -v haspfx="$haspfx" -v s="$S/" '
  $1 == "M" { path[$2] = $3; next }
  $1 == "V" { dep[$2] = dep[$2] " " $3; next }
  $1 == "F" { nf++; fname[nf] = $2; listed[$3] = 1; next }
  $1 == "U" { fuse[$2] = fuse[$2] " " $3; next }
  function out(p) { if (haspfx) print pfx p; else print s p }
  function visit(m, from,   p, n, a, k) {
    if (bad) return
    if (!(m in path)) { printf "std.sh: unknown module std::%s (used by %s)\n", m, from > "/dev/stderr"; bad = 1; return }
    p = path[m]
    if (state[p] == 2 || listed[p]) return
    if (state[p] == 1) { printf "std.sh: std::%s uses itself (a cycle through %s)\n", m, from > "/dev/stderr"; bad = 1; return }
    state[p] = 1
    n = split(dep[p], a, " "); for (k = 1; k <= n; k++) visit(a[k], "std::" m)
    state[p] = 2; out(p)
  }
  END {
    for (i = 1; i <= nf && !bad; i++) {
      n = split(fuse[fname[i]], a, " ")
      for (k = 1; k <= n; k++) visit(a[k], fname[i])
      if (cmd == "expand" && !bad) print fname[i]
    }
    exit bad ? 2 : 0
  }' "$T/in"
