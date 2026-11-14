#!/bin/sh
# The full-state tempolang validator (scripts/node-devnet/build-validator.sh) in one
# validator slot of a devnet, as scripts/mixnet/tl-validator.sh runs the
# stub one: builds it (once per commit, into BIN_DIR), decrypts the slot's
# age-encrypted signing.key, writes the node input (val-input.sh: genesis
# alloc, then the RPC's finalized blocks) and runs the validator in the
# foreground on the slot's consensus port with its BLS share, journaling
# votes to JOURNAL, the node input on stdin. Blocks finalized after the
# input come over the resolver.
# usage: scripts/node-devnet/tl-validator-full.sh <slot dir ip:port> <genesis.json> [journal]
# env: RPC (a tempo node's HTTP RPC, or a comma-separated list: the first
#      that answers; default http://127.0.0.1:10005),
#      BIN_DIR (default ~/mixnet/net/bin), BIN (a validator binary already
#      built from the same tempolang sources; default BIN_DIR/sx_validator_full-<commit>), AGE (default ~/devnet/bin/age),
#      SECRET (the localnet key passphrase), SECONDS_RUN (default 1000000000),
#      TMO_MS, VERBOSE, DROP3, FETCH_MS, DROP1, DROP1K (sx_validator's
#      arguments; VERBOSE default 0),
#      CACHE (val-input.sh's cache, default JOURNAL.input; the node input
#      itself goes to JOURNAL.node)
set -eu
SLOT=$1; G=$2
R=$(cd "$(dirname "$0")/../.." && pwd)
RPC=${RPC:-http://127.0.0.1:10005}
BIN_DIR=${BIN_DIR:-$HOME/mixnet/net/bin}
J=${3:-$BIN_DIR/../journal-$(basename "$SLOT")}
AGE=${AGE:-$HOME/devnet/bin/age}; SECRET=${SECRET:-tempo-localnet-signing-key-secret}
BIN=${BIN:-$BIN_DIR/sx_validator_full-$(git -C "$R" rev-parse --short HEAD 2> /dev/null || echo local)}
if [ ! -x "$BIN" ]; then
  mkdir -p "$BIN_DIR"
  (cd "$R" && nice -n 10 sh scripts/node-devnet/build-validator.sh seed/tlc "$BIN")
fi
K=$(mktemp -d); trap 'rm -rf "$K"' EXIT
(sleep 1; printf '%s\n' "$SECRET") | script -qec "$AGE -d -o $K/k $SLOT/signing.key" /dev/null > /dev/null 2>&1
SK=$(od -An -tx1 -v "$K/k" | tr -d ' \n'); rm -f "$K/k"
[ ${#SK} = 64 ] || { echo "tl-validator-full: cannot decrypt $SLOT/signing.key" >&2; exit 1; }
# the first RPC of the list that answers (a devnet coming up, or a fault
# that took one of them down)
i=0; RPCS=$RPC
while :; do
  for u in $(echo "$RPCS" | tr , ' '); do
    if curl -sf -m 5 -X POST -H "content-type: application/json" --data '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}' "$u" > /dev/null; then RPC=$u; break 2; fi
  done
  i=$((i + 1)); [ $i -lt 120 ] || { echo "tl-validator-full: no RPC at $RPCS" >&2; exit 1; }; sleep 1
done
echo "tl-validator-full: node input from $RPC" >&2
rm -rf "$K"
# twice: the second pass adds what was finalized while the first one fetched
# (minutes on a cold cache), so the validator starts a few blocks behind the
# tip; it catches up the rest over the resolver
export CACHE=${CACHE:-$J.input}
sh "$R/scripts/node-devnet/val-input.sh" "$G" "$RPC" > /dev/null
sh "$R/scripts/node-devnet/val-input.sh" "$G" "$RPC" > "$J.node"
echo "tl-validator-full: node input $(grep -c '^R' "$J.node") blocks" >&2
PORT=${SLOT##*:}
trap '' PIPE
exec nice -n 5 "$BIN" "$PORT" "$SK" "$SLOT/signing.share" "$G" "${SECONDS_RUN:-1000000000}" "$J" "${TMO_MS:-2000}" "${VERBOSE:-0}" "${DROP3:-0}" "${FETCH_MS:-300}" "${DROP1:-0}" "${DROP1K:-5}" < "$J.node"
