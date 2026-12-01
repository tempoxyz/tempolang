#!/bin/sh
# The node input of the full-state validator (scripts/node-devnet/build-validator.sh,
# node/val_glue.tl) on stdout: block 0 with the genesis alloc
# (src-tl/node/genesis.sh: C, G, B 0, A/S, R), then blocks 1..N as fetch.sh
# lines without prestate (the node executes them over its own full state),
# N the RPC's finalized block (or LAST). Catch-up is over the RPC; the
# validator fetches the blocks finalized after N over the resolver.
# With CACHE, the input is kept in that file and a restart fetches only the
# blocks finalized since (finalized blocks never change; the cache is
# rebuilt when its last block's hash is not the RPC's), so a restarted
# validator is back in a few seconds instead of refetching the chain.
# With rpc url "-" (no RPC: a devnet starting from genesis, or one with no
# tempo node) the input is block 0 from genesis.json alone (genesis.sh's E
# line in place of B 0 and R; the validator builds block 0), which a later
# run with an RPC extends.
# With DATADIR (a datadir v2, Store Format 3: scripts/mixnet/up.sh makes
# one per disk3 validator with scripts/harness/tl-datadir init from the
# genesis), the input is that datadir's, whatever the RPC: tl-datadir
# node-input's L line, genesis.sh's lines of its genesis and "F <state.v2>",
# the line a disk3 node opens its state from (without it the node stops,
# 89), as the benchmark harness's tempo front gives it (scripts/harness/tempo
# run_node). The store holds the state, so no block is fetched: the
# validator gets what was finalized over the resolver. With CACHE it is
# made once into the cache and read from there after, so a running
# validator's store is not read again.
# usage: scripts/node-devnet/val-input.sh <genesis.json> <rpc url | -> > node.txt
# env: LAST (last block to include; default the finalized head, 0: genesis only),
#      CACHE (a file to keep the input in), DATADIR (a datadir v2, above;
#      TL_DATADIR_TOOL reaches tl-datadir)
set -eu
G=$1; RPC=$2
S=$(dirname "$0")/../../src-tl/node
if [ -n "${DATADIR:-}" ]; then
  if [ -n "${CACHE:-}" ] && [ -s "$CACHE" ]; then cat "$CACHE"; exit 0; fi
  [ "$(cat "$DATADIR/tempolang/FORMAT" 2> /dev/null)" = 3 ] ||
    { echo "val-input: DATADIR $DATADIR is no datadir v2 (scripts/harness/tl-datadir init --chain $G --datadir $DATADIR)" >&2; exit 1; }
  TD=$(dirname "$0")/../harness/tl-datadir
  if [ -z "${CACHE:-}" ]; then bash "$TD" node-input --datadir "$DATADIR"; exit 0; fi
  bash "$TD" node-input --datadir "$DATADIR" > "$CACHE.part"; mv "$CACHE.part" "$CACHE"
  echo "val-input: datadir v2 $DATADIR" >&2
  cat "$CACHE"; exit 0
fi
if [ "$RPC" = - ]; then
  if [ -z "${CACHE:-}" ]; then sh "$S/genesis.sh" "$G" -; exit 0; fi
  sh "$S/genesis.sh" "$G" - > "$CACHE.part"; mv "$CACHE.part" "$CACHE"
  echo "val-input: genesis only, no rpc" >&2
  cat "$CACHE"; exit 0
fi
if [ -z "${LAST:-}" ]; then
  LAST=$(curl -sf -m 30 -X POST -H 'content-type: application/json' \
    --data '{"jsonrpc":"2.0","id":1,"method":"eth_getBlockByNumber","params":["finalized",false]}' "$RPC" | jq -r .result.number)
  [ "$LAST" != null ] || LAST=0   # nothing finalized yet
  LAST=$(printf '%d' "$LAST")
fi
if [ -z "${CACHE:-}" ]; then
  sh "$S/genesis.sh" "$G" "$RPC" 1
  [ "$LAST" -gt 0 ] && sh "$S/fetch.sh" "$RPC" 1 "$LAST"
  exit 0
fi
have=-1
if [ -s "$CACHE" ]; then
  have=$(awk '$1 == "B" { n = $2; h = $3 } END { print n + 0, h }' "$CACHE")
  hh=${have#* }; have=${have%% *}
  if [ "$have" -gt 0 ]; then
    rh=$(curl -sf -m 30 -X POST -H 'content-type: application/json' --data \
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_getBlockByNumber\",\"params\":[\"$(printf '0x%x' "$have")\",false]}" \
      "$RPC" | jq -r .result.hash) || rh=
    [ "$rh" = "$hh" ] || { echo "val-input: cache block $have is not the RPC's, refetching" >&2; have=-1; }
  fi
fi
if [ "$have" -lt 0 ]; then
  sh "$S/genesis.sh" "$G" "$RPC" 1 > "$CACHE.part"; mv "$CACHE.part" "$CACHE"; have=0
fi
if [ "$LAST" -gt "$have" ]; then
  # into a copy renamed over the cache, so a reader or a kill never sees
  # half a block
  sh "$S/fetch.sh" "$RPC" $((have + 1)) $((LAST - have)) > "$CACHE.part"
  cat "$CACHE" "$CACHE.part" > "$CACHE.new"; mv "$CACHE.new" "$CACHE"; rm -f "$CACHE.part"
fi
echo "val-input: blocks 1..$have cached, $((LAST > have ? LAST - have : 0)) fetched" >&2
cat "$CACHE"
