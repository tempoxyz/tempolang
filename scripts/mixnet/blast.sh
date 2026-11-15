#!/usr/bin/env bash
# Pre-signed transaction blaster: tens of thousands of tx/s into a devnet's
# RPCs, so the loader is never the limit (scripts/mixnet/load.sh signs each
# tick in shell and tops out near 1,400 tx/s a generator). Everything is
# signed ahead of time by drivers/node_load.tl's blast mode (B line: EIP-1559
# TIP-20 transfers from accounts whose keys are keccak256(SEED, index), on
# precomputed nonce chains), split into one JSON batch of
# eth_sendRawTransaction per connection and tick, and sent on a fixed
# schedule, CONNS connections spread round robin over the RPCs.
#
#   blast.sh fund <localnet dir> <first> <accounts>
#     gives accounts first..first+accounts-1 a balance in every TIP-20 token
#     of the genesis (scripts/mixnet/fund.sh KEYS), before any node starts
#   blast.sh accounts <rate> <secs>
#     prints how many accounts sign needs for rate * secs transactions
#   blast.sh sign <dir> <rate> <secs> [first, default 0]
#     signs rate * secs transactions into dir: shard s of CONNS gets its own
#     accounts with NONCES nonces each, nonce major, so an account's
#     transactions go out accounts / rate seconds apart on one connection,
#     in nonce order; dir/<s>/<tick>.json is the batch of tick <tick>
#   blast.sh send <dir> <rpc urls, comma separated>
#     sends dir's batches, tick t of every shard at start + t / TPS seconds
#     (whether or not earlier requests came back), then prints, per second
#     of the sending,
#       load <unix> n=<sent> rpc=<sent> mp=0 err=<errors so far> ok=<accepted>
#     (n= the transactions sent in that second, ok= those the RPCs accepted,
#     by the second their response came back) and
#       load summary: secs=.. sent=.. rpc=.. mempool=0 bursts=0
#         rpc_errors=.. resyncs=0 accepted=.. http_fail=<requests without
#         an HTTP 200> lag_p99=<ms a request went out after its tick> ..
#     then the most common errors: load.sh's format, which
#     scripts/mixnet/ramp.sh reads (LOADER=blast).
# env: SEED (default 1), CHAIN (default BLAST_GENESIS's chain id, else
#      1337), MAXFEE (default 20 gwei), GAS (gas limit, default 100000),
#      GAS0 (an account's first transaction's, default 600000: tempo
#      charges the new nonce's state as intrinsic gas),
#      TOKEN (default pathUSD), NONCES (per account, default 30), CONNS
#      (default 48), TPS (ticks a second, default 4), JOBS (signers in
#      parallel, default nproc), LOAD_BIN (node_load; default built here
#      once with the seed under BLAST_BIN_DIR, default ~/.cache/tl-blast),
#      KEEP_RESP=1 keeps the responses in dir/r
set -u
D=$(cd "$(dirname "$0")" && pwd); R=$(cd "$D/../.." && pwd)
SEED=${SEED:-1}; MAXFEE=${MAXFEE:-20000000000}; GAS=${GAS:-100000}; GAS0=${GAS0:-600000}
TOKEN=${TOKEN:-0x20c0000000000000000000000000000000000000}
NONCES=${NONCES:-30}; CONNS=${CONNS:-48}; TPS=${TPS:-4}; JOBS=${JOBS:-$(nproc)}
BD=${BLAST_BIN_DIR:-$HOME/.cache/tl-blast}

bin() {
  BIN=${LOAD_BIN:-$BD/node_load-$(cksum < "$R/src-tl/drivers/node_load.tl" | cut -d' ' -f1)}
  [ -x "$BIN" ] && return 0
  mkdir -p "$(dirname "$BIN")"
  for x in rt.tl node/hex.tl crypto/keccak.tl crypto/keccak_f.tl crypto/sha256.tl crypto/secp256k1.tl \
    crypto/secp256k1_sign.tl drivers/node_load.tl; do cat "$R/src-tl/$x"; printf '\n\034'; done |
    "$R/seed/tlc" build0 > "$BIN.tmp.$$" && chmod +x "$BIN.tmp.$$" && mv "$BIN.tmp.$$" "$BIN" || { echo "blast.sh: build failed" >&2; exit 1; }
}
chain() {
  local g=${BLAST_GENESIS:-}
  if [ -n "${CHAIN:-}" ]; then echo "$CHAIN"
  elif [ -n "$g" ] && [ -f "$g" ]; then jq -r '.config.chainId' "$g"
  else echo 1337; fi
}
# accounts for rate * secs transactions: a multiple of CONNS
accounts() { awk -v r="$1" -v s="$2" -v n="$NONCES" -v c="$CONNS" 'BEGIN { a = int((r * s + n - 1) / n); a = int((a + c - 1) / c) * c; if (a < 2 * c) a = 2 * c; print a }'; }

