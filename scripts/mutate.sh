#!/usr/bin/env bash
# Mutation testing with mutant schemata: where is the test suite blind?
#
#   scripts/mutate.sh sites FILE...         every mutation site of FILEs
#   scripts/mutate.sh run AREA [N [SEED]]   N sampled mutants of AREA
#   scripts/mutate.sh areas                 the areas and their files
#   scripts/mutate.sh report OUT            summary of a (stopped) run
#
# A site is one operator, literal or statement on one line of a function
# body: == != < <= > >= && || + - * / << >> & | swapped (eq ne lt le gt ge
# and or add sub mul div shl shr band bor), a decimal literal N made N+1 or
# N-1 (litp litm), an if's condition made 0 or 1 (if0 if1), a statement
# dropped (del) and return 0 / return 1 swapped (ret). run samples N sites
# (at most one per line, SEED picks them) and rewrites each line into both
# versions, chosen at run time (mutant K: if tlmut == K { mutant } else
# { original }; src-tl/tests/lib/mutsel.tl reads TLMUT from the
# environment), so the area's programs build once for every mutant; a site
# whose rewrite does not compile is dropped (and counted) and the build is
# retried. Then each mutant runs the area's fast tests (the commands
# scripts/test.sh runs for them): KILLED when a test fails or times out,
# SURVIVED when all pass, UNBUILT when no test program compiles the file
# (a survivor without a run). Mutant 0 (the original) must pass first.
#
# Environment: TL0C (default seed/tlc), OUT (results, default
# $TMPDIR/tlmut.AREA: sites.tsv, report.tsv, summary), JOBS (mutants run
# in parallel, default 1), TIMEOUT (seconds per mutant test, default 300),
# SITES=file (run exactly these sites, lines FILE LINE OP K, instead of
# sampling), REV (test the tree of this git revision instead of the
# working tree, the mutated files' lines numbered as there), MUT_ROOT (the
# checkout, default this script's), MUT_FILES (mutate these files instead
# of the area's).
set -u
cd "${MUT_ROOT:-$(dirname "$0")/..}"
ROOT=$PWD
TL0C=${TL0C:-$ROOT/seed/tlc}
JOBS=${JOBS:-1}
TIMEOUT=${TIMEOUT:-300}

exec_list() { sh -c 'for l in src-tl/exec/build.d/*.list; do sed -e "s/#.*//" -e "/^[[:space:]]*$/d" "$l"; done'; }

# area AREA sets MFILES (mutated), PROGS (name=spec built from the mutated
# tree: @exec:DRIVER the exec build list, @tlc seed/FILES, @tests:NAME
# src-tl/tests/NAME.files, else a comma list under src-tl/) and TEST.
area() {
  case $1 in
    exec)
      MFILES="src-tl/exec/evm.tl src-tl/exec/gas.tl src-tl/exec/state.tl src-tl/exec/tx.tl src-tl/exec/precompile.tl src-tl/exec/pc_modexp.tl src-tl/exec/pc_bn.tl"
      PROGS="statetest=@exec:src-tl/exec/drivers/statetest.tl"; TEST=t_evm ;;
    fee)
      MFILES="src-tl/exec/tempo.tl src-tl/exec/tx.tl src-tl/exec/forks.tl"
      PROGS="statetest=@exec:src-tl/exec/drivers/statetest.tl"; TEST=t_evm ;;
    store)
      MFILES="src-tl/store/kv.tl src-tl/store/mpt.tl src-tl/store/trie_db.tl src-tl/store/state_kv.tl src-tl/store/state_root.tl"
      PROGS="statetest=@exec:src-tl/exec/drivers/statetest.tl"; TEST=t_evm ;;
    tl0c)
      MFILES="src-tl/tl0c/gen.tl src-tl/tl0c/parse.tl src-tl/tl0c/safety.tl src-tl/tl0c/lex.tl src-tl/tl0c/scope.tl src-tl/tl0c/compile.tl src-tl/x86.tl src-tl/elf.tl"
      PROGS="tlc=@tlc"; TEST=t_tl0c ;;
    gen)
      MFILES="src-tl/gen.tl"
      PROGS="gen=rt.tl,u256.tl,lex.tl,parse.tl,x86.tl,gen.tl,drivers/gen.tl dst=@tests:dst"; TEST=t_gen ;;
    consensus)
      MFILES="src-tl/proto/simplex.tl src-tl/consensus/simplex.tl src-tl/consensus/codec.tl src-tl/consensus/verify.tl"
      PROGS="simplex_codec=@tests:simplex_codec simplex_dst=@tests:simplex_dst simplex_elect=@tests:simplex_elect proto_dst=@tests:proto_dst proto_mc=@tests:proto_mc proto_mc_sym=@tests:proto_mc_sym proto_ext_dst=@tests:proto_ext_dst"
      TEST=t_tltests ;;
    *) echo "mutate: unknown area $1 (areas: exec fee store tl0c gen consensus)" >&2; exit 2 ;;
  esac
}

