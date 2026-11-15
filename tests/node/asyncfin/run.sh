#!/usr/bin/env bash
# The asynchronous commit (TL_ASYNCFIN, node/voter.tl vt_af) on a local
# 4-validator devnet under load (scripts/mixnet/up.sh from a funded genesis,
# profile base, TL_HTTP=1, the pre-signed blast loader at RATE tx/s into
# every RPC for SECS s):
#  A. tl x4 with TL_ASYNCFIN=2 (a finalized block's mempool and RPC parts
#     run only past the depth, so one is always pending):
#     1. RPC consistency: CHECKS batches of eth_getBlockByNumber("latest")
#        and eth_getProof(<a sender>, [], "latest") to two validators: the
#        proof's root node must hash to that block's stateRoot (the state
#        the RPC reads at its head is its head's, though the committed state
#        is ahead of it), and so must the proof at the block's own number.
#     2. restart mid-pipeline: v3 is SIGKILLed (its process group: TL_PAR
#        workers too) with blocks pending, restarted from its journal and
#        block store, and must finalize to within LAG blocks of v0 again.
#     3. agreement: every height the tl validators finalized has one digest
#        (F lines), and the node: lines show blocks queued (asyncfin q > 0).
#  B. "tempo tempo tl tl" with TL_ASYNCFIN=1 for MIXSECS s: every tl
#     finalized digest equals tempo's block hash at that height, and the two
#     tempo nodes agree (hash and state root).
# usage: tests/node/asyncfin/run.sh <validator bin> <ln0 dir: genesis.json
#        and the 4 slots, funded> <signed groups dir>   (from the repository
#        root; serialised with other local devnets on LOCK, default
#        ~/lanes/tlnet.lock). env: RATE (3000), SECS (150), MIXSECS (90),
#        ACCOUNTS (2000), CHECKS (20), LAG (8), W (work dir), TEMPO_REAL.
# Exits 1 on any failure; prints "asyncfin: ok".
set -u
BIN=$(readlink -f "$1"); LN0=$2; SIG=$3
W=${W:-$(mktemp -d)}; mkdir -p "$W"
RATE=${RATE:-3000}; SECS=${SECS:-150}; MIXSECS=${MIXSECS:-90}; ACCOUNTS=${ACCOUNTS:-2000}; CHECKS=${CHECKS:-20}; LAG=${LAG:-8}
TD=${TEMPO_REAL:-$HOME/.cache/tempo-v1.18.3/tempo}
fail=0
bad() { echo "asyncfin: FAIL $*"; fail=1; }
q1() { curl -sf -m 10 -X POST -H 'content-type: application/json' --data "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$2\",\"params\":[${3:-}]}" "$1" | jq -r .result; }
exec 9> "${LOCK:-$HOME/lanes/tlnet.lock}"; flock 9
echo "asyncfin: lock taken $(date -u +%T)"
finmax() { awk '$1 == "F" { for (i = 4; i <= NF; i++) if ($i ~ /^n=/) m = substr($i, 3) } END { print m + 0 }' "$1"; }
down() { RESET=1 MIXNET="$1" sh scripts/mixnet/down.sh > /dev/null 2>&1; pkill -9 -f "^$BIN " 2> /dev/null; sleep 2; }
# up <tag> <vals> <env...>: a devnet from LN0, its RPC URLs in $W/net-<tag>/rpcs
up() {
  local t=$1 v=$2 M=$W/net-$1 L=$W/ln-$1; shift 2
  down "$M"; rm -rf "$L" "$M"; cp -r "$LN0" "$L"
  TEMPO_REAL="$TD" sh scripts/mixnet/profile.sh "$L" base > /dev/null
  ( . "$L/profile.env"; for kv in "$@"; do export "$kv"; done
    VALS="$v" FOLS="" TL_HTTP=1 MIXNET="$M" TL_VAL_BIN="$BIN" sh scripts/mixnet/up.sh "$L" > "$W/$t-up.log" 2>&1 ) || { bad "$t: up.sh: $(tail -2 "$W/$t-up.log" | tr '\n' ' ')"; return 1; }
  local d rpcs=""
  for d in "$M"/run/v*/; do
    if [ "$(cat "$d/kind")" = tempo ]; then rpcs="$rpcs${rpcs:+,}$(cat "$d/rpc")"; elif [ -f "$d/http" ]; then rpcs="$rpcs${rpcs:+,}$(cat "$d/http")"; fi
  done
  echo "$rpcs" > "$M/rpcs"
  local k=0
  while [ "$(( $(q1 "${rpcs%%,*}" eth_blockNumber 2> /dev/null || echo 0) ))" -lt 10 ]; do
    k=$((k + 5)); [ $k -le 300 ] || { bad "$t: no blocks in 300 s"; return 1; }; sleep 5
  done
}
# the tl validators' F lines: heights, and heights with two digests
tlagree() { cat "$1"/run/v*/out | awk '$1 == "F" { n = ""; for (i = 4; i <= NF; i++) if ($i ~ /^n=/) n = substr($i, 3); if (n == "") next; if (n in d && d[n] != $3) bad++; d[n] = $3 } END { printf "%d %d\n", length(d), bad + 0 }'; }

