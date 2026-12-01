#!/bin/sh
# The standard library's tests (docs/STD.md):
#   t_*.tl       one unit test per module: built with scripts/build0.sh from
#                rt.tl and the test (its use lines link the modules), it exits
#                0; t_X.out, when present, is its stdout
#   halt_*.tl    a misuse a module halts on: exits with the "Exits: N" code
#   reject_*.tl  a misuse checked code cannot compile: build0 fails with the
#                "Rejects: error N" diagnostic
#   check0       every function of src-tl/std/*.tl is @total with no
#                unproven site, and no std file says @trusted or @legacy
#   resolve      scripts/std.sh: dependency order, each module once, one
#                named by hand not added again, the MODULES aliases, list.sh's
#                paths, an unknown module, no use line (unchanged); tlc
#                desugar0 drops a use line and keeps the line; a malformed
#                use is error 185
#   same         same_use.tl (use) and same_plain.tl (modules listed by hand)
#                build to the same ELF bytes
#   tests/std/run.sh TLC      TLC: a tlc built from src-tl/tlc.files
set -u
TLC=${1:?usage: tests/std/run.sh TLC}
case $TLC in /*) ;; *) TLC=$(pwd -P)/$TLC ;; esac
[ -x "$TLC" ] || { echo "FAIL std: no tlc at $TLC"; exit 1; }
cd "$(dirname "$0")/../.." || exit 1
R=$(pwd -P)
D=tests/std
T=$(mktemp -d "${TMPDIR:-/tmp}/tlstd.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
pass=0; fail=0
ok() { pass=$((pass + 1)); echo "PASS std/$1"; }
bad() { fail=$((fail + 1)); echo "FAIL std/$1: $2"; }
b0() { TL0C=$TLC sh scripts/build0.sh "$@"; }

for f in $D/t_*.tl; do
  x=$(basename "$f" .tl)
  if ! b0 -o "$T/$x" src-tl/rt.tl "$f" 2> "$T/$x.err"; then bad "$x" "build: $(head -c 200 "$T/$x.err" | tr '\n' ' ')"; continue; fi
  "$T/$x" > "$T/$x.out" 2>&1; code=$?
  if [ $code != 0 ]; then bad "$x" "exit $code"; continue; fi
  if [ -f "$D/$x.out" ] && ! cmp -s "$T/$x.out" "$D/$x.out"; then bad "$x" "stdout differs from $D/$x.out"; continue; fi
  ok "$x"
done
for f in $D/halt_*.tl; do
  x=$(basename "$f" .tl); want=$(sed -n 's/.*Exits: \([0-9]*\).*/\1/p' "$f" | head -n 1)
  if ! b0 -o "$T/$x" src-tl/rt.tl "$f" 2> "$T/$x.err"; then bad "$x" "build: $(head -c 200 "$T/$x.err" | tr '\n' ' ')"; continue; fi
  "$T/$x" > /dev/null 2>&1; code=$?
  if [ "$code" = "$want" ]; then ok "$x (exit $code)"; else bad "$x" "exit $code, want $want"; fi
done
for f in $D/reject_*.tl; do
  x=$(basename "$f" .tl); want=$(sed -n 's/.*Rejects: \(error [0-9]*\).*/\1/p' "$f" | head -n 1)
  if b0 -o "$T/$x" src-tl/rt.tl "$f" > "$T/$x.err" 2>&1; then bad "$x" "compiled"; continue; fi
  if grep -q "$want" "$T/$x.err"; then ok "$x ($want)"; else bad "$x" "want $want: $(head -c 200 "$T/$x.err" | tr '\n' ' ')"; fi
done

