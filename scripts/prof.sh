#!/bin/sh
# Self and inclusive profile of a tl0 program by function, from perf samples
# and the program's symbol file (tlc build0 syms; tests/crypto/tlc.sh writes
# OUT.syms next to OUT with TL_SYMS=1).
#   scripts/prof.sh record <bin> <perf.data> [args...] < input
#       samples on cpu-clock with frame-pointer stacks (tl0c keeps rbp frames)
#   scripts/prof.sh report <bin.syms> <perf.data> [n]
#       the top n functions (default 40) by self time, then by inclusive time
# PERF picks the perf binary (default perf), PROF_HZ the rate (default 4000).
set -eu
PERF=${PERF:-perf}
case ${1:-} in
record)
  bin=$2; data=$3; shift 3
  exec "$PERF" record -q -e cpu-clock -F "${PROF_HZ:-4000}" -g -o "$data" -- "$bin" "$@" ;;
report)
  syms=$2; data=$3; n=${4:-40}
  # perf script: a header line per sample, one line per frame (leaf first,
  # its address first), a blank line
  "$PERF" script -i "$data" -F ip 2>/dev/null | awk -v syms="$syms" -v n="$n" '
    function hex(s,   i, c, v) {
      v = 0; s = tolower(s); sub(/^0x/, "", s)
      for (i = 1; i <= length(s); i++) {
        c = index("0123456789abcdef", substr(s, i, 1)) - 1
        if (c < 0) break
        v = v * 16 + c
      }
      return v
    }
    function fn_of(a,   lo, hi, mid) {
      if (a < A[1]) return "?"
      lo = 1; hi = NS
      while (lo < hi) { mid = int((lo + hi + 1) / 2); if (A[mid] <= a) lo = mid; else hi = mid - 1 }
      return N[lo]
    }
    function flush_sample(   i) {
      if (d == 0) return
      tot++; self[S[1]]++
      split("", seen)
      for (i = 1; i <= d; i++) if (!(S[i] in seen)) { seen[S[i]] = 1; incl[S[i]]++ }
      d = 0
    }
    BEGIN { while ((getline l < syms) > 0) { split(l, f, " "); NS++; A[NS] = hex(f[1]); N[NS] = f[2] } }
    /^[ \t]*$/ { flush_sample(); next }
    $1 ~ /^[0-9a-f]+$/ { a = hex($1); d++; S[d] = (a >= 4194304 && a < 268435456) ? fn_of(a) : "[kernel]" }
    END {
      flush_sample()
      printf "samples %d\n%7s %7s  %s\n", tot, "self%", "incl%", "function"
      cmd = "sort -rn | head -n " n
      for (k in self) printf "%7.2f %7.2f  %s\n", 100 * self[k] / tot, 100 * incl[k] / tot, k | cmd
      close(cmd)
      print "-- inclusive"
      for (k in incl) printf "%7.2f  %s\n", 100 * incl[k] / tot, k | cmd
      close(cmd)
    }' ;;
*) echo "usage: scripts/prof.sh record <bin> <perf.data> [args...] | report <bin.syms> <perf.data> [n]" >&2; exit 2 ;;
esac