# ---- A: tl x4, TL_ASYNCFIN=2 ----
M=$W/net-a
if up a "tl tl tl tl" TL_ASYNCFIN=2; then
  RPCS=$(cat "$M/rpcs"); U0=${RPCS%%,*}; U1=$(echo "$RPCS" | cut -d, -f2)
  RATE=$RATE ACCOUNTS=$ACCOUNTS SETTLE=10 MIXNET="$M" SIGN_DIR="$SIG" BLAST_DIR="$M/blast" bash scripts/mixnet/blast.sh "$RPCS" "$SECS" > "$W/a-blast.log" 2>&1 &
  BP=$!
  sleep 25
  ok=0 nb=0 nn=0 addr=""
  for i in $(seq 1 "$CHECKS"); do
    [ -n "$addr" ] || addr=$(curl -sf -m 10 -X POST -H 'content-type: application/json' --data '{"jsonrpc":"2.0","id":1,"method":"eth_getBlockByNumber","params":["latest",true]}' "$U0" | jq -r '.result.transactions[0].from // empty')
    [ -n "$addr" ] || { sleep 1; continue; }
    for u in "$U0" "$U1"; do
      r=$(curl -sf -m 20 -X POST -H 'content-type: application/json' --data "[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_getBlockByNumber\",\"params\":[\"latest\",false]},{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"eth_getProof\",\"params\":[\"$addr\",[],\"latest\"]}]" "$u")
      sr=$(echo "$r" | jq -r '.[] | select(.id == 1) | .result.stateRoot' 2> /dev/null)
      bn=$(echo "$r" | jq -r '.[] | select(.id == 1) | .result.number' 2> /dev/null)
      p0=$(echo "$r" | jq -r '.[] | select(.id == 2) | .result.accountProof[0] // empty' 2> /dev/null)
      if [ -z "$p0" ] || [ -z "$sr" ] || [ "$sr" = null ]; then nn=$((nn + 1)); echo "  check $i $u: no answer: $(echo "$r" | head -c 300)"; continue; fi
      if [ "$(cast keccak "$p0")" = "$sr" ]; then ok=$((ok + 1)); else nb=$((nb + 1)); echo "  check $i $u: block $bn stateRoot $sr, proof root $(cast keccak "$p0")"; fi
      # the same block by its number (the head, or just behind it by now)
      p1=$(q1 "$u" eth_getProof "\"$addr\",[],\"$bn\"" | jq -r '.accountProof[0] // empty' 2> /dev/null)
      sr1=$(q1 "$u" eth_getBlockByNumber "\"$bn\",false" | jq -r .stateRoot 2> /dev/null)
      if [ -n "$p1" ] && [ "$(cast keccak "$p1")" = "$sr1" ]; then ok=$((ok + 1)); elif [ -n "$p1" ]; then nb=$((nb + 1)); echo "  check $i $u: by number $bn: proof root differs"; fi
    done
    sleep 1
  done
  echo "asyncfin: rpc proofs ok=$ok bad=$nb unanswered=$nn"
  { [ "$nb" = 0 ] && [ "$ok" -ge "$CHECKS" ]; } || bad "rpc consistency (ok=$ok bad=$nb unanswered=$nn)"
  # restart v3 mid-pipeline
  D3=$(ls -d "$M"/run/v3*/); n3=$(basename "$D3")
  q3=$(grep -a '^node:' "$D3/out" | tail -1 | sed -n 's/.* asyncfin [a-z_/]* \([0-9]*\)\/.*/\1/p')
  f3=$(finmax "$D3/out"); p=$(cat "$D3/pid")
  setsid -w env kill -s KILL -- "-$p" 2> /dev/null; sleep 3
  echo "asyncfin: killed $n3 at finalized $f3 (blocks queued so far $q3)"
  MIXNET="$M" sh scripts/mixnet/node.sh start "$n3" > /dev/null
  wait "$BP"
  sleep 25
  f0=$(finmax "$(ls -d "$M"/run/v0*/)out"); f3b=$(finmax "$D3/out")
  echo "asyncfin: after restart v0 finalized $f0, $n3 $f3b; blast $(grep '^blast offered=' "$W/a-blast.log" | tail -1 | cut -c1-160)"
  { [ "$f3b" -gt "$f3" ] && [ "$f3b" -ge $((f0 - LAG)) ]; } || bad "$n3 did not catch up ($f3 -> $f3b, v0 $f0)"
  set -- $(tlagree "$M")
  echo "asyncfin: tl heights=$1 tl_vs_tl=$2"
  { [ "$2" = 0 ] && [ "$1" -gt 20 ]; } || bad "tl agreement (heights $1, mismatches $2)"
  qs=$(for d in "$M"/run/v*/; do grep -a '^node:' "$d/out" | tail -1 | sed -n 's/.*\( asyncfin [a-z_/]* [0-9/]*\).*/\1/p'; done | tr '\n' ' ')
  echo "asyncfin: counters $qs"
  echo "$qs" | grep -q 'asyncfin q/[a-z_/]* [1-9]' || bad "no block was queued"
  for d in "$M"/run/v*/; do cp "$d/out" "$W/a-$(basename "$d").out"; done
  down "$M"