# check0: every std function @total and proven. The modules are named one
# by one (scripts/meter.sh counts only files a build list or script names),
# and the list must be every src-tl/std/*.tl.
MODS="src-tl/std/bitset.tl src-tl/std/bytes.tl src-tl/std/fixed_vec.tl src-tl/std/fmt.tl src-tl/std/hex.tl src-tl/std/os.tl src-tl/std/ring.tl src-tl/std/sort.tl src-tl/std/span.tl src-tl/std/table.tl src-tl/std/u256.tl"
[ "$(ls src-tl/std/*.tl | LC_ALL=C sort | tr '\n' ' ')" = "$MODS " ] && ok "module list" || bad "module list" "tests/std/run.sh's MODS is not every src-tl/std/*.tl"
printf 'fn main() -> u64 { return 0; }\n' > "$T/main.tl"
for f in src-tl/rt.tl $MODS "$T/main.tl"; do cat "$f"; printf '\n\034'; done > "$T/all.tl"
"$TLC" check0 < "$T/all.tl" > "$T/c0" 2>&1
nstd=$(grep -c '^fn std_' "$T/c0")
nbad=$(grep '^fn std_' "$T/c0" | grep -vEc ' unproven 0 raw 0 (halts [0-9]+ )?@total')
nfn=$(grep -hcE '^(@[^{]* )?fn std_' src-tl/std/*.tl | awk '{ s += $1 } END { print s }')
if [ "$nstd" -gt 0 ] && [ "$nstd" = "$nfn" ] && [ "$nbad" = 0 ] && ! grep -qE '(^|[[:space:]])@trusted[(;]|^@legacy;' src-tl/std/*.tl; then
  ok "check0 ($nstd functions, all @total, unproven 0)"
else
  bad check0 "$nstd of $nfn functions listed, $nbad not proven @total: $(grep '^fn std_' "$T/c0" | grep -vE ' unproven 0 raw 0 (halts [0-9]+ )?@total' | head -n 3 | tr '\n' ' ')"
fi

# resolve
S=$R/src-tl
e=$(sh scripts/std.sh expand src-tl/rt.tl $D/t_u256.tl | tr '\n' ' ')
[ "$e" = "src-tl/rt.tl $S/std/bytes.tl $S/std/u256.tl $D/t_u256.tl " ] && ok "resolve order" || bad "resolve order" "$e"
e=$(sh scripts/std.sh expand src-tl/rt.tl src-tl/std/bytes.tl $D/t_u256.tl $D/t_bytes.tl | tr '\n' ' ')
[ "$e" = "src-tl/rt.tl src-tl/std/bytes.tl $S/std/u256.tl $D/t_u256.tl $D/t_bytes.tl " ] && ok "resolve once" || bad "resolve once" "$e"
e=$(sh scripts/std.sh deps $D/t_alias.tl | tr '\n' ' ')
[ "$e" = "$S/lib/mem.tl $S/rlp.tl $S/sys.tl " ] && ok "resolve aliases" || bad "resolve aliases" "$e"
e=$(cd src-tl && sh ../scripts/std.sh expand --prefix '' rt.tl ../$D/t_fmt.tl | tr '\n' ' ')
[ "$e" = "rt.tl std/hex.tl std/fmt.tl ../$D/t_fmt.tl " ] && ok "resolve prefix" || bad "resolve prefix" "$e"
e=$(sh scripts/std.sh expand src-tl/rt.tl src-tl/lib/mem.tl | tr '\n' ' ')
[ "$e" = "src-tl/rt.tl src-tl/lib/mem.tl " ] && ok "resolve none" || bad "resolve none" "$e"
printf 'use std::nosuch;\n' > "$T/u.tl"
if sh scripts/std.sh expand "$T/u.tl" > /dev/null 2> "$T/u.err"; then bad "resolve unknown" "exit 0"
elif grep -q 'unknown module std::nosuch' "$T/u.err"; then ok "resolve unknown"; else bad "resolve unknown" "$(cat "$T/u.err")"; fi
printf 'use std::ring;\nuse std::{span, u256};\nfn main() -> u64 {\n    let use = 3;\n    return use;\n}\n' > "$T/d.tl"
printf '\n\nfn main() -> u64 {\n    let use = 3;\n    return use;\n}\n' > "$T/d.want"
"$TLC" desugar0 < "$T/d.tl" | sed 's/^ *$//' > "$T/d.out"
cmp -s "$T/d.out" "$T/d.want" && ok "desugar0 drops use" || bad "desugar0 drops use" "$(head -c 200 "$T/d.out")"
printf 'use std::{span u256};\nfn main() -> u64 { return 0; }\n' > "$T/m.tl"
"$TLC" build0 < "$T/m.tl" > /dev/null 2> "$T/m.err"
grep -q 'error 185 line 1' "$T/m.err" && ok "malformed use (185)" || bad "malformed use" "$(head -c 200 "$T/m.err")"

# same: use vs hand-listed, byte for byte
b0 -o "$T/same_use" src-tl/rt.tl $D/same_use.tl 2> "$T/su.err"
b0 -o "$T/same_plain" src-tl/rt.tl src-tl/std/ring.tl src-tl/std/sort.tl src-tl/std/table.tl src-tl/std/hex.tl src-tl/std/fmt.tl $D/same_plain.tl 2> "$T/sp.err"
if [ -s "$T/same_use" ] && cmp -s "$T/same_use" "$T/same_plain" && [ "$("$T/same_use")" = 07 ]; then
  ok "same (use == hand-listed: $(wc -c < "$T/same_use") bytes, sha256 $(sha256sum < "$T/same_use" | cut -c1-12))"
else
  bad same "ELF bytes differ or wrong output: $(head -c 200 "$T/su.err" "$T/sp.err" | tr '\n' ' ')"
fi
echo "std: $pass passed, $fail failed"
[ "$fail" = 0 ]
