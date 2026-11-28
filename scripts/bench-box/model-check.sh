#!/usr/bin/env bash
# Checks tl0c's machine model (tl0c/target_zen4.tl, read by tl0c/cost.tl)
# against the bench box's performance counters on the replay benchmark
# (scripts/bench-box/ab.sh MODES=replay: the synth chain into the full-state
# follower from the genesis snapshot, REPLAY_CORES cores, TL_PARX=cores-1).
#
#   1. builds the follower at <ref> as ab.sh does (STATE_FILES=full
#      scripts/node-follow/build.sh), keeping the program (KEEP_SRC) for
#      tlc build0 syms (function addresses) and tlc build0 insns (each
#      function's static bound and cycle estimate: "fn <name> line L ins N
#      cyc C")
#   2. replays once under perf stat (whole-run counters: cycles:u,
#      instructions:u, branches, branch misses, L1D loads and misses, the
#      events this kernel offers) and once under perf record (cycles:u,
#      instructions:u, branch-misses:u and L1-dcache-load-misses:u sampled
#      HZ times a second each, weighted by their periods)
#   3. classes every sampled instruction (objdump of the ELF) with
#      target_zen4.tl's TZ_K_* class map and prices it with the file's
#      TZ_C_* issue costs, as tz_cost does: the model's cycles for the
#      instructions that actually ran, next to the measured cycles
#
# Prints the top TOP functions by measured cycles (cycles share, millions of
# instructions, IPC, measured CPI, model CPI over the function's sampled mix,
# model/measured, the static path's cyc/ins from build0 insns, branch
# misses and L1D misses per thousand instructions), the same by class
# (instruction share, model and measured cycles; measured cycles land on
# the instruction the sample hit, with non-precise sampling's skid), and
# the overall error: the sum of model cycles over the sum of measured
# cycles. Samples outside the program's code (generated keccak, secp256k1
# and BLS code in mmapped pages) count as [jit] and stay out of the sums.
#
# usage: scripts/bench-box/model-check.sh <ref>   (from the repository root)
# env: WORK (default ~/bench-box), REPLAY_CORES (default min(16, nproc)),
#      BLOCKS / TXS / SYNTH_ACCOUNTS (synth.sh's, as ab.sh: 200 / 16000 /
#      100000), HZ (samples a second per event, default 499), TOP (default
#      30), MD (a machine description to price with, default the ref's
#      src-tl/tl0c/target_zen4.tl), NOSTAT=1 (skip the perf stat run),
#      PERF (default perf)
# Writes WORK/mc/<id>/: header, stat.txt, perf.data, report.txt, fn.tsv and
# class.tsv.
set -euo pipefail
R=$(cd "$(dirname "$0")/../.." && pwd); cd "$R"
REF=${1:?usage: model-check.sh <ref>}
WORK=${WORK:-$HOME/bench-box}; P=$(nproc)
RC=${REPLAY_CORES:-$([ "$P" -ge 16 ] && echo 16 || echo "$P")}
BLOCKS=${BLOCKS:-200}; TXS=${TXS:-16000}; SACC=${SYNTH_ACCOUNTS:-100000}
HZ=${HZ:-499}; TOP=${TOP:-30}; PERF=${PERF:-perf}
export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$PATH"

# --- build: the follower, its program, symbols and static bounds ---
git fetch -q origin '+refs/heads/*:refs/remotes/origin/*' 2> /dev/null || true
SHA=$(git rev-parse --verify "$REF^{commit}")
T=$WORK/src/$SHA; [ -d "$T" ] || git worktree add -q --detach "$T" "$SHA"
B=$WORK/mc/bin/$SHA; mkdir -p "$B"
if [ ! -x "$B/nf" ] || [ ! -s "$B/nf.insns" ]; then
  (cd "$T" && KEEP_SRC="$B/nf.src" STATE_FILES=full sh scripts/node-follow/build.sh tests/crypto/tlc.sh "$B/nf.tmp" > "$B/build.log" 2>&1) \
    || { echo "model-check: follower build failed: $(tail -3 "$B/build.log")" >&2; exit 1; }
  "$T/seed/tlc" build0 syms < "$B/nf.src" > "$B/nf.syms" &
  "$T/seed/tlc" build0 insns < "$B/nf.src" > "$B/nf.insns" 2> "$B/insns.err" || true
  wait
  mv "$B/nf.tmp" "$B/nf"
fi
MD=${MD:-$T/src-tl/tl0c/target_zen4.tl}