# The site finder (awk): one line per site, tab-separated:
# FILE LINE OP K SCHEMA, SCHEMA being the rewritten line with @K@ for the
# mutant number.
SITES_AWK='
function rtrim(s) { sub(/[ \t]+$/, "", s); return s }
function nth(s, pat, k,   i, p, off) {
  off = 0
  for (i = 1; i <= k; i++) { p = index(substr(s, off + 1), pat); if (p == 0) return 0; off += p }
  return off
}
function count(s, pat,   n, p) {
  n = 0
  while ((p = index(s, pat)) > 0) { n++; s = substr(s, p + length(pat)) }
  return n
}
function repl(s, pat, rep, k,   p) {
  p = nth(s, pat, k); if (p == 0) return s
  return substr(s, 1, p - 1) rep substr(s, p + length(pat))
}
# decimal literal tokens, not part of an identifier or a hex literal
function lits(s,   i, c, prev, n, st) {
  n = 0; i = 1
  while (i <= length(s)) {
    c = substr(s, i, 1); prev = (i > 1) ? substr(s, i - 1, 1) : " "
    if (c ~ /[0-9]/ && prev !~ /[A-Za-z0-9_]/) {
      st = i; while (i <= length(s) && substr(s, i, 1) ~ /[0-9]/) i++
      if (substr(s, i, 1) !~ /[A-Za-z_x]/ && i - st < 15) { n++; LS[n] = st; LE[n] = i - 1 }
      continue
    }
    i++
  }
  return n
}
function emit(op, k, mut, orig) {
  if (kind == "if") sch = ind pre "if (tlmut == @K@ && (" mut ")) || (tlmut != @K@ && (" orig ")) {"
  else if (kind == "while") sch = ind "while (tlmut == @K@ && (" mut ")) || (tlmut != @K@ && (" orig "))" tail
  else if (kind == "let") sch = ind "let " lname " = 0; if tlmut == @K@ { " lname " = " mut "; } else { " lname " = " orig "; }"
  else sch = ind "if tlmut == @K@ { " mut " } else { " orig " }"
  printf "%s\t%d\t%s\t%d\t%s\n", FILENAME, FNR, op, k, sch
}
function ops(x,   i, n, k, v) {
  for (i = 1; i <= NOP; i++) {
    n = count(x, OPF[i])
    for (k = 1; k <= n; k++) emit(OPN[i], k, repl(x, OPF[i], OPT[i], k), x)
  }
  n = lits(x)
  for (k = 1; k <= n; k++) {
    v = substr(x, LS[k], LE[k] - LS[k] + 1) + 0
    emit("litp", k, substr(x, 1, LS[k] - 1) (v + 1) substr(x, LE[k] + 1), x)
    if (v > 0) emit("litm", k, substr(x, 1, LS[k] - 1) (v - 1) substr(x, LE[k] + 1), x)
  }
}
BEGIN {
  split("eq ne lt le gt ge and or add sub mul div shl shr band bor", OPN, " ")
  split(" == @ != @ < @ <= @ > @ >= @ && @ || @ + @ - @ * @ / @ << @ >> @ & @ | ", OPF, "@")
  split(" != @ == @ <= @ < @ >= @ > @ || @ && @ - @ + @ + @ * @ >> @ << @ | @ & ", OPT, "@")
  NOP = 16
}
FNR == 1 { depth = 0; infn = 0; prevend = "{" }
{
  line = $0
  code = line; p = index(code, "//"); if (p > 0) code = substr(code, 1, p - 1)
  code = rtrim(code)
  if (code == "") next
  t = code; gsub(/'"'"'[{}]'"'"'/, "", t)
  opens = gsub(/\{/, "{", t); closes = gsub(/\}/, "}", t)
  if (depth == 0 && code ~ /(^|[ \t@)])fn [a-z_]/) infn = 1
  boundary = (prevend == "{" || prevend == "}" || prevend == ";")
  if (infn && depth > 0 && boundary && index(line, "\"") == 0 && index(line, "\t") == 0 && index(code, "'"'"'/") == 0) {
    match(code, /^[ ]*/); ind = substr(code, 1, RLENGTH); body = substr(code, RLENGTH + 1)
    kind = ""
    if (body ~ /^(\} else )?if .* \{$/) {
      kind = "if"; pre = ""; b = body
      if (b ~ /^\} else /) { pre = "} else "; b = substr(b, 8) }
      c = substr(b, 4, length(b) - 5)
      ops(c); emit("if0", 1, "0", c); emit("if1", 1, "1", c)
    } else if (body ~ /^while .* fuel [A-Za-z0-9_]+ \{$/) {
      kind = "while"; b = substr(body, 7); q = nth(b, " fuel ", count(b, " fuel "))
      c = substr(b, 1, q - 1); tail = substr(b, q)
      ops(c)
    } else if (body ~ /^let [a-z_][a-z_0-9]* = .*;$/ && opens == 0 && closes == 0) {
      kind = "let"; b = substr(body, 5); q = index(b, " = ")
      lname = substr(b, 1, q - 1); c = substr(b, q + 3); c = substr(c, 1, length(c) - 1)
      ops(c)
    } else if (body ~ /;$/ && body !~ /^(let|\}|const|var) / && opens == 0 && closes == 0) {
      kind = "stmt"
      ops(body)
      if (body !~ /^(return|break|continue)[ ;]/) emit("del", 1, "", body)
      if (body == "return 0;") emit("ret", 1, "return 1;", body)
      if (body == "return 1;") emit("ret", 1, "return 0;", body)
    }
  }
  depth += opens - closes
  if (depth <= 0) { depth = 0; infn = 0 }
  prevend = substr(code, length(code), 1)
}'

