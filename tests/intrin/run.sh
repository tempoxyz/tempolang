#!/bin/sh
# tests/intrin: differential tests of the syscall contracts in
# src-tl/tl0c/intrinsics.tl (its "// syscall NR name (args): contract"
# lines, the table sf_sys_ok checks call sites against) and of syscall6's
# instruction sequence. Each program (lib.tl plus one of PROGS, raw
# syscall6 sites on purpose) hands the running kernel a buffer of exactly
# the contract's size ending at a PROT_NONE page and requires the result
# is not -EFAULT (the kernel stayed inside the contract); where the kernel
# touches every byte, the same call one byte later must be -EFAULT (the
# contract is tight). No-memory entries run with scalar arguments. Every
# NR of a "// syscall" line must have a check that ran (else FAIL: a new
# contract needs its test), and README.md maps each entry to its program.
# Then tests/intrin/cpu/run.sh, when present (the CPU intrinsics).
#
# usage: tests/intrin/run.sh [TLC]   (TLC: tlc build0; default $TL0C, else
# seed/tlc). Prints PASS, FAIL or SKIP per entry and a summary line; exits
# 1 on any FAIL. Needs no root, network or io_uring (SKIP without it).
set -u
root=$(cd "$(dirname "$0")/../.." && pwd -P)
cd "$root"
tlc=${1:-${TL0C:-$root/seed/tlc}}
case $tlc in /*) ;; *) tlc=$root/$tlc ;; esac
T=$(mktemp -d "${TMPDIR:-/tmp}/intrin.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
D=tests/intrin
REG=src-tl/tl0c/intrinsics.tl
PROGS="time rw path fd mem proc sock uring"
pass=0; fail=0; skip=0
res() {
  case $1 in
    PASS) pass=$((pass + 1)) ;;
    FAIL) fail=$((fail + 1)) ;;
    SKIP) skip=$((skip + 1)) ;;
  esac
  echo "$*"
}

# Build each program (about 0.1 s each; one at a time, and once more on a
# failure, so a busy host's failed fork is no false FAIL), then run each.
b() {
  bn=$1; shift
  TL0C="$tlc" sh scripts/build0.sh -o "$T/$bn" "$@" > "$T/$bn.build" 2>&1 ||
    TL0C="$tlc" sh scripts/build0.sh -o "$T/$bn" "$@" > "$T/$bn.build" 2>&1
}
for p in $PROGS; do
  b "$p" $D/lib.tl $D/$p.tl
done
b sys6 $D/sys6.tl
: > "$T/all"
for p in $PROGS; do
  if [ ! -x "$T/$p" ]; then
    res FAIL "intrin/$p: build: $(grep -m1 -o 'error.*' "$T/$p.build" || head -c 200 "$T/$p.build")"
    continue
  fi
  (cd "$T" && exec "./$p") > "$T/$p.out" 2>&1
  code=$?
  # 0 all ok, 1 a BAD line (reported per NR below); anything else is the
  # program's own failure (setup, a signal)
  case $code in
    0|1) ;;
    *) res FAIL "intrin/$p: exit $code: $(grep -v -e ' ok$' -e ' tight$' "$T/$p.out" | head -n 2 | tr '\n' ' ')" ;;
  esac
  sed "s|^|$p |" "$T/$p.out" >> "$T/all"
done

# The registry's entries: NR and name of each "// syscall" line's items.
awk '/^\/\/ syscall / {
  sub(/^\/\/ syscall /, "")
  n = split($0, part, /[;,] /)
  for (i = 1; i <= n; i++)
    if (match(part[i], /^[0-9]+ [a-z_0-9]+( \(|:| fresh| over|$)/)) {
      split(part[i], w, /[ :]/)
      print w[1], w[2]
    }
}' "$REG" | sort -u -n -k1,1 > "$T/entries"
[ -s "$T/entries" ] || res FAIL "intrin: no \"// syscall\" entries read from $REG"

# Per entry: PASS with a check that passed and none BAD, SKIP when the
# kernel refused every check (io_uring off), FAIL otherwise.
# One awk pass (no process per entry): the entries first, then the checks.
awk 'FNR == NR { name[$1] = $2; ord[++n] = $1; next }
{
  nr = $2; v = $5; hit[nr] = 1
  if (index(" " progs[nr] " ", " " $1 " ") == 0) progs[nr] = (progs[nr] == "" ? $1 : progs[nr] " " $1)
  if (v == "ok" || v == "tight") ok[nr]++
  if (v == "tight") tight[nr]++
  if (v == "BAD") { bad[nr]++; why[nr] = why[nr] "case " $3 " got " $4 "; " }
  if (v == "SKIP") { sk[nr]++; skr[nr] = skr[nr] $4 " " }
  all[nr] = all[nr] $1 " case " $3 " " $4 " " v "; "
}
END {
  for (i = 1; i <= n; i++) {
    nr = ord[i]; e = "intrin/sys " nr " " name[nr]
    if (bad[nr]) print "FAIL " e " (" progs[nr] "): " why[nr]
    else if (ok[nr]) print "PASS " e " (" progs[nr] ": " ok[nr] " checks, " (tight[nr] + 0) " tight" (sk[nr] ? ", " sk[nr] " skipped" : "") ")"
    else if (sk[nr]) print "SKIP " e " (" progs[nr] ": " skr[nr] "refused, buffer not reached)"
    else print "FAIL " e ": no test (add one to tests/intrin and README.md)"
  }
  # a check of an NR that is no entry: a stale test or a setup failure (999)
  for (nr in hit) if (!(nr in name)) print "FAIL intrin/sys " nr ": checked but no \"// syscall\" entry: " all[nr]
}' "$T/entries" "$T/all" > "$T/fold"
while read -r v rest; do res "$v" "$rest"; done < "$T/fold"

# syscall6's instruction sequence (tl0c/gen.tl): sys6.tl's one syscall6 of
# seven distinct constants K0..K6 must compile to "mov rax, Ki; push rax"
# for each in order, then pop r9 (41 59), pop r8 (41 58), pop r10 (41 5a),
# pop rdx (5a), pop rsi (5e), pop rdi (5f), pop rax (58), syscall (0f 05):
# nr in rax and a1..a6 in rdi, rsi, rdx, r10, r8, r9, the kernel's x86-64
# order. Once in the ELF, and the program sees -ENOSYS (its number is none).
if [ -x "$T/sys6" ]; then
  want=
  for k in 11 12 13 14 15 16 17; do want="$want 48 b8 $k 00 ff ee dd cc bb aa 50"; done
  want="$want 41 59 41 58 41 5a 5a 5e 5f 58 0f 05"
  od -An -tx1 -v "$T/sys6" | tr -s ' \n' '  ' > "$T/sys6.hex"
  hits=$(grep -o -F "$want" "$T/sys6.hex" | wc -l | tr -d ' ')
  (cd "$T" && exec ./sys6) > /dev/null 2>&1
  code=$?
  if [ "$hits" = 1 ] && [ "$code" = 0 ]; then
    res PASS "intrin/syscall6 sequence (push nr, a1..a6; pop r9 r8 r10 rdx rsi rdi rax; syscall; runs to -ENOSYS)"
  else
    res FAIL "intrin/syscall6 sequence: pattern found $hits times (want 1), run exit $code (want 0)"
  fi
else
  res FAIL "intrin/syscall6 sequence: build: $(head -c 200 "$T/sys6.build")"
fi

# The CPU intrinsics' tests, when present.
if [ -f $D/cpu/run.sh ]; then
  TL0C="$tlc" sh $D/cpu/run.sh "$tlc" > "$T/cpu.out" 2>&1
  code=$?
  while read -r v rest; do
    case $v in PASS|FAIL|SKIP) res "$v" "$rest" ;; esac
  done < "$T/cpu.out"
  if [ "$code" != 0 ] && ! grep -q '^FAIL' "$T/cpu.out"; then
    res FAIL "intrin/cpu: exit $code: $(tail -n 2 "$T/cpu.out" | tr '\n' ' ')"
  fi
fi

echo "intrin: $pass passed, $fail failed, $skip skipped"
[ "$fail" = 0 ]
