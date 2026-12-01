#!/bin/sh
# The tempolang node's container entrypoint (scripts/node-image/Dockerfile):
#   tempolang-node follow      a full-state follower of NET that serves JSON-RPC
#   tempolang-node validator   a tl validator of moderato (see below)
#
# follow: on an empty DATA_DIR it first converts tempo's newest snapshot of
# NET into DATA_DIR/snap.bin (scripts/node-replay/tempo-snap.sh: tempo
# download --with-state-history, then drivers/node_snapconv.tl, whose state
# root must match the block header's; the download is deleted afterwards).
# Then scripts/node-replay/run.sh follows from that snapshot: it catches up
# from UPSTREAM_RPC (debug_getRawBlock) and follows LIVE_RPC's finalized
# blocks (scripts/node-follow/fetch-live.sh, FIN=1: every finalization
# certificate BLS-verified against the network identity), executing every
# block and checking its state root, receipts root, bloom and gas. The
# upstream is a block source, not trusted: a block that does not verify
# stops the node. It writes snap.bin every SNAP_EVERY blocks (atomically)
# and resumes from it on a restart. The JSON-RPC listens on
# 0.0.0.0:RPC_PORT in load-balancer mode (the H line's seventh number,
# node/rpc_http.tl rh_lb): a request it cannot answer as an archive node
# would, or any request while its head block is more than STALE_SECS old,
# is answered HTTP 503, so a balancer retries it on another node.
# Exit status: the follower's (7: a block that did not verify; the node
# stops there and every restart stops at the same block; 9: a snapshot whose
# root did not match, moved aside so the next start converts a fresh one;
# 0 is turned into 1, as a follower that ends has lost its block source).
#
# Status (busybox httpd on STATUS_PORT): /cgi-bin/healthz (200 unless the
# follower stopped, or is live and imported nothing for STUCK_SECS),
# /cgi-bin/readyz (200 when the JSON-RPC answers eth_blockNumber with 200:
# it is live and its head is fresh), /cgi-bin/metrics (Prometheus text).
#
# validator: scripts/node-devnet/tl-validator-full.sh with the keys mounted
# at KEYS_DIR (signing.key, plain 0x-hex ed25519; signing.share once a DKG
# gave one; enode.key with DEVP2P=1), the vote journal under DATA_DIR (a
# restart never votes twice in a view), consensus on CONSENSUS_PORT,
# GENESIS_JSON (default: tempo dump-genesis --chain moderato) and the RPCs
# in VALIDATOR_RPCS (default https://rpc.moderato.tempo.xyz).
#
# env: NET (presto, mainnet, default; moderato), DATA_DIR (/data), RPC_PORT
#      (8545), STATUS_PORT (9100), RPC_WORKERS (4), STALE_SECS (15),
#      UPSTREAM_RPC (default the public RPC of NET), LIVE_RPC (default
#      UPSTREAM_RPC), SNAP_EVERY (20000), JOBS / REQ (catch-up requests,
#      8 / 50), STUCK_SECS (300), LOG_EVERY (print every n-th live blk
#      line, 100; lines not all ok always), TEMPO (the tempo binary for the
#      snapshot download)
set -eu
MODE=${1:-${MODE:-follow}}
R=${TL_ROOT:-/opt/tempolang}
cd "$R"
NET=${NET:-presto}; DATA_DIR=${DATA_DIR:-/data}
RPC_PORT=${RPC_PORT:-8545}; STATUS_PORT=${STATUS_PORT:-9100}
RPC_WORKERS=${RPC_WORKERS:-4}; STALE_SECS=${STALE_SECS:-15}
SNAP_EVERY=${SNAP_EVERY:-20000}; STUCK_SECS=${STUCK_SECS:-300}; LOG_EVERY=${LOG_EVERY:-100}
TEMPO=${TEMPO:-/usr/local/bin/tempo}
case $NET in
presto|mainnet) NET=presto; CHAIN=mainnet; PUB=https://rpc.tempo.xyz ;;
moderato|testnet) NET=moderato; CHAIN=moderato; PUB=https://rpc.moderato.tempo.xyz ;;
*) echo "tempolang-node: unknown NET $NET (presto or moderato)" >&2; exit 64 ;;
esac
UPSTREAM_RPC=${UPSTREAM_RPC:-$PUB}; LIVE_RPC=${LIVE_RPC:-$UPSTREAM_RPC}
ST=/tmp/tlnode
mkdir -p "$DATA_DIR" "$ST"
HOME=${HOME:-/tmp}; TMPDIR=${TMPDIR:-/tmp}; export HOME TMPDIR
# the fetchers built into the image (target/ links here: Dockerfile)
if [ -d "$R/target.prebuilt" ]; then mkdir -p /tmp/tl-target && cp -a "$R/target.prebuilt/." /tmp/tl-target/; fi
# mawk reads a pipe in blocks unless interactive: the lines would wait
AWKI=awk; ! awk -W version 2>&1 | grep -q mawk || AWKI="awk -W interactive"

log() { echo "tempolang-node: $*" >&2; }
phase() { echo "$1" > "$ST/phase"; log "phase $1"; }
# The status server: its CGI scripts read $ST (busybox httpd hands them no env).
status_server() {
  printf 'RPC_PORT=%s\nSTUCK_SECS=%s\nNET=%s\nMODE=%s\nDATA_DIR=%s\n' "$RPC_PORT" "$STUCK_SECS" "$NET" "$MODE" "$DATA_DIR" > "$ST/env"
  date +%s > "$ST/started"
  n=$(cat "$DATA_DIR/starts" 2> /dev/null || echo 0)
  echo $((n + 1)) > "$DATA_DIR/starts" 2> /dev/null || :
  echo starting > "$ST/phase"
  busybox httpd -p "$STATUS_PORT" -h "$R/scripts/node-image" -c /dev/null
}

