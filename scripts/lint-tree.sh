#!/bin/sh
# Tree lints for the repository's own files, run by scripts/test.sh's core
# group (lint/tree) and, on trees with each bug put back, by
# tests/harness/guards.sh:
#
#   doc ends        the long, often rewritten docs end with their end line,
#                   "<!-- end: PATH; ... -->", last. Two rewrites of
#                   docs/REAL_STATE.md from a cut-off copy (e28baa34,
#                   a433e0cd8) dropped its last 2,364 and 520 lines: a doc
#                   without its end line fails. A doc with lines after its
#                   end line (rows appended at the end of the file instead of
#                   in their table, as docs/TYPES_LEDGER.md got from
#                   8202b934 on) fails too, naming them; --fix moves them
#                   above the end line, to the end of the last section, and
#                   says so (check which table they belong in).
#   merge markers   no tracked text file has a conflict marker line
#                   (0b400075: tests/node/pc/p384.sh was committed with one)
#   units copy      src-tl/units.tl declares the same domain units as
#                   src-tl/rt.tl, line for line: programs that do not list
#                   rt.tl (the store drivers and canaries) list units.tl,
#                   and a unit added to one alone broke the other's builds
#                   (9c96a0f7 declared them in rt.tl only: the store group
#                   stopped building, error 24).
#   xr flags        no store of an xe record's flags word (XR_COLF)
#                   outside src-tl/xe/xe_rec.tl but of xe_rec.tl's
#                   xr_colf_set, xr_colf_or or xr_colf_of, so their calls
#                   are the list of flag rewriters, and a verdict's keep
#                   mask XAD_FLKEEP read only by xe_adm.tl's xad_vkeep:
#                   6abe707's verdict rewrite dropped the calldata offset's
#                   low bit in a raw store with its own mask (the test and
#                   bench drivers, src-tl/tests and drivers/, model or plant
#                   records).
#   generic env     no script takes BIN or ONLY from the environment
#                   (${BIN:-...}, ${ONLY-...}) but the few whose interface
#                   they are: scripts/test.sh and its runners select tests
#                   by ONLY, so a script reading its own input from ONLY
#                   ran under test.sh with test.sh's value (3814e95c), and
#                   a bare BIN ran whatever binary the host's environment
#                   named BIN (aa9a8fe0, 1967b171). Name the variable for
#                   what it is (FOLLOW_BIN, TL_VAL_BIN, XE_M1_INPUTS).
#   import room     src-tl/node/import.tl's block path tests the store's
#                   journal room again after xe's write-back: after
#                   "xe_leave();" and "exec_block_end(env)" the function has
#                   "if state_room() == 2 {" with "return ImpErr.UnavCap;"
#                   next. xe's write-back and the block's end write after the
#                   transactions' test, and a write the store refused for a
#                   full journal leaves a block whose revert is not exact. No
#                   test build links import.tl with the journal cap
#                   (TL_V3T_JCAP), so nothing else fails without it
#                   (bugrev/import_room_after_xe).
#
# usage: sh scripts/lint-tree.sh [--fix] [ROOT]   prints "lint-tree: ok" or
# each problem, exit 1
set -u
fix=0; [ "${1:-}" = --fix ] && { fix=1; shift; }
R=${1:-$(cd "$(dirname "$0")/.." && pwd)}
cd "$R"
bad=0
for f in docs/REAL_STATE.md docs/EXEC_ENGINE.md docs/ARCHITECTURE.md docs/BUGS.md docs/TYPES_LEDGER.md; do
  [ -f "$f" ] || continue
  grep -q "^<!-- end: $f[;] .*-->\$\|^<!-- end: $f -->\$" "$f" || { echo "lint-tree: $f has no end line '<!-- end: $f; add new rows and sections above this line -->' (cut off? restore its tail from git)"; bad=1; }
done
for f in docs/*.md docs/*/*.md; do
  [ -f "$f" ] || continue
  e=$(grep -n "^<!-- end: $f[;] .*-->\$\|^<!-- end: $f -->\$" "$f" | tail -n 1 | cut -d: -f1)
  [ -n "$e" ] || continue
  n=$(wc -l < "$f"); after=$((n - e))
  # blank lines after it are harmless
  [ "$after" -gt 0 ] && [ -z "$(tail -n "$after" "$f" | tr -d ' \t\n')" ] && after=0
  [ "$after" -gt 0 ] || continue
  if [ $fix = 1 ]; then
    { head -n $((e - 1)) "$f"; tail -n "$after" "$f" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}'; echo; sed -n "${e}p" "$f"; } > "$f.lint" && mv "$f.lint" "$f"
    echo "lint-tree: fixed: moved the $after lines after $f's end line above it (the end of its last section: check they belong there)"
  else
    echo "lint-tree: $f has $after lines after its end line (line $e), first: '$(sed -n "$((e + 1)),\$p" "$f" | grep -m1 . | cut -c1-80)': add new rows and sections above the end line, which stays last (sh scripts/lint-tree.sh --fix moves them)"
    bad=1
  fi