fi

# ---- B: tempo tempo tl tl, TL_ASYNCFIN=1 ----
M=$W/net-b
if up b "tempo tempo tl tl" TL_ASYNCFIN=1; then
  RATE=$RATE ACCOUNTS=$ACCOUNTS SETTLE=10 MIXNET="$M" SIGN_DIR="$SIG" BLAST_DIR="$M/blast" bash scripts/mixnet/blast.sh "$(cat "$M/rpcs")" "$MIXSECS" > "$W/b-blast.log" 2>&1
  sleep 15
  RP=""; for d in "$M"/run/v*/; do [ "$(cat "$d/kind")" = tempo ] && RP="$RP $(cat "$d/rpc")"; done
  low=""; for u in $RP; do h=$(( $(q1 "$u" eth_getBlockByNumber '"finalized",false' | jq -r .number) )); [ -n "$low" ] && [ "$h" -ge "$low" ] || low=$h; done
  k=0; for u in $RP; do
    seq 1 "$low" | awk 'BEGIN { printf "[" } { printf "%s{\"jsonrpc\":\"2.0\",\"id\":%d,\"method\":\"eth_getBlockByNumber\",\"params\":[\"0x%x\",false]}", (NR > 1 ? "," : ""), $1, $1 } END { printf "]" }' > "$M/ag.q"
    curl -s -m 120 -X POST -H 'content-type: application/json' --data @"$M/ag.q" "$u" | jq -r '.[] | "\(.id) \(.result.hash) \(.result.stateRoot)"' | sort -k1,1 > "$M/ag.t$k"; k=$((k + 1))
  done
  cat "$M"/run/v*/out | awk '$1 == "F" { n = ""; for (i = 4; i <= NF; i++) if ($i ~ /^n=/) n = substr($i, 3); if (n != "") print n, $3 }' | sort -u | sort -k1,1 > "$M/ag.tl"
  tt=$(join "$M/ag.t0" "$M/ag.t1" | awk '$2 != $4 || $3 != $5' | wc -l)
  chk=$(join "$M/ag.t0" "$M/ag.tl" | wc -l); tv=$(join "$M/ag.t0" "$M/ag.tl" | awk 'substr($2, 3) != $4' | wc -l)
  set -- $(tlagree "$M")
  echo "asyncfin: mixed tempo_heights=$low tempo_vs_tempo=$tt tl_vs_tempo_checked=$chk tl_vs_tempo=$tv tl_vs_tl=$2 blast $(grep '^blast offered=' "$W/b-blast.log" | tail -1 | cut -c1-120)"
  { [ "$tt" = 0 ] && [ "$tv" = 0 ] && [ "$2" = 0 ] && [ "$chk" -gt 20 ]; } || bad "mixed agreement"
  for d in "$M"/run/v*/; do cp "$d/out" "$W/b-$(basename "$d").out"; done
  down "$M"
fi
if [ $fail = 0 ]; then echo "asyncfin: ok"; else echo "asyncfin: FAIL (logs in $W)"; exit 1; fi
