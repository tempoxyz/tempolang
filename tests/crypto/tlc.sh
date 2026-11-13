#!/bin/sh
# tl0 compiler front for the crypto runners: tlc.sh build0 FILES... -o OUT.
# Uses $TL0C when set (a seed-style tl0c: program on stdin, ELF on stdout),
# else the Rust stage0 target/release/tlc when built, else seed/tlc.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
[ "${1:-}" = build0 ] || { echo "usage: tlc.sh build0 FILES... -o OUT" >&2; exit 2; }
shift
files=
out=
while [ $# -gt 0 ]; do
  if [ "$1" = -o ]; then out=$2; shift 2; else files="$files $1"; shift; fi
done
[ -n "$out" ] || { echo "tlc.sh: no -o" >&2; exit 2; }
if [ -z "${TL0C:-}" ] && [ -x "$root/target/release/tlc" ]; then
  exec "$root/target/release/tlc" build0 $files -o "$out"
fi
tl0c=${TL0C:-$root/seed/tlc}
for f in $files; do cat "$f"; printf '\n'; done | "$tl0c" > "$out.tmp.$$" || { rm -f "$out.tmp.$$"; echo "tlc.sh: $tl0c rejected$files" >&2; exit 1; }
chmod +x "$out.tmp.$$"
mv "$out.tmp.$$" "$out"