sites() { awk "$SITES_AWK" "$@"; }

# Sample N sites, one per (file, line), by a Park-Miller stream on SEED
# (literal sites, the most numerous, at a third of the others' weight).
sample() { # sites.tsv N SEED
  awk -F'\t' -v seed="$3" 'BEGIN { x = seed % 2147483647; if (x <= 0) x = 1 }
    { x = (x * 16807) % 2147483647; if ($3 ~ /^lit/ && x % 3 != 0) next; printf "%d\t%s\n", x, $0 }' "$1" | sort -n -k1,1 |
    cut -f2- | awk -F'\t' -v n="$2" '!seen[$1 ":" $2]++ && c < n { c++; print }'
}

# Build program NAME from LIST (paths relative to the scratch tree) with
# mutsel and tlmut_init(); on a compile error at or below a sampled line of
# the same file, drop that site (restoring the original line) and retry.
build_prog() { # name list...
  local name=$1; shift
  local f tries=0
  while :; do
    : > "$W/build.$name.src"; : > "$W/build.$name.map"
    local off=0
    for f in src-tl/tests/lib/mutsel.tl "$@"; do
      if grep -q '^fn main() -> u64 {$' "$W/$f"; then
        sed 's/^fn main() -> u64 {$/fn main() -> u64 { tlmut_init();/' "$W/$f" >> "$W/build.$name.src"
      else cat "$W/$f" >> "$W/build.$name.src"; fi
      printf '\n\034' >> "$W/build.$name.src"
      echo "$off $f" >> "$W/build.$name.map"
      off=$((off + $(wc -l < "$W/$f") + 1))
    done
    if "$TL0C" build0 < "$W/build.$name.src" > "$MB/$name" 2> "$W/build.$name.err"; then
      chmod +x "$MB/$name"; return 0
    fi
    tries=$((tries + 1))
    local gl en
    gl=$(sed -n 's/.*error \([0-9]*\) line \([0-9]*\).*/\2/p' "$W/build.$name.err" | head -1)
    en=$(sed -n 's/.*error \([0-9]*\) line.*/\1/p' "$W/build.$name.err" | head -1)
    if [ -z "$gl" ] || [ $tries -ge 60 ]; then echo "mutate: build $name failed: $(head -c 300 "$W/build.$name.err")" >&2; return 1; fi
    local fl file ln id
    fl=$(awk -v g="$gl" '$1 < g { o = $1; f = $2 } END { print f, g - o }' "$W/build.$name.map")
    file=${fl% *}; ln=${fl#* }
    id=$(awk -F'\t' -v f="$file" -v l="$ln" '$2 == f && $3 <= l && $3 + 0 > best { best = $3 + 0; id = $1 } END { print id }' "$OUT/active.tsv")
    if [ -z "$id" ]; then echo "mutate: build $name: error $en at $file:$ln, no sampled site to drop" >&2; return 1; fi
    echo "mutate: build $name: error $en at $file:$ln, dropping mutant $id" >&2
    drop_site "$id" "compile-error-$en"
  done
}

drop_site() { # id why
  local row file line
  row=$(awk -F'\t' -v id="$1" '$1 == id' "$OUT/active.tsv")
  file=$(echo "$row" | cut -f2); line=$(echo "$row" | cut -f3)
  awk -v l="$line" -v src="$OUT/orig/$file" 'BEGIN { while ((getline s < src) > 0) { n++; L[n] = s } }
    FNR == l { print L[l]; next } { print }' "$W/$file" > "$W/$file.tmp" && mv "$W/$file.tmp" "$W/$file"
  awk -F'\t' -v id="$1" '$1 != id' "$OUT/active.tsv" > "$OUT/active.tmp" && mv "$OUT/active.tmp" "$OUT/active.tsv"
  printf '%s\tDROPPED\t%s\n' "$1" "$2" >> "$OUT/dropped.tsv"
}

# Tests: run in the scratch tree with TLMUT set; exit 0 when all pass.
t_evm() {
  local o tot rc t
  for t in $EXTRA; do runlines "$t" "$MB/$t" || return 1; done
  o=$(mktemp -d "$W/evm.XXXXXX")
  PREBUILT=$MB/statetest JOBS=1 TIMEOUT=120 OUT=$o bash tests/evm/run.sh > "$o/log" 2>&1
  tot=$(grep '^TOTAL' "$o/log" | sed 's/ (details.*//')
  echo "evm $tot"
  echo "$tot" | awk '{ split($3, a, "/"); exit !(a[2] > 0 && a[1] == a[2] && NF == 4) }'
  rc=$?; rm -rf "$o"; return $rc
}

# The tl0 programs of tests/tl0 (scripts/test.sh's loop) with compiler $1.
tl0_progs() {
  local C=$1 f d
  d=$(mktemp -d "$W/tl0.XXXXXX")
  for f in tests/tl0/*.tl; do
    local exp_exit=0 exp_out= has_out=0 stdin= args= mode=run line code
    while IFS= read -r line; do
      case $line in
        "// expect: exit "*) exp_exit=${line#// expect: exit } ;;
        "// expect: trap"*) mode=trap ;;
        "// expect: reject"*) mode=reject ;;
        "// expect: args "*) args=${line#// expect: args } ;;
        "// expect: stdout "*) has_out=1; exp_out=${line#// expect: stdout }; exp_out=${exp_out#\"}; exp_out=${exp_out%\"} ;;
        "// expect: stdin "*) stdin=${line#// expect: stdin }; stdin=${stdin#\"}; stdin=${stdin%\"} ;;
      esac
    done < "$f"
    { cat "$f"; printf '\n\034'; } > "$d/p.src"
    if timeout 60 "$C" build0 < "$d/p.src" > "$d/p" 2> /dev/null; then
      [ $mode = reject ] && { echo "tl0 $f: compiled, expected reject"; rm -rf "$d"; return 1; }
    else
      [ $mode = reject ] && continue
      echo "tl0 $f: compile failed"; rm -rf "$d"; return 1
    fi
    chmod +x "$d/p"; printf '%b' "$stdin" > "$d/in"
    # shellcheck disable=SC2086
    (cd "$d" && exec timeout 30 ./p $args) < "$d/in" > "$d/out" 2> /dev/null
    code=$?
    if [ $mode = trap ]; then
      [ $code = 132 ] || { echo "tl0 $f: exit $code, wanted trap"; rm -rf "$d"; return 1; }
      continue
    fi
    [ "$code" = "$exp_exit" ] || { echo "tl0 $f: exit $code"; rm -rf "$d"; return 1; }
    if [ $has_out = 1 ]; then
      printf '%b' "$exp_out" > "$d/exp"
      cmp -s "$d/out" "$d/exp" || { echo "tl0 $f: stdout"; rm -rf "$d"; return 1; }
    fi
  done
  rm -rf "$d"
}

# The lines of src-tl/tests/NAME.run (scripts/test.sh's format) against BIN.
runlines() { # name bin
  local nm=$1 bin=$2 line runs=src-tl/tests/$1.run code
  [ -f "$runs" ] || { timeout 300 "$bin" > /dev/null 2>&1 < /dev/null; return; }
  local B=$MB
  while IFS= read -r line <&3; do
    case $line in "#"*) continue ;; esac
    local want_code=0 args gold inp=/dev/null
    case $line in "!"*) want_code=${line%% *}; want_code=${want_code#!}; line=${line#* } ;; esac
    args=${line%%=>*}; gold=
    [ "$args" = "$line" ] || gold=${line#*=> }
    case $args in *" < "*) inp=$ROOT/$(echo ${args##*< }); args=${args% < *} ;; esac
    eval "set -- $args"
    timeout 300 "$bin" "$@" > "$W/rl.$TLMUT.out" 2> "$W/rl.$TLMUT.err" < "$inp"
    code=$?
    [ $want_code = 0 ] || cat "$W/rl.$TLMUT.err" >> "$W/rl.$TLMUT.out"
    [ $code = $want_code ] || { echo "$nm $args: exit $code"; return 1; }
    case $gold in
      "") ;;
      "sha256 "*) [ "$(sha256sum < "$W/rl.$TLMUT.out" | cut -d' ' -f1)" = "${gold#sha256 }" ] || { echo "$nm $args: sha256"; return 1; } ;;
      *) cmp -s "$W/rl.$TLMUT.out" "$ROOT/$gold" || { echo "$nm $args: stdout"; return 1; } ;;
    esac
  done 3< "$runs"
}

t_tl0c() {
  # the mutant compiler builds tlc from the original sources: equal to seed/tlc
  # (FAST=1: only this)
  timeout 600 "$MB/tlc" build0 < "$W/orig.src" > "$W/stage.$TLMUT" 2> /dev/null || { rm -f "$W/stage.$TLMUT"; echo "fixpoint: build failed"; return 1; }
  cmp -s "$W/stage.$TLMUT" "$ROOT/seed/tlc" || { rm -f "$W/stage.$TLMUT"; echo "fixpoint: differs"; return 1; }
  rm -f "$W/stage.$TLMUT"
  [ "${FAST:-0}" = 0 ] || return 0
  tl0_progs "$MB/tlc" || return 1
  runlines safety "$MB/tlc" || return 1
  runlines tlc "$MB/tlc" || return 1
  runlines flow "$MB/tlc" || return 1
}

# The gen goldens (scripts/test.sh's golden loop for the gen driver),
# compared with bash builtins (one process per case: a loaded machine
# forks slowly); FAST=1 runs every 8th case and no DST.
t_gen() {
  local o c code i=0 g=$W/g.$TLMUT.out
  local -a E G
  for o in "$W"/golden/gen/*.out; do
    i=$((i + 1))
    [ "${FAST:-0}" = 0 ] || [ $((i % 8)) = 0 ] || continue
    c=${o%.out}
    "$MB/gen" < "$c.in" > "$g" 2> /dev/null
    code=$?
    mapfile -t E < "$o"; mapfile -t G < "$g"
    case ${E[0]:-} in
      "#reject-error"*) [ $code = 1 ] && [[ ${G[${#G[@]}-1]:-} == "error "* ]] ;;
      "#nonzero"*) [ $code != 0 ] ;;
      *) G+=("exit $code"); [ "${#E[@]}" = "${#G[@]}" ] && [ "${E[*]}" = "${G[*]}" ] ;;
    esac || { echo "golden gen ${c##*/}"; return 1; }
  done
  [ "${FAST:-0}" = 1 ] || runlines dst "$MB/dst"
}

