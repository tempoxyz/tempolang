#!/bin/sh
# kv.tl on a real file (src-tl/store/filedisk.tl + drivers/kv_file.tl).
# Usage: sh tests/store/kv_file.sh [kills [restart_keys]]   (defaults 50 100000)
#        sh tests/store/kv_file.sh bench [keys...]          (default 100000 1000000)
# Checks (default): restart across processes, buffered and O_DIRECT: one
# process loads restart_keys keys and exits, a new process reopens the file
# and verifies every key; then the kill test: a writer commits batches of
# 100 puts (block = commit number) on a fresh file with a 256 KiB log, so a
# checkpoint runs every ~30 commits, printing "acked <block>" after each
# kv_commit returns; it is killed with SIGKILL after a random 0.05..2.5 s,
# and a new process must recover exactly commits 1..k (kv_open rc 0,
# kv_verify, every key and value, nothing past) with
# last_acked <= k <= last_acked + 1; again with deferred checkpoints
# (their tails on filedisk's syncer process).
# A SIGKILL does not drop the page cache: this checks process-crash
# consistency (what reached pwrite(2) survives), not power loss; the
# simulated disk's DST (kv_dst.sh) covers power loss.
# bench: load (puts/s, commit latency, final checkpoint) and reopen+verify
# at each size, buffered + fdatasync vs O_DIRECT + fdatasync.
# TLC selects the compiler; KV_FILE_DIR the directory for the store files
# (default $TMPDIR or /tmp: the Hand's disk).
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
D=${KV_FILE_DIR:-${TMPDIR:-/tmp}}/kv_file.$$
mkdir -p "$D"
trap 'rm -rf "$D"' EXIT
BIN=$D/kv_file
"$TLC" build0 src-tl/rt.tl src-tl/store/filedisk.tl src-tl/store/kv.tl \
    src-tl/store/drivers/kv_file.tl -o "$BIN" >/dev/null || { echo "kv_file build FAILED"; exit 1; }
# run args, retrying a freshly written binary that is busy
run() { i=0; while :; do "$BIN" "$@" && return 0; rc=$?; { [ $rc -ne 126 ] || [ $i -ge 5 ]; } && return $rc; i=$((i+1)); sleep 0.2; done; }
field() { printf '%s\n' "$1" | tr ' ' '\n' | sed -n "s/^$2=//p"; }
geom() { # keys -> "disk_mib log_kib pool"
    if [ "$1" -gt 300000 ]; then echo "320 16384 40000"; else echo "64 4096 8000"; fi
}

if [ "${1:-}" = bench ]; then
    shift
    [ $# -eq 0 ] && set -- 100000 1000000
    for k in "$@"; do
        for dir in 0 1; do
            g=$(geom "$k")
            out=$(run 0 "$D/b.db" "$k" 1000 32 $g "$dir") || { echo "kv_file bench load FAILED: $out"; exit 1; }
            echo "$out"
            out=$(run 1 "$D/b.db" "$k" 1000 32 $g "$dir") || { echo "kv_file bench verify FAILED: $out"; exit 1; }
            echo "$out"
            rm -f "$D/b.db"
        done
    done
    exit 0
fi

KILLS=${1:-50}
RK=${2:-100000}
fail=0
for dir in 0 1; do
    g=$(geom "$RK")
    a=$(run 0 "$D/r.db" "$RK" 1000 32 $g $dir) || { echo "kv_file restart load direct=$dir FAILED: $a"; fail=1; continue; }
    b=$(run 1 "$D/r.db" "$RK" 1000 32 $g $dir); rc=$?
    if [ $rc -eq 0 ] && [ "$(field "$b" block)" = $((RK / 1000)) ]; then
        echo "kv_file restart direct=$dir keys=$RK ok: $(field "$a" puts_per_s) puts/s, reopen $(field "$b" open_ms) ms"
    else
        echo "kv_file restart direct=$dir FAILED: $b"; fail=1
    fi
    rm -f "$D/r.db"
done

# killrun iterations ack [defer]: sets viol, plus1, zero
killrun() {
viol=0 plus1=0 zero=0 it=0
while [ $it -lt "$1" ]; do
    it=$((it + 1))
    rm -f "$D/k.db"
    # writer: 10M keys in batches of 100, 64 MiB disk, 256 KiB log, killed long before it ends
    "$BIN" 0 "$D/k.db" 10000000 100 32 64 256 4000 0 "$2" "${3:-0}" > "$D/w.out" 2>&1 &
    pid=$!
    r=$(od -An -N2 -tu2 /dev/urandom | tr -d ' ')
    sleep "$(awk -v r="$r" 'BEGIN { printf "%.3f", 0.05 + 2.45 * r / 65535 }')"
    kill -9 $pid 2>/dev/null
    wait $pid 2>/dev/null; wrc=$?
    last=$(grep '^acked ' "$D/w.out" | tail -n 1 | cut -d' ' -f2)
    last=${last:-0}
    if [ $wrc -ne 137 ]; then
        echo "kv_file kill $it: writer exited $wrc, not killed: $(tail -n 2 "$D/w.out")"; viol=$((viol + 1)); continue
    fi
    if [ ! -s "$D/k.db" ]; then
        zero=$((zero + 1)); continue   # killed before the file was formatted
    fi
    v=$(run 1 "$D/k.db" 10000000 100 32 64 256 4000 0); rc=$?
    k=$(field "$v" block)
    if [ $rc -ne 0 ] || [ -z "$k" ] || [ "$k" -lt "$last" ] || [ "$k" -gt $((last + 1)) ]; then
        [ "$2" = 1 ] && echo "kv_file kill $it VIOLATION: last_acked=$last rc=$rc $v"
        viol=$((viol + 1))
    elif [ "$k" -eq $((last + 1)) ]; then
        plus1=$((plus1 + 1))
    fi
done
}
killrun "$KILLS" 1
echo "kv_file kill iterations=$KILLS violations=$viol recovered_unacked_commit=$plus1 killed_before_format=$zero (process crash, page cache kept)"
v1=$viol
# Deferred checkpoints (kv_defer_on, the node's mode): a 200-node dirty
# budget leaves each checkpoint's durability tail to filedisk's syncer, a
# forked process the kill takes down with the writer (PR_SET_PDEATHSIG).
killrun "$KILLS" 1 1
echo "kv_file kill deferred iterations=$KILLS violations=$viol recovered_unacked_commit=$plus1 killed_before_format=$zero"
v1=$((v1 + viol))
# Canary: the writer acknowledges each commit 50 ms before calling kv_commit.
killrun 8 2
if [ $viol -eq 0 ]; then echo "kv_file FAIL kill canary (early ack) not caught"; fail=1; else echo "kv_file kill canary caught: violations=$viol of 8"; fi
viol=$v1
[ $viol -eq 0 ] || fail=1
[ $fail -eq 0 ] && echo "kv_file ok"
exit $fail
