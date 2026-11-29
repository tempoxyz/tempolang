#!/bin/sh
# tests/wb: wb's generated tl0 front end (src-tl/wb, docs/WORKBENCH.md)
# against tl0c's hand-written one, on the whole tree. The hand-written
# front end stays the production path; this is the differential check
# that the generated one reads tl0 exactly as tl0c does.
#
#   emit      src-tl/wb/gen/tl0.tl is what wb emit generates from tl0.syn
#   parse     every .tl file under src-tl parses with src-tl/wb/lang/tl0.syn
#   relex     wb's tree printed back (wb print) relexes, with tl0c's own
#             lexer (wbref tokens), to the source's tokens on the source's
#             lines: the tree holds every token, in order
#   embed     tl0p (the engine with the generated tables built in) makes
#             the trees wb makes, on every file
#   prec      the precedence oracle (tests/wb/prec.tl, prec_gen.py): every
#             pair of operators, as written and as wb brackets them, runs
#             to the same output under tl0c; a mutant tl0.syn with two
#             levels swapped must fail it
#   names     every program (src-tl/tests/*.files, src-tl/tlc.files)
#             resolves with no name error but the known ones
#             (tests/wb/names.expected)
#   scope     every reference wb resolves to a declaration carries the
#             declaration's symbol after tl0c's file scopes (wbref scope:
#             priv names, src-tl/tl0c/scope.tl)
#   rename    every declaration renamed with its references (wb rename)
#             compiles to the same ELF (TL_HEAVY=1: every program, tlc's
#             included)
#   reject    tests/wb/reject_*.tl: wb's name errors (.out) and tl0c
#             rejects the program too
#   sugar     forms defined only in tl0.syn, tl0.bind and tl0.ds: wb's
#             desugaring compiles to the ELF tl0c makes of the sugared
#             file, with no sugar left
#
#   tests/wb/run.sh WB WBREF TL0C     (WBREF -: build it here, from
#                                     tlc's files and src-tl/wb/ref.tl)
set -u
WB=${1:?usage: tests/wb/run.sh WB WBREF TL0C}
REF=${2:?}
TLC=${3:?}
L=src-tl/wb/lang
T=$(mktemp -d "${TMPDIR:-/tmp}/tlwb.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
if [ "$REF" = - ]; then
  REF=$T/wbref
  set --; for f in $(grep -vx tlc.tl src-tl/tlc.files) wb/ref.tl; do set -- "$@" "src-tl/$f"; done
  TL0C="$TLC" sh scripts/build0.sh -o "$REF" "$@" || { echo "FAIL wb/build: wbref"; exit 1; }
fi
pass=0; fail=0
ok() { pass=$((pass + 1)); echo "PASS wb/$1"; }
bad() { fail=$((fail + 1)); echo "FAIL wb/$1: $2"; }
prog() { for f in "$@"; do cat "$f"; printf '\n\034'; done; }

# emit: the committed generated module is what wb emit writes from tl0.syn
if "$WB" emit $L/tl0.syn > "$T/gen.tl" && cmp -s "$T/gen.tl" src-tl/wb/gen/tl0.tl; then ok "emit (src-tl/wb/gen/tl0.tl regenerates)"; else bad emit "src-tl/wb/gen/tl0.tl differs from wb emit $L/tl0.syn"; fi
set --; for f in $(cat src-tl/tests/tl0p.files); do set -- "$@" "src-tl/$f"; done
TL0C="$TLC" sh scripts/build0.sh -o "$T/tl0p" "$@" || { echo "FAIL wb/build: tl0p"; exit 1; }

# parse, relex, embed
n=0; pb=; rb=; eb=
for f in $(find src-tl -name '*.tl' | sort); do
  n=$((n + 1))
  if ! "$WB" print $L/tl0.syn < "$f" > "$T/p.tl" 2> "$T/p.err"; then pb="$pb $f($(head -c 60 "$T/p.tl"))"; continue; fi
  "$REF" tokens < "$f" > "$T/a" 2>&1; "$REF" tokens < "$T/p.tl" > "$T/b" 2>&1
  cmp -s "$T/a" "$T/b" || rb="$rb $f"
  "$WB" parse $L/tl0.syn < "$f" > "$T/a" 2>&1; "$T/tl0p" parse < "$f" > "$T/b" 2>&1
  cmp -s "$T/a" "$T/b" || eb="$eb $f"
done
if [ -z "$pb" ]; then ok "parse ($n files)"; else bad parse "$(echo $pb | cut -c1-300)"; fi
if [ -z "$rb" ]; then ok "relex ($n files: tl0c's tokens and lines)"; else bad relex "$(echo $rb | cut -c1-300)"; fi
if [ -z "$eb" ]; then ok "embed ($n files: tl0p, the tables built in, makes wb's trees)"; else bad embed "$(echo $eb | cut -c1-300)"; fi

# prec
prec() {
  TL0C="$TLC" sh scripts/build0.sh -o "$T/pa" src-tl/rt.tl tests/wb/prec.tl > /dev/null 2>&1 || return 2
  "$WB" parens "$1" < tests/wb/prec.tl > "$T/pp.tl" || return 2
  TL0C="$TLC" sh scripts/build0.sh -o "$T/pb" src-tl/rt.tl "$T/pp.tl" > /dev/null 2>&1 || return 2
  "$T/pa" > "$T/oa"; "$T/pb" > "$T/ob"
  cmp -s "$T/oa" "$T/ob"
}
cases=$(grep -c '^fn p' tests/wb/prec.tl)
if prec $L/tl0.syn; then ok "prec ($cases cases)"; else bad prec "outputs differ"; fi
# The oracle tells a wrong grammar: + - one level tighter than * / %.
sed 's/> Exp.Mul Exp.Div Exp.Rem > Exp.Add Exp.Sub >/> Exp.Add Exp.Sub > Exp.Mul Exp.Div Exp.Rem >/' $L/tl0.syn > "$T/mut.syn"
if cmp -s $L/tl0.syn "$T/mut.syn"; then bad prec/mutant "the mutation did not apply"
elif prec "$T/mut.syn"; then bad prec/mutant "a swapped level passed"
else ok "prec/mutant (a swapped level fails)"; fi

# names, scope
lists="src-tl/tlc.files $(ls src-tl/tests/*.files)"
sb=; np=0; nr=0
: > "$T/names.got"
for fl in $lists; do
  nm=$(basename "$fl" .files)
  set --; for f in $(bash scripts/list.sh "$fl"); do set -- "$@" "src-tl/$f"; done
  prog "$@" > "$T/$nm.src"
  np=$((np + 1))
  "$WB" names $L/tl0.syn $L/tl0.bind < "$T/$nm.src" | awk -v p="$nm" '{ print p, $1, $3 }' >> "$T/names.got"
  "$WB" resolve $L/tl0.syn $L/tl0.bind < "$T/$nm.src" > "$T/res"
  "$REF" scope < "$T/$nm.src" > "$T/sc"
  # wbref: ordinal line symbol; wb: ordinal line text tag target. Each
  # reference's symbol is its declaration's.
  awk 'NR == FNR { sym[$1] = $3; line[$1] = $2; next }
       $4 == "R" { n++; if (line[$1] != $2 || sym[$1] != sym[$5]) { print $2 " " $3; bad++ } }
       END { print "refs " n + 0; exit bad > 0 }' "$T/sc" "$T/res" > "$T/scope.out" || sb="$sb $nm:$(head -n 2 "$T/scope.out" | tr '\n' ' ')"
  nr=$((nr + $(tail -n 1 "$T/scope.out" | sed 's/refs //')))
done
if cmp -s "$T/names.got" tests/wb/names.expected; then ok "names ($np programs; known: $(wc -l < tests/wb/names.expected))"; else bad names "$(diff tests/wb/names.expected "$T/names.got" | head -n 4 | tr '\n' ' ')"; fi
if [ -z "$sb" ]; then ok "scope ($np programs, $nr references agree with tl0c's symbols)"; else bad scope "$(echo $sb | cut -c1-300)"; fi

# rename: the tests/wb programs and a spread of src-tl's (priv items,
# sessions, units, enums, generations); TL_HEAVY=1: every program and tlc.
ren="$(ls tests/wb/*.tl | grep -v 'reject_\|prec.tl')"
for nm in vr_hold u256 io_retry net_p2p proto_dkg_enum xe_ring simplex_regress crypto_sha512 exec_gas; do
  [ -f "$T/$nm.src" ] && ren="$ren $T/$nm.src"
done
if [ -n "${TL_HEAVY:-}" ]; then ren="$ren $(for fl in $lists; do echo "$T/$(basename "$fl" .files).src"; done)"; fi
rb=; nn=0
for p in $ren; do
  nn=$((nn + 1))
  "$TLC" build0 < "$p" > "$T/r1" 2> /dev/null || { rb="$rb $(basename "$p")(build)"; continue; }
  "$WB" rename $L/tl0.syn $L/tl0.bind < "$p" > "$T/r.tl" || { rb="$rb $(basename "$p")(rename)"; continue; }
  "$TLC" build0 < "$T/r.tl" > "$T/r2" 2> "$T/r2.err" || { rb="$rb $(basename "$p")($(head -c 40 "$T/r2.err"))"; continue; }
  cmp -s "$T/r1" "$T/r2" || rb="$rb $(basename "$p")(ELF)"
done
if [ -z "$rb" ]; then ok "rename ($nn programs: same ELF)"; else bad rename "$(echo $rb | cut -c1-300)"; fi

# reject: each file says whether tl0c rejects it too ("// tl0c: rejects"),
# or accepts it and why ("// tl0c: accepts ...", a difference on record).
for f in tests/wb/reject_*.tl; do
  x=$(basename "$f" .tl)
  "$WB" names $L/tl0.syn $L/tl0.bind < "$f" > "$T/$x.out" 2>&1
  if ! cmp -s "$T/$x.out" "tests/wb/$x.out"; then bad "reject/$x" "$(head -n 2 "$T/$x.out" | tr '\n' ' ')"; continue; fi
  want=rejects; grep -q '^// tl0c: accepts' "$f" && want=accepts
  got=rejects; "$TLC" build0 < "$f" > /dev/null 2> "$T/$x.err" && got=accepts
  if [ "$got" != "$want" ]; then bad "reject/$x" "tl0c $got it"; continue; fi
  ok "reject/$x ($(head -n 1 "$T/$x.out"); tl0c $got it)"
done

# sugar (when the definition has desugarings, tl0.ds)
[ -f $L/tl0.ds ] || set --
[ -f $L/tl0.ds ] && set -- tests/sugar/t0_compound_sugar.tl tests/wb/for_sugar.tl
for f in "$@"; do
  x=$(basename "$f" .tl)
  if ! "$WB" desugar $L/tl0.syn $L/tl0.ds < "$f" > "$T/$x.d.tl"; then bad "sugar/$x" "wb desugar failed"; continue; fi
  if "$WB" parse $L/tl0.syn < "$T/$x.d.tl" | grep -qE '(InnerAttr|For|ForTo|AddAssign|SubAssign|MulAssign|AndAssign|OrAssign|XorAssign|ShlAssign|ShrAssign)\('; then bad "sugar/$x" "sugar left after wb desugar"; continue; fi
  "$TLC" build0 < "$f" > "$T/$x.s.elf" 2>&1; "$TLC" build0 < "$T/$x.d.tl" > "$T/$x.d.elf" 2>&1
  if ! cmp -s "$T/$x.s.elf" "$T/$x.d.elf"; then bad "sugar/$x" "ELF differs from tl0c's"; continue; fi
  chmod +x "$T/$x.d.elf"; "$T/$x.d.elf" > /dev/null 2>&1; code=$?
  if [ $code != 0 ]; then bad "sugar/$x" "exit $code"; continue; fi
  "$WB" names2 $L/tl0.syn $L/tl0.bind $L/tl0.ds < "$f" > "$T/$x.names" || { bad "sugar/$x" "names: $(head -n 1 "$T/$x.names")"; continue; }
  ok "sugar/$x (tl0c's ELF, sha256 $(sha256sum < "$T/$x.d.elf" | cut -c1-12); runs; names resolve)"
done

echo "wb: $pass passed, $fail failed"
[ "$fail" = 0 ]
