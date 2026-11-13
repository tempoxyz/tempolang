#!/bin/sh
# Steady transaction load on the devnet: TIP-20 transfers of each token in
# TOKENS (default pathUSD) between the generate-localnet accounts (the
# default "test ... junk" mnemonic, indices 0..ACCOUNTS-1), round robin, one
# every 1/RATE seconds, sent with cast without waiting for receipts. Every
# NATIVE-th send is a zero-value call to another account instead, so blocks
# mix plain calls with precompile calls.
# usage: scripts/node-devnet/load.sh [rpc url] [count, 0 = forever]
# env: RATE (tx/s, default 2), ACCOUNTS (default 10), TOKENS, NATIVE (default 5),
#      MNEMONIC
set -eu
RPC=${1:-http://127.0.0.1:8005}; COUNT=${2:-0}
RATE=${RATE:-2}; ACCOUNTS=${ACCOUNTS:-10}; NATIVE=${NATIVE:-5}
TOKENS=${TOKENS:-0x20c0000000000000000000000000000000000000}
MNEMONIC=${MNEMONIC:-test test test test test test test test test test test junk}
K=$(mktemp -d); trap 'rm -rf "$K"' EXIT
i=0
while [ "$i" -lt "$ACCOUNTS" ]; do
  cast wallet private-key "$MNEMONIC" "$i" > "$K/$i"
  cast wallet address --private-key "$(cat "$K/$i")" > "$K/a$i"
  i=$((i + 1))
done
DELAY=$(awk -v r="$RATE" 'BEGIN { printf "%.3f", 1 / r }')
n=0; sent=0; failed=0
while [ "$COUNT" = 0 ] || [ "$n" -lt "$COUNT" ]; do
  f=$((n % ACCOUNTS)); t=$(((n + 1 + n / ACCOUNTS) % ACCOUNTS)); [ "$t" != "$f" ] || t=$(((t + 1) % ACCOUNTS))
  if [ $((n % NATIVE)) = $((NATIVE - 1)) ]; then
    set -- "$(cat "$K/a$t")"
  else
    tok=$(echo "$TOKENS" | tr ',' '\n' | sed -n "$(((n / ACCOUNTS) % $(echo "$TOKENS" | tr ',' '\n' | wc -l) + 1))p")
    set -- "$tok" "transfer(address,uint256)" "$(cat "$K/a$t")" $((1000 + n % 997))
  fi
  if cast send --async --rpc-url "$RPC" --private-key "$(cat "$K/$f")" "$@" > /dev/null 2> "$K/err"; then
    sent=$((sent + 1))
  else
    failed=$((failed + 1)); [ "$failed" -gt 3 ] || sed 's/^/load: /' "$K/err" >&2
  fi
  n=$((n + 1))
  [ $((n % 100)) != 0 ] || echo "load: sent=$sent failed=$failed" >&2
  sleep "$DELAY"
done
echo "load: sent=$sent failed=$failed" >&2