case ${1:-} in
accounts) accounts "$2" "$3";;
fund)
  L=${2:?usage: blast.sh fund <localnet dir> <first> <accounts>}; F=${3:?}; N=${4:?}
  bin; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
  CH=$(BLAST_GENESIS=$L/genesis.json chain)
  # JOBS shards of the range, a signer each (what 1: the balance slots)
  awk -v f="$F" -v n="$N" -v j="$JOBS" 'BEGIN { s = int((n + j - 1) / j); if (s < 2) s = 2; for (a = f; a < f + n; a += s) print a, (a + s > f + n ? f + n - a : s) }' > "$T/shards"
  while read -r a c; do
    [ "$c" -ge 2 ] || { a=$((a - 1)); c=2; }
    echo "B $CH $MAXFEE $GAS $SEED $a $c 1 $TOKEN 1" > "$T/in.$a"; echo "$a"
  done < "$T/shards" | xargs -P "$JOBS" -I{} sh -c "'$BIN' < '$T/in.{}' > '$T/out.{}'" || { echo "blast.sh: signer failed" >&2; exit 1; }
  cat "$T"/out.* | awk '$1 == "F" { print $2 }' | sort -u > "$T/keys"
  [ "$(wc -l < "$T/keys")" = "$N" ] || { echo "blast.sh: $(wc -l < "$T/keys") of $N accounts derived" >&2; exit 1; }
  KEYS=$T/keys sh "$D/fund.sh" "$L";;
_shard) # _shard <dir> <shard> <accounts per shard> <first> <tx per tick> <ticks> <chain>
  S=$2/$3; mkdir -p "$S"
  echo "B $8 $MAXFEE $GAS $SEED $(($5 + $3 * $4)) $4 $NONCES $TOKEN 0 $GAS0" | "$LOAD_BIN" | awk -v r="$6" -v d="$S" -v n="$7" '
    BEGIN { t = 0; nb = int(r); c = 0; k = 0; f = d "/0.json"; printf "[" > f }
    { while (c >= nb) { printf "]" > f; close(f); print t, k > (d "/n"); t++; k = 0; if (t >= n) exit; nb = int((t + 1) * r); f = d "/" t ".json"; printf "[" > f }
      printf "%s{\"jsonrpc\":\"2.0\",\"id\":%d,\"method\":\"eth_sendRawTransaction\",\"params\":[\"%s\"]}", (k ? "," : ""), c, $1 > f; c++; k++ }
    END { if (t < n) { printf "]" > f; close(f); print t, k > (d "/n") } }';;