# --- the synth chain (ab.sh's, shared with it) ---
SY=$WORK/synth-$BLOCKS-$TXS-$SACC
if [ ! -s "$SY/stats.txt" ] || [ ! -s "$SY/genesis.snap" ]; then
  (cd "$T" && BLOCKS=$BLOCKS TXS=$TXS ACCOUNTS=$SACC CHECK=0 NF="$B/nf" sh scripts/node-replay/synth.sh "$SY" > "$SY.log" 2>&1) \
    || { echo "model-check: synth.sh failed: $(tail -3 "$SY.log")" >&2; exit 1; }
fi
NB=$(sed -n 's/.* blocks=\([0-9]*\) .*/\1/p' "$SY/stats.txt")
ID=$(date -u +%Y%m%dT%H%M%SZ)-${SHA:0:8}; O=$WORK/mc/$ID; mkdir -p "$O"
feed() { cat "$SY/base.txt"; echo "Q 1000000000 1"; echo "U $SY/genesis.snap $RC"; echo "Y $SY/chain.rlp 0 $NB"; }
check() { # check <log>: the replay matched every block
  local sm; sm=$(grep '^summary' "$1" | tail -1 || true)
  g() { echo "$sm" | tr ' ' '\n' | sed -n "s/^$1=//p"; }
  [ "$(g all_ok)" = "$NB" ] && [ "$(g state_ok)" = "$NB" ] && [ "$(g rcpt_ok)" = "$NB" ] && [ "$(g bloom_ok)" = "$NB" ] \
    || { echo "model-check: replay did not match ($1): $sm" >&2; exit 1; }
  echo "$(basename "$1") mgas_per_s=$(awk -v x="$(g mgas_per_s_x100)" 'BEGIN { printf "%.1f", x / 100 }') wall_ms=$(g wall_ms) txs=$(g txs_total)"
}
evs=""; for e in cycles:u instructions:u branches:u branch-misses:u L1-dcache-loads:u L1-dcache-load-misses:u L1-icache-load-misses:u stalled-cycles-frontend:u stalled-cycles-backend:u; do
  "$PERF" stat -x, -e "$e" -- true > /dev/null 2>&1 && evs="$evs${evs:+,}$e"
done
{
  echo "model-check ref=$REF ($SHA) md=$MD"
  echo "box cpus=$P cpu=\"$(awk -F': ' '/^model name/ { print $2; exit }' /proc/cpuinfo)\" kernel=$(uname -r) replay_cores=$RC synth=${BLOCKS}x$TXS/$SACC hz=$HZ"
} | tee "$O/header"
if [ "${NOSTAT:-0}" != 1 ]; then
  feed | TL_PARX=$((RC - 1)) taskset -c "0-$((RC - 1))" "$PERF" stat -x, -o "$O/stat.txt" -e "$evs" -- "$B/nf" > "$O/stat-replay.log" 2>&1
  check "$O/stat-replay.log" | tee -a "$O/header"
fi
rec=cycles:u,instructions:u
for e in branch-misses:u L1-dcache-load-misses:u; do case ",$evs," in *",$e,"*) rec="$rec,$e";; esac; done
feed | TL_PARX=$((RC - 1)) taskset -c "0-$((RC - 1))" "$PERF" record -q -F "$HZ" -e "$rec" -o "$O/perf.data" -- "$B/nf" > "$O/rec-replay.log" 2>&1
check "$O/rec-replay.log" | tee -a "$O/header"

# --- per instruction address: each event's count (samples x period) ---
"$PERF" script -i "$O/perf.data" -F event,ip,period 2> /dev/null | awk '
  { ev = ""; ip = ""; p = 0
    for (i = 1; i <= NF; i++) { if ($i ~ /:$/ && ev == "") { ev = $i; sub(/:.*/, "", ev) } else if ($i ~ /^[0-9]+$/ && p == 0 && ip == "") p = $i; else if ($i ~ /^[0-9a-f]+$/) ip = $i }
    if (ev == "" || ip == "") next; c[ip, ev] += p }
  END { for (k in c) { split(k, x, SUBSEP); print x[1], x[2], c[k] } }' > "$O/ips.txt"

# --- the code: objdump of the ELF (no sections; its text is the LOAD at 0x400000) ---
LO=$(awk 'NR == 1 { print $1 }' "$B/nf.syms"); HI=$(awk 'END { print $1 }' "$B/nf.syms")
objdump -D -b binary -m i386:x86-64 --adjust-vma=0x400000 --start-address=0x$LO \
  --stop-address=$(printf '0x%x' $((0x$HI + 0x10000))) "$B/nf" 2> /dev/null > "$O/dis.txt"