t_tltests() {
  local p
  for p in $PROGS; do runlines "${p%%=*}" "$MB/${p%%=*}" || return 1; done
}

# report OUT LABEL: report.tsv (every chosen site: status, time, the last
# test line, the site) and the summary, also of an interrupted run.
report() {
  local O=$1 k s u d tot
  sort -n "$O/results.tsv" -o "$O/results.tsv"
  awk -F'\t' 'FILENAME ~ /results/ { st[$1] = $2 "\t" $3 "\t" $4; next }
    FILENAME ~ /dropped/ { st[$1] = "DROPPED\t\t" $3; next }
    { printf "%d\t%s\t%s:%s\t%s#%s\n", FNR, (FNR in st) ? st[FNR] : "NOTRUN\t\t", $1, $2, $3, $4 }' \
    "$O/results.tsv" "$O/dropped.tsv" "$O/chosen.tsv" > "$O/report.tsv"
  k=$(grep -c '	KILLED' "$O/report.tsv"); s=$(grep -c '	SURVIVED' "$O/report.tsv")
  u=$(grep -c '	UNBUILT' "$O/report.tsv"); d=$(grep -c '	DROPPED' "$O/report.tsv")
  tot=$((k + s + u))
  echo "$2: $tot mutants, killed $k, survived $s, unbuilt $u (dropped at compile: $d); kill rate $(( tot ? 100 * k / tot : 0 ))%" | tee "$O/summary"
}