sign)
  DIR=${2:?usage: blast.sh sign <dir> <rate> <secs> [first]}; RATE=${3:?}; SECS=${4:?}; F=${5:-0}
  bin; rm -rf "$DIR"; mkdir -p "$DIR"
  CH=$(chain); A=$(accounts "$RATE" "$SECS"); PS=$((A / CONNS)); TICKS=$((SECS * TPS))
  PT=$(awk -v r="$RATE" -v c="$CONNS" -v t="$TPS" 'BEGIN { printf "%.6f", r / (c * t) }')
  echo "$RATE $SECS $CONNS $TPS $A $F $CH" > "$DIR/meta"
  seq 0 $((CONNS - 1)) | LOAD_BIN=$BIN xargs -P "$JOBS" -I{} bash "$0" _shard "$DIR" {} "$PS" "$F" "$PT" "$TICKS" "$CH" 2> /dev/null
  got=$(cat "$DIR"/*/n 2> /dev/null | awk '{ s += $2 } END { print s + 0 }')
  [ "$got" -gt 0 ] || { echo "blast.sh: signing failed" >&2; exit 1; }
  echo "blast sign: rate=$RATE secs=$SECS conns=$CONNS tps=$TPS accounts=$A first=$F nonces=$NONCES chain=$CH txs=$got";;
send)
  DIR=${2:?usage: blast.sh send <dir> <rpc urls>}; URLS=${3:?}
  read -r RATE SECS CONNS TPS A F CH < "$DIR/meta"
  IFS=, read -r -a U <<< "$URLS"
  TICKS=$((SECS * TPS)); STEP=$((1000000000 / TPS))
  rm -rf "$DIR/r"; mkdir -p "$DIR/r"
  T0=$(( ($(date +%s) + 2) * 1000000000 ))
  echo "load: blast rate=$RATE secs=$SECS conns=$CONNS tps=$TPS accounts=$A rpcs=${#U[@]} ($URLS)"
  worker() { # worker <shard> <url>
    local s=$1 u=$2 t=0 tg now d
    while [ "$t" -lt "$TICKS" ] && [ -f "$DIR/$s/$t.json" ]; do
      tg=$((T0 + t * STEP)); now=$(date +%s%N); d=$((tg - now))
      if [ "$d" -gt 0 ]; then sleep "$((d / 1000000000)).$(printf %09d $((d % 1000000000)))"; now=$(date +%s%N); fi
      curl -s -m 60 -H 'content-type: application/json' --data-binary @"$DIR/$s/$t.json" -o "$DIR/r/$s.$t" \
        -w "$s $t $tg $now %{time_total} %{http_code}\n" "$u" >> "$DIR/r/$s.log" 2> /dev/null &
      t=$((t + 1))
    done
    wait
  }
  s=0
  while [ "$s" -lt "$CONNS" ]; do worker "$s" "${U[$((s % ${#U[@]}))]}" & s=$((s + 1)); done
  wait
  # "<shard> <tick> <accepted> <errors>" per response
  find "$DIR/r" -type f ! -name '*.log' | xargs -r awk '{ o[FILENAME] += gsub(/"result"/, "&"); e[FILENAME] += gsub(/"error"/, "&") }
    END { for (f in o) { n = split(f, p, "/"); split(p[n], q, "."); print q[1], q[2], o[f], e[f] } }' > "$DIR/oe"
  for s in $(seq 0 $((CONNS - 1))); do awk -v s="$s" '{ print s, $1, $2 }' "$DIR/$s/n"; done > "$DIR/cnt"
  cat "$DIR"/r/*.log > "$DIR/launch"
  # counts (shard tick n), results (shard tick ok err), launches (shard tick
  # tick-ns launch-ns secs http): per second sent (by launch), accepted (by
  # response), errors (sent - accepted)
  awk -v sf="$DIR/sum" -v lf="$DIR/lag" 'FILENAME ~ /cnt$/ { n[$1 " " $2] = $3; next }
    FILENAME ~ /oe$/ { ok[$1 " " $2] = $3; next }
    { k = $1 " " $2; ls = int($4 / 1e9); cs = int($4 / 1e9 + $5); print int(($4 - $3) / 1e6) > lf
      sent[ls] += n[k]; acc[cs] += ok[k]; err[ls] += n[k] - ok[k]; if ($6 != 200) hf++
      if (lo == "" || ls < lo) lo = ls; if (ls > hi) hi = ls; tn += n[k]; to += ok[k] }
    END { for (t = lo; t <= hi; t++) { e += err[t]; printf "load %d n=%d rpc=%d mp=0 err=%d ok=%d\n", t, sent[t], sent[t], e, acc[t] }
      printf "%d %d %d %d %d\n", hi - lo + 1, tn, e, to, hf > sf }' "$DIR/cnt" "$DIR/oe" "$DIR/launch"
  read -r secs tn te to hf < "$DIR/sum"
  lag=$(sort -n "$DIR/lag" | awk '{ v[NR] = $1 } END { i = int(NR * 0.99); if (i < 1) i = 1; print v[i] + 0 }')
  echo "load summary: secs=$secs sent=$tn rpc=$tn mempool=0 bursts=0 rpc_errors=$te resyncs=0 accepted=$to http_fail=${hf:-0} lag_p99=$lag kinds=$tn/0/0/0/0/0/0/0"
  find "$DIR/r" -type f ! -name '*.log' | xargs -r grep -oh '"message": *"[^"]*"' 2> /dev/null | sed 's/[0-9][0-9]*/N/g' | sort | uniq -c | sort -rn | head -5
  [ "${KEEP_RESP:-0}" = 1 ] || rm -rf "$DIR/r";;
*) sed -n '2,42p' "$0" | sed 's/^# \{0,1\}//'; exit 2;;
esac
