#!/bin/sh
# Every fatal exit names itself (tl0c/gen.tl t0_fatal_rt, TL_FATAL=1, which
# src-tl/node/sources.sh sets for the node's builds) and a parent names a
# child that failed (src-tl/rt.tl rt_child): builds tests/node/fatal/
# fatal.tl after src-tl/rt.tl with TL_FATAL=1 and with TL_FATAL=0 and
# checks each mode's stderr and exit code, and that scripts/fatal-sym.sh
# names both addresses from the build's syms.
#   usage: sh tests/node/fatal/run.sh [stdin-build0 compiler]
set -u
cd "$(dirname "$0")/../../.."
TLC=${1:-seed/tlc}
case $TLC in /*) ;; *) [ -x "$TLC" ] && TLC=$PWD/$TLC ;; esac
T=$(mktemp -d "${TMPDIR:-/tmp}/fatal.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
{ cat src-tl/rt.tl; printf '\n\034'; cat tests/node/fatal/fatal.tl; printf '\n\034'; } > "$T/in.tl"
TL_FATAL=1 "$TLC" build0 < "$T/in.tl" > "$T/f1" 2> "$T/b1.err" || { echo "FAIL build TL_FATAL=1: $(head -c 300 "$T/b1.err")"; exit 1; }
TL_FATAL=1 "$TLC" build0 syms < "$T/in.tl" > "$T/f1.syms" 2> "$T/b1.err" || { echo "FAIL syms: $(head -c 300 "$T/b1.err")"; exit 1; }
TL_FATAL=0 "$TLC" build0 < "$T/in.tl" > "$T/f0" 2> "$T/b0.err" || { echo "FAIL build TL_FATAL=0: $(head -c 300 "$T/b0.err")"; exit 1; }
env -u TL_FATAL "$TLC" build0 < "$T/in.tl" > "$T/fu" 2> /dev/null || { echo "FAIL build without TL_FATAL"; exit 1; }
chmod +x "$T/f1" "$T/f0" "$T/fu"
pass=0; fail=0
ok() { pass=$((pass + 1)); echo "PASS $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1: $2"; }
run() { # bin args...: stderr in $T/err, rc in $rc
  b=$1; shift
  "$b" "$@" > /dev/null 2> "$T/err"; rc=$?
}
H='0x[0-9a-f]\{16\}'
cmp -s "$T/f0" "$T/fu" && ok "TL_FATAL=0 is the default ELF" || bad "TL_FATAL=0" "differs from the build without TL_FATAL"
# rt_fatal(77): its line, then exit 77
run "$T/f1"
if [ "$rc" = 77 ] && [ "$(wc -l < "$T/err")" = 1 ] && grep -q "^fatal: code 77 at $H from $H\$" "$T/err"; then ok "rt_fatal(77) says 'fatal: code 77 at S from C' and exits 77"; else bad "rt_fatal(77)" "rc=$rc stderr=$(head -c 200 "$T/err")"; fi
sym=$(sh scripts/fatal-sym.sh "$T/f1.syms" "$T/err")
case $sym in
  *"?"*) bad "fatal-sym" "$sym" ;;
  *" (rt_fatal+0x"*", from fx_site"*|*" (fx_site"*", from main+0x"*|*" (main+0x"*", from _start+0x"*) ok "fatal-sym names S and C: $(echo "$sym" | sed 's/.* (/(/')" ;;
  *) bad "fatal-sym" "$sym" ;;
esac
# the same without TL_FATAL: silent, exit 77
run "$T/f0"
if [ "$rc" = 77 ] && [ ! -s "$T/err" ]; then ok "TL_FATAL=0: rt_fatal(77) exits 77 silently"; else bad "TL_FATAL=0 rt_fatal" "rc=$rc stderr=$(head -c 200 "$T/err")"; fi
# a child that exits 7: its own fatal line, then the parent's
run "$T/f1" a
if [ "$rc" = 0 ] && grep -q "^fatal: code 7 at $H from $H\$" "$T/err" && grep -q '^child r3 pid [1-9][0-9]* exited code 7$' "$T/err"; then ok "a child exiting 7: 'child r3 pid P exited code 7'"; else bad "child exit" "rc=$rc stderr=$(head -c 300 "$T/err")"; fi
# a child killed by SIGKILL
run "$T/f1" a b
if [ "$rc" = 0 ] && [ "$(wc -l < "$T/err")" = 1 ] && grep -q '^child r3 pid [1-9][0-9]* killed by signal 9$' "$T/err"; then ok "a child killed: 'child r3 pid P killed by signal 9'"; else bad "child signal" "rc=$rc stderr=$(head -c 300 "$T/err")"; fi
# a raw exit_group(5)
run "$T/f1" a b c d
if [ "$rc" = 5 ] && [ "$(wc -l < "$T/err")" = 1 ] && grep -q "^fatal: code 5 at $H from $H\$" "$T/err"; then ok "syscall6(231, 5, ..) says 'fatal: code 5' and exits 5"; else bad "exit_group(5)" "rc=$rc stderr=$(head -c 200 "$T/err")"; fi
# exit(0) says nothing
run "$T/f1" a b c
if [ "$rc" = 0 ] && [ ! -s "$T/err" ]; then ok "exit(0) is silent"; else bad "exit(0)" "rc=$rc stderr=$(head -c 200 "$T/err")"; fi
echo "fatal: $pass passed, $fail failed"
[ "$fail" = 0 ]
