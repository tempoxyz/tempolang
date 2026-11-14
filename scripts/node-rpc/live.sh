#!/bin/sh
# Live RPC parity: the follower (a prestate build, scripts/node-follow/build.sh
# without STATE_FILES) follows RPC from its head with FIN=0 PRE=1, serving
# JSON-RPC on 127.0.0.1:PORT; after COUNT blocks, queries.sh writes requests
# for the blocks it holds (state on the last one), record.sh asks both
# nodes over HTTP and compare.sh matches them per method. Also prints how
# far the follower's eth_blockNumber trails the Rust node's.
# usage: scripts/node-rpc/live.sh <follower binary> <rpc url> [count] [port]
# env: OUT (work directory, default a temporary one, removed)
set -eu
BIN=$1; RPC=$2; COUNT=${3:-30}; PORT=${4:-39601}
R=$(cd "$(dirname "$0")/../.." && pwd)
O=${OUT:-}; KEEP=1
if [ -z "$O" ]; then O=$(mktemp -d); KEEP=0; fi
mkdir -p "$O"
num() { printf '%d' "$(curl -sf -m 10 -X POST -H 'content-type: application/json' --data '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}' "$1" | jq -r .result)"; }
FIRST=$(num "$RPC")
mkfifo "$O/in"
"$BIN" < "$O/in" > "$O/follow.log" 2>&1 & FP=$!
exec 3> "$O/in"
cleanup() { exec 3>&-; kill "$FP" 2> /dev/null || true; [ -n "${SP:-}" ] && kill "$SP" 2> /dev/null || true; [ "$KEEP" = 1 ] || rm -rf "$O"; }
trap cleanup EXIT
{ echo "C $(printf '%d' "$(curl -sf -m 10 -X POST -H 'content-type: application/json' --data '{"jsonrpc":"2.0","id":1,"method":"eth_chainId","params":[]}' "$RPC" | jq -r .result)")"
  echo "H $PORT"; echo "Q 1000000 0"; } >&3
FIN=0 PRE=1 sh "$R/scripts/node-follow/fetch-live.sh" "$RPC" "$FIRST" "$COUNT" >&3 2> "$O/fetch.log" & SP=$!
TL=http://127.0.0.1:$PORT
n=0
until [ "$(num "$TL" 2> /dev/null || echo 0)" -ge $((FIRST + COUNT - 1)) ]; do
  n=$((n + 1)); [ "$n" -lt 600 ] || { echo "live: follower did not reach $((FIRST + COUNT - 1))" >&2; exit 1; }; sleep 1
done
LAST=$((FIRST + COUNT - 1))
lag=$(( $(num "$RPC") - $(num "$TL") ))
STATE=last sh "$R/scripts/node-rpc/queries.sh" "$RPC" "$FIRST" "$LAST" > "$O/q"
sh "$R/scripts/node-rpc/record.sh" "$RPC" "$O/q" > "$O/rust"
sh "$R/scripts/node-rpc/record.sh" "$TL" "$O/q" > "$O/tl"
echo "live blocks $FIRST..$LAST; head lag at the end $lag blocks"
sh "$R/scripts/node-rpc/compare.sh" "$O/q" "$O/rust" "$O/tl"