follow() {
  status_server
  if [ -s "$DATA_DIR/snap.bin" ]; then
    log "resuming from $DATA_DIR/snap.bin at block $(sh scripts/node-replay/box-run.sh block "$DATA_DIR/snap.bin")"
  else
    phase bootstrap
    log "no snapshot: converting tempo's newest $CHAIN snapshot (tempo download --with-state-history into $DATA_DIR/tempo-snap)"
    b=$(W=$DATA_DIR/tempo-snap CHAIN=$CHAIN sh scripts/node-replay/tempo-snap.sh "$TEMPO" "$R/bin/node_snapconv" "$DATA_DIR/snap.bin")
    log "converted block $b into $DATA_DIR/snap.bin"
  fi
  phase catchup
  # run.sh: the genesis chainspec lines, Q (stop at the first block not all
  # ok), P (snapshots), H (the JSON-RPC), U (the snapshot), the catch-up, L
  # and the live blocks
  { SNAP=$DATA_DIR/snap.bin SNAP_EVERY=$SNAP_EVERY EVERY=1000 NET=$NET LIVE_RPC=$LIVE_RPC \
      JOBS=${JOBS:-8} REQ=${REQ:-50} FOLLOW_BIN=$R/bin/node_follow \
      HTTP="$RPC_PORT 0 0 $RPC_WORKERS 0 1 $STALE_SECS" \
      sh scripts/node-replay/run.sh none "$UPSTREAM_RPC" head 1 2>&1 || echo "exit $?"; } | watch_lines > "$ST/exit"
  st=$(sed -n 's/^exit //p' "$ST/exit" | tail -1); st=${st:-0}
  phase stopped
  case $st in
  7) log "STOPPED: a block did not verify against this node's execution (state root, receipts, bloom, gas or certificate); see its blk line above" ;;
  9) log "the snapshot's state root did not match: moved aside, the next start converts a fresh one"; mv -f "$DATA_DIR/snap.bin" "$DATA_DIR/snap.bin.bad" ;;
  0) log "the block source ended (fetch-live gave up?): exiting to be restarted"; st=1 ;;
  *) log "the follower exited with status $st" ;;
  esac
  exit "$st"
}

# The follower's lines: status files for the CGI scripts, and to stderr the
# summaries, run.sh's own lines, every LOG_EVERY-th blk line and every blk
# line not all ok. "exit <status>" (the pipeline's) goes to stdout.
watch_lines() {
  $AWKI -v S="$ST" -v E="$LOG_EVERY" '
    function put(f, v) { print v > (S "/" f); close(S "/" f) }
    /^exit [0-9]+$/ { print; fflush(); next }
    $1 == "blk" {
      n++; put("head", $2); put("blocks", n)
      for (i = 3; i <= NF; i++) { split($i, kv, "="); if (kv[1] == "lag_ms") put("lag_ms", kv[2]); if (kv[1] == "us") put("import_us", kv[2]) }
      cmd = "date +%s"; cmd | getline t; close(cmd); put("last_blk", t)
      if (live == 0) { live = 1; put("phase", "live") }
      if ($0 ~ /=bad/) { bad++; put("bad", bad) }
      if ($0 ~ /=bad/ || E <= 1 || n % E == 1) { print $0 > "/dev/stderr"; fflush("/dev/stderr") }
      next
    }
    /^summary / {
      for (i = 2; i <= NF; i++) { split($i, kv, "="); if (kv[1] == "last") put("head", kv[2]); if (kv[1] == "rpc_oldest") put("rpc_oldest", kv[2]) }
    }
    { print $0 > "/dev/stderr"; fflush("/dev/stderr") }'
}

validator() {
  [ "$NET" = moderato ] || { log "validator mode runs on moderato only (NET=moderato)"; exit 64; }
  KEYS_DIR=${KEYS_DIR:-/keys}; CONSENSUS_PORT=${CONSENSUS_PORT:-8000}
  [ -s "$KEYS_DIR/signing.key" ] || { log "no $KEYS_DIR/signing.key (plain 0x-hex ed25519 signing key)"; exit 64; }
  # tl-validator-full.sh reads the slot directory <dir>/<ip:port>
  SLOT=$DATA_DIR/slot/0.0.0.0:$CONSENSUS_PORT
  mkdir -p "$SLOT" "$DATA_DIR/bin" "$DATA_DIR/launcher"
  for k in signing.key signing.share enode.key; do
    if [ -e "$KEYS_DIR/$k" ]; then ln -sf "$KEYS_DIR/$k" "$SLOT/$k"; else rm -f "$SLOT/$k"; fi
  done
  G=${GENESIS_JSON:-$DATA_DIR/genesis.json}
  if [ ! -s "$G" ]; then "$TEMPO" dump-genesis --chain moderato 2> /dev/null | sed -n '/^{/,$p' > "$G.tmp" && mv "$G.tmp" "$G"; fi
  status_server
  phase validator
  BIN_DIR=$DATA_DIR/bin TL_LAUNCHER_CACHE=$DATA_DIR/launcher RPC=${VALIDATOR_RPCS:-$PUB} \
    exec sh scripts/node-devnet/tl-validator-full.sh "$SLOT" "$G" "$DATA_DIR/journal"
}

case $MODE in
follow) follow ;;
validator) validator ;;
*) echo "usage: tempolang-node [follow|validator]" >&2; exit 64 ;;
esac