case ${1:-} in
  sites) shift; sites "$@" ;;
  areas) for a in exec fee store tl0c gen consensus; do area $a; echo "$a: $MFILES"; done ;;
  run)
    AREA=${2:?area}; N=${3:-60}; SEED=${4:-1}
    area "$AREA"
    [ -z "${MUT_FILES:-}" ] || MFILES=$MUT_FILES
    OUT=${OUT:-${TMPDIR:-/tmp}/tlmut.$AREA}
    rm -rf "$OUT"; mkdir -p "$OUT"
    W=$OUT/tree; MB=$OUT/bin; mkdir -p "$W" "$MB"
    if [ -n "${REV:-}" ]; then git archive "$REV" | tar -xf - -C "$W"
    else git ls-files -z | tar --null -T - -cf - | tar -xf - -C "$W"; fi
    mkdir -p "$W/src-tl/tests/lib"; cp src-tl/tests/lib/mutsel.tl "$W/src-tl/tests/lib/mutsel.tl"
    for f in $(cat "$W/seed/FILES"); do cat "$W/src-tl/$f"; printf '\n\034'; done > "$W/orig.src"
    (cd "$W" && sh scripts/golden.sh unpack "$W/golden" > /dev/null 2>&1)
    # shellcheck disable=SC2086
    (cd "$W" && sites $MFILES) > "$OUT/sites.tsv"
    mkdir -p "$OUT/orig"
    for f in $MFILES; do mkdir -p "$OUT/orig/$(dirname "$f")"; cp "$W/$f" "$OUT/orig/$f"; done
    if [ -n "${SITES:-}" ]; then
      awk -F'\t' 'NR == FNR { want[$1 "\t" $2 "\t" $3 "\t" $4] = 1; next } ($1 "\t" $2 "\t" $3 "\t" $4) in want' \
        <(tr ' ' '\t' < "$SITES") "$OUT/sites.tsv" > "$OUT/chosen.tsv"
    else
      sample "$OUT/sites.tsv" "$N" "$SEED" > "$OUT/chosen.tsv"
    fi
    awk -F'\t' '{ printf "%d\t%s\t%s\t%s\t%s\n", NR, $1, $2, $3, $4 }' "$OUT/chosen.tsv" > "$OUT/active.tsv"
    : > "$OUT/dropped.tsv"
    awk -F'\t' '{ s = $5; gsub(/@K@/, NR, s); print $1 "\t" $2 "\t" s }' "$OUT/chosen.tsv" |
      while IFS=$'\t' read -r f l s; do
        awk -v l="$l" -v s="$s" 'BEGIN { gsub(/\\/, "\\\\", s) } FNR == l { print s; next } { print }' "$W/$f" > "$W/$f.tmp" && mv "$W/$f.tmp" "$W/$f"
      done
    cd "$W"
    # the exec areas also run every src-tl/tests/exec_*.files test of the
    # tree, the store area every store_*.files one too
    EXTRA=
    if [ "$TEST" = t_evm ]; then
      pat="exec_*"; [ "$AREA" = store ] && pat="exec_* store_*"
      for f in $(for g in $pat; do echo src-tl/tests/$g.files; done); do [ -f "$f" ] || continue; f=${f##*/}; EXTRA="$EXTRA ${f%.files}"; PROGS="$PROGS ${f%.files}=@tests:${f%.files}"; done
    fi
    : > "$OUT/built"
    for p in $PROGS; do
      name=${p%%=*}; spec=${p#*=}
      case $spec in
        @exec:*) list=$(exec_list; echo "${spec#@exec:}") ;;
        @tlc) list=$(for f in $(cat seed/FILES); do echo "src-tl/$f"; done) ;;
        @tests:*) list=$(for f in $(bash scripts/list.sh "src-tl/tests/${spec#@tests:}.files"); do echo "src-tl/$f"; done) ;;
        *) list=$(echo "$spec" | tr ',' '\n' | sed 's|^|src-tl/|') ;;
      esac
      echo "$list" >> "$OUT/built"
      # shellcheck disable=SC2086
      build_prog "$name" $list || exit 1
    done
    ROOT=$W
    export -f t_evm t_tl0c t_gen t_tltests tl0_progs runlines
    export W MB ROOT PROGS TIMEOUT OUT TEST EXTRA
    TLMUT=0 $TEST > "$OUT/base.log" 2>&1 || { echo "mutate: the unmutated build fails $AREA's tests: $(tail -3 "$OUT/base.log")"; exit 1; }
    runone() {
      local id=$1 f=$2 s t0
      if ! grep -qx "$f" "$OUT/built"; then s=UNBUILT
      else
        t0=$(date +%s)
        # the fast subset first; a survivor of it runs the full tests
        if TLMUT=$id FAST=1 timeout "$TIMEOUT" bash -c "$TEST" > "$OUT/m$id.log" 2>&1 &&
           TLMUT=$id FAST=0 timeout "$TIMEOUT" bash -c "$TEST" > "$OUT/m$id.log" 2>&1; then s=SURVIVED; else s=KILLED; fi
        s="$s	$(( $(date +%s) - t0 ))s	$(tail -n 1 "$OUT/m$id.log" | cut -c1-120)"
      fi
      printf '%s\t%s\n' "$id" "$s"
    }
    export -f runone
    : > "$OUT/results.tsv"
    cut -f1,2 "$OUT/active.tsv" | xargs -P "$JOBS" -n 2 bash -c 'runone "$1" "$2" >> "$OUT/results.tsv"' _
    report "$OUT" "area $AREA seed $SEED"
    ;;
  report) report "${2:?OUT}" "${2##*/}" ;;
  *) sed -n '2,28p' "$0"; exit 2 ;;
esac
