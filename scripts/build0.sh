#!/bin/sh
# Build a tl0 program with the seed, no Rust and no cargo:
#
#   scripts/build0.sh -o out a.tl b.tl ...
#
# The compiler is $TL0C (default seed/tlc, the committed stage1 ELF of
# tl0c). It reads one program on stdin, each file's text followed by a
# newline and the file separator byte 0x1c (which scopes priv items to
# their file, src-tl/tl0c/scope.tl) in the order given, and
# writes a static x86-64 ELF to stdout, exiting 1 on a compile error.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tl0c=${TL0C:-$root/seed/tlc}
out=
if [ "${1:-}" = "-o" ] && [ $# -ge 3 ]; then
    out=$2
    shift 2
else
    echo "usage: scripts/build0.sh -o out a.tl b.tl ..." >&2
    exit 2
fi
for f in "$@"; do
    [ -f "$f" ] || { echo "build0: no such file: $f" >&2; exit 2; }
done
tmp="$out.tmp.$$"
if ! for f in "$@"; do cat "$f"; printf '\n\034'; done | "$tl0c" build0 > "$tmp"; then
    rm -f "$tmp"
    echo "build0: $tl0c rejected $*" >&2
    exit 1
fi
chmod +x "$tmp"
mv "$tmp" "$out"
