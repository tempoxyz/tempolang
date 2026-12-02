#!/bin/bash
# tests/xe/early.sh's calls (tests/node/pipe_devnet/run.sh LONE_HOOK): to the
# lone validator's RPC on port $1, EARLY_N txgen tip20 transfers
# (drivers/node_load.tl kind 8: xe's hot shape) from EARLY_KEYS funded
# senders, sent at once over EARLY_C keep-alive connections with EARLY_W
# requests in flight on each (tests/xe/early_post.py); the front workers'
# stats lines (TL_FW_STATS=1) in the node's log (EARLY_LOG) before and after,
# in $2.fw0 and $2.fw1.
# usage: early_send.sh <rpc port> <prefix> <node_keys> <node_load> <validator pid>
#   env: EARLY_N (2000), EARLY_KEYS (1000), EARLY_C (16), EARLY_W (32), EARLY_LOG
set -eu
PORT=$1; PFX=$2; KEYS=$3; LOAD=$4
N=${EARLY_N:-2000}; NK=${EARLY_KEYS:-1000}
P0=0x20c0000000000000000000000000000000000000; P1=0x20c0000000000000000000000000000000000001
"$KEYS" 0 "$NK" | awk '{ $4 = 1; print }' > "$PFX.ek"
{ echo "C 1337 40000000000 300000 $(date +%s) $N 0 120 0 0 0 0 0 0 $P1 $P0 0 0 1"; cat "$PFX.ek"; } | "$LOAD" | awk '$1 == "X" { print $4 }' > "$PFX.etx"
[ "$(wc -l < "$PFX.etx")" = "$N" ] || { echo "early_send: FAIL node_load signed $(wc -l < "$PFX.etx") of $N"; exit 1; }
L=${EARLY_LOG:-$PFX.err}
snap() { if [ -n "$L" ] && [ -f "$L" ]; then grep -a '^fw_stats ' "$L" > "$1" || :; else : > "$1"; fi; }
sleep 1.2; snap "$PFX.fw0"
python3 -I "$(dirname "$0")/early_post.py" "$PORT" "$PFX.etx" "${EARLY_C:-16}" "${EARLY_W:-32}" "$PFX.epost" || { echo "early_send: FAIL the sender"; exit 1; }
sleep 2.5; snap "$PFX.fw1"
echo "early_send: ok"