awk -v top="$TOP" -v md="$MD" -v syms="$B/nf.syms" -v insns="$B/nf.insns" -v ips="$O/ips.txt" -v out="$O" '
  function hex(s,   i, c, v) { v = 0; s = tolower(s); sub(/^0x/, "", s)
    for (i = 1; i <= length(s); i++) { c = index("0123456789abcdef", substr(s, i, 1)) - 1; if (c < 0) break; v = v * 16 + c }
    return v }
  function fn_of(a,   lo, hi, mid) { if (a < SA[1] || a > SEND) return "[jit]"; lo = 1; hi = NS
    while (lo < hi) { mid = int((lo + hi + 1) / 2); if (SA[mid] <= a) lo = mid; else hi = mid - 1 }
    return SN[lo] }
  # target_zen4.tl TZ_K_* classes (the comment beside each says what it holds)
  function cls(t,   a, m, ops, mem, dst) {
    split(t, a, " "); m = a[1]
    if (m ~ /^rep/) return K["STR"]
    if (m ~ /^(lock|data16|cs|ds|es|ss|notrack|bnd|addr32)$/) { m = a[2]; sub(/^[^ ]+ +/, "", t) }
    ops = t; sub(/^[^ ]+ */, "", ops); gsub(/ /, "", ops); sub(/#.*/, "", ops)
    if (m == "(bad)") return K["UNK"]
    if (m ~ /^(nop|ud2|prefetch|endbr)/) return K["NOP"]
    if (m == "syscall") return K["SYS"]
    if (ops ~ /%[xyz]mm|%k[0-7]/ || m ~ /^v/) return K["VEC"]
    if (ops ~ /%es:/) return K["STR"]
    gsub(/\([^)]*\)/, "M", ops); mem = (ops ~ /M/)
    if (m ~ /^push/) return K["PUSH"]
    if (m ~ /^pop/) return K["POP"]
    if (m ~ /^call/) return (ops ~ /^\*/) ? K["ICALL"] : K["CALL"]
    if (m ~ /^ret/) return K["RET"]
    if (m ~ /^jmp/) return K["JMP"]
    if (m ~ /^j/) return K["JCC"]
    if (m ~ /^lea/) return K["LEA"]
    if (m ~ /^i?div/) return K["DIV"]
    if (m ~ /^(i?mul|mulx)/) return K["MUL"]
    if (m ~ /^mov/) { dst = ops; sub(/.*,/, "", dst); if (dst ~ /M/) return K["STORE"]; return mem ? K["LOAD"] : K["ALU"] }
    if (m ~ /^set/) return mem ? K["STORE"] : K["ALU"]
    if (m ~ /^(shl|shr|sar|sal|rol|ror|rcl|rcr|bswap|shld|shrd)/) return mem ? K["LDOP"] : K["SHIFT"]
    return mem ? K["LDOP"] : K["ALU"] }
  BEGIN {
    while ((getline l < md) > 0) {
      if (l ~ /^const TZ_K_[A-Z0-9]+ = [0-9]+;/) { split(l, x, /[ ;=]+/); k = x[2]; sub(/^TZ_K_/, "", k); K[k] = x[3] + 0; KN[x[3] + 0] = k }
      if (l ~ /^const TZ_C_[A-Z0-9]+ = [0-9]+;/) { split(l, x, /[ ;=]+/); k = x[2]; sub(/^TZ_C_/, "", k); C[k] = x[3] + 0 }
    }
    for (k in K) COST[K[k]] = C[k] / 100
    while ((getline l < syms) > 0) { split(l, x, " "); NS++; SA[NS] = hex(x[1]); SN[NS] = x[2] }
    SEND = SA[NS] + 65536
    while ((getline l < insns) > 0) if (l ~ /^fn /) { n = split(l, x, " "); ins = ""; cy = ""
      for (i = 3; i < n; i++) { if (x[i] == "ins") ins = x[i + 1]; if (x[i] == "cyc") cy = x[i + 1] }
      SPATH[x[2]] = (ins ~ /^[0-9]+$/ && ins > 0 && cy ~ /^[0-9.]+$/) ? sprintf("%.2f", cy / ins) : "-" }
    while ((getline l < ips) > 0) { split(l, x, " "); a = hex(x[1]); E[a, x[2]] += x[3]; IP[a] = 1 }
  }
  # dis.txt lines: "  addr:<tab>bytes<tab>instruction"
  { n = split($0, f, "\t"); if (n < 3) next; a = f[1]; gsub(/[ :]/, "", a); a = hex(a)
    if (!(a in IP)) next
    k = cls(f[3]); fn = fn_of(a); DONE[a] = 1; ins = E[a, "instructions"]; cyc = E[a, "cycles"]
    FI[fn] += ins; FC[fn] += cyc; FM[fn] += ins * COST[k]; FB[fn] += E[a, "branch-misses"]; FL[fn] += E[a, "L1-dcache-load-misses"]
    CI[k] += ins; CC[k] += cyc; CM[k] += ins * COST[k]; CB[k] += E[a, "branch-misses"]; CL[k] += E[a, "L1-dcache-load-misses"]
    TI += ins; TC += cyc; TM += ins * COST[k] }
  END {
    for (a in IP) if (!(a in DONE)) { fn = fn_of(a); if (fn != "[jit]") fn = "[undecoded]"; FI[fn] += E[a, "instructions"]; FC[fn] += E[a, "cycles"]; JI += E[a, "instructions"]; JC += E[a, "cycles"] }
    AC = TC + JC
    for (fn in FC) print FC[fn], fn > (out "/fn.sort")
    close(out "/fn.sort")
    cmd = "sort -rn " out "/fn.sort"
    printf "%-28s %6s %8s %5s %5s %6s %6s %6s %5s %6s\n", "function", "cyc%", "Mins", "IPC", "CPI", "model", "m/meas", "path", "bmpki", "l1mpki"
    print "function\tcyc_share\tins\tcycles\tmeas_cpi\tmodel_cpi\tpath_cpi\tbr_miss\tl1d_miss" > (out "/fn.tsv")
    while ((cmd | getline l) > 0) { split(l, x, " "); fn = x[2]; i = FI[fn]; c = FC[fn]
      mc = (i > 0 && fn !~ /^\[/) ? FM[fn] / i : 0
      printf "%s\t%.4f\t%d\t%d\t%.3f\t%.3f\t%s\t%d\t%d\n", fn, c / AC, i, c, (i > 0 ? c / i : 0), mc, (fn in SPATH ? SPATH[fn] : "-"), FB[fn], FL[fn] > (out "/fn.tsv")
      if (++shown <= top) printf "%-28s %5.1f%% %8.1f %5.2f %5.2f %6.2f %6.2f %6s %5.1f %6.1f\n", substr(fn, 1, 28), 100 * c / AC, i / 1e6, (c > 0 ? i / c : 0), (i > 0 ? c / i : 0), mc, (i > 0 && c > 0 && mc > 0 ? mc / (c / i) : 0), (fn in SPATH ? SPATH[fn] : "-"), (i > 0 ? 1000 * FB[fn] / i : 0), (i > 0 ? 1000 * FL[fn] / i : 0)
      if (shown <= top && fn !~ /^\[/ && c > 0) { em = FM[fn]; ae += (em > c ? em - c : c - em); ac += c } }
    close(cmd)
    printf "\n%-6s %7s %6s %10s %10s %7s %6s %6s\n", "class", "ins%", "cost", "model Mc", "meas Mc", "m/meas", "bmpki", "l1mpki"
    print "class\tins\tcost\tmodel_cycles\tmeas_cycles\tbr_miss\tl1d_miss" > (out "/class.tsv")
    for (k = 0; k < 32; k++) if (CI[k] > 0 || CC[k] > 0) {
      printf "%-6s %6.2f%% %6.2f %10.1f %10.1f %7.2f %6.1f %6.1f\n", KN[k], 100 * CI[k] / TI, COST[k], CM[k] / 1e6, CC[k] / 1e6, (CC[k] > 0 ? CM[k] / CC[k] : 0), (CI[k] > 0 ? 1000 * CB[k] / CI[k] : 0), (CI[k] > 0 ? 1000 * CL[k] / CI[k] : 0)
      printf "%s\t%d\t%.2f\t%d\t%d\t%d\t%d\n", KN[k], CI[k], COST[k], CM[k], CC[k], CB[k], CL[k] > (out "/class.tsv") }
    printf "\noverall (program code): measured %.0f Mcycles %.0f Mins CPI %.3f; model %.0f Mcycles CPI %.3f; model/measured %.3f (error %+.1f%%)\n", TC / 1e6, TI / 1e6, (TI > 0 ? TC / TI : 0), TM / 1e6, (TI > 0 ? TM / TI : 0), (TC > 0 ? TM / TC : 0), (TC > 0 ? 100 * (TM / TC - 1) : 0)
    printf "top %d functions: sum |model - measured| / measured cycles %.1f%%; outside the program code (jit, undecoded) %.1f%% of cycles\n", top, (ac > 0 ? 100 * ae / ac : 0), (AC > 0 ? 100 * JC / AC : 0)
  }' "$O/dis.txt" | tee "$O/report.txt"
echo "model-check: $O" >&2