done
if git -C "$R" rev-parse --is-inside-work-tree > /dev/null 2>&1; then files=$(git -C "$R" ls-files); else files=$(find . -type f ! -path './.git/*' | sed 's|^\./||'); fi
m=$(printf '%s\n' "$files" | grep -v '^seed/\|\.gz$\|\.tgz$\|\.bin$' | tr '\n' '\0' | xargs -0 grep -lIE '^(<<<<<<< |>>>>>>> )' 2> /dev/null | head -5)
[ -z "$m" ] || { echo "lint-tree: merge conflict markers in: $(echo $m)"; bad=1; }
# generic env names: the scripts whose interface they are
genv_ok='scripts/test.sh tests/bugrev/run.sh tests/oracle/run.sh tests/launcher/reference.sh'
g=$(printf '%s\n' "$files" | grep -E '[.](sh|run|heavy)$' | while read -r f; do
  case " $genv_ok " in *" $f "*) continue ;; esac
  [ -f "$f" ] && grep -nE '[$][{](BIN|ONLY)(:?[-=?+])' "$f" | grep -v '^[0-9]*:[[:space:]]*#' | sed "s|^|$f:|" | head -2
done | head -5)
[ -z "$g" ] || { echo "lint-tree: a script takes a generic name from the environment (test.sh selects tests by ONLY; BIN is whatever the host set): $(echo "$g" | cut -c1-120 | tr '\n' ';') name it for what it is (FOLLOW_BIN, TL_VAL_BIN, XE_M1_INPUTS)"; bad=1; }
x=$(printf '%s\n' "$files" | grep '^src-tl/.*\.tl$' | grep -v '^src-tl/tests/\|/drivers/\|^src-tl/xe/xe_rec\.tl$' | while read -r f; do [ -f "$f" ] && grep -nE 'store64\([^;]*XR_COLF' "$f" | grep -vE 'store64\([a-z0-9_]+ \+ XR_COLF, (xr_colf_set|xr_colf_or|xr_colf_of)\(' | sed "s|^|$f:|" | head -2; done | head -5)
[ -z "$x" ] || { echo "lint-tree: a raw store of an xe record's flags word: $(echo "$x" | cut -c1-120 | tr '\n' ';') store xe_rec.tl's xr_set_colf, or a value of xr_colf_set, xr_colf_or or xr_colf_of"; bad=1; }
k=$(printf '%s\n' "$files" | grep '^src-tl/.*\.tl$' | grep -v '^src-tl/tests/\|/drivers/' | while read -r f; do [ -f "$f" ] && grep -n 'XAD_FLKEEP' "$f" | grep -vE '^[0-9]+:(const XAD_FLKEEP = |@expand fn xad_vkeep\(|// )' | sed "s|^|$f:|" | head -2; done | head -5)
[ -z "$k" ] || { echo "lint-tree: a verdict's keep mask read outside xad_vkeep: $(echo "$k" | cut -c1-120 | tr '\n' ';') compute the verdict's flags with xe_adm.tl's xad_vkeep"; bad=1; }
if [ -f src-tl/node/import.tl ]; then
  ir=$(awk '
    /^[ \t]*xe_leave\(\);/ { if (s == 0) s = 1; next }
    s == 1 && /exec_block_end\(env\)/ { s = 2; next }
    s == 2 && /^}/ { exit }
    s == 2 && /^[ \t]*if state_room\(\) == 2 \{/ { s = 3; next }
    s == 3 { if ($0 ~ /^[ \t]*return ImpErr\.UnavCap;/) ok = 1; exit }
    END { if (ok) print "ok"; else if (s < 2) print "no xe_leave(); then exec_block_end(env)"; else print "no state_room() == 2 test returning ImpErr.UnavCap after them" }' src-tl/node/import.tl)
  [ "$ir" = ok ] || { echo "lint-tree: src-tl/node/import.tl's block path: $ir: test 'if state_room() == 2 { return ImpErr.UnavCap; }' after xe_leave() and exec_block_end(env), so a write xe's write-back or the block's end made into a full journal fails the block"; bad=1; }
fi
if [ -f src-tl/units.tl ] && [ -f src-tl/rt.tl ] && [ "$(grep '^unit ' src-tl/rt.tl)" != "$(grep '^unit ' src-tl/units.tl)" ]; then
  echo "lint-tree: src-tl/units.tl and src-tl/rt.tl declare different units: keep their 'unit' lines identical"; bad=1
fi
[ $bad = 0 ] && echo "lint-tree: ok"
exit $bad
