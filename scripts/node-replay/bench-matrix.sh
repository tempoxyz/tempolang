#!/bin/sh
# Import range matrix on one box: tl (one pinned core, and forked chunks
# with bench-par.sh) against tempo v1.18.3 re-execute (one task, then every
# core: its Execution stage without state roots) on 100,000-block ranges
# through mainnet's history. tempo's datadir is one download with every
# block's transactions and every changeset (--with-state-history), so
# re-execute can read the state below a historical range; the follower
# replays from the genesis (box-run.sh, blocks from the local tempo node)
# and keeps its snapshot at each range's base. Every root is checked on
# every block (all_ok must equal the range's length).
# usage: scripts/node-replay/bench-matrix.sh   (repo root, a fresh box)
# env: D (default /data), STARTS (range bases, default
#      "1000000 10000000 20000000 32250000"), N (blocks per range, default
#      100000), JOBS (chunks, default 12)
# Prints one "matrix <base+1>..<base+N> ..." line per measurement into
# $D/matrix.txt (and stdout) as it goes.
set -u
D=${D:-/data}; STARTS=${STARTS:-"1000000 10000000 20000000 32250000"}; N=${N:-100000}; JOBS=${JOBS:-12}
R=$PWD; T=$D/tempo-bin; W=$D/matrix; mkdir -p "$W"
ms() { date +%s%3N; }
say() { echo "matrix $*" | tee -a "$D/matrix.txt"; }
D=$D sh scripts/node-replay/box-setup.sh > "$W/setup.log" 2>&1 || { say "setup failed: $(tail -1 "$W/setup.log")"; exit 1; }
say "box $(nproc) cpus $(lscpu | sed -n 's/^Model name: *//p') commit $(git rev-parse --short HEAD 2> /dev/null || cat COMMIT 2> /dev/null)"
# 1. tempo datadir: transactions and every changeset, then the default
#    components (box-setup.sh: without them tempo node stops at once)
if [ ! -e "$D/tempo.ok" ]; then
  t0=$(ms)
  "$T" download --chain mainnet --datadir "$D/tempo" -y --with-txs --with-state-history > "$W/download.log" 2>&1
  "$T" download --chain mainnet --datadir "$D/tempo" -y >> "$W/download.log" 2>&1 || :
  touch "$D/tempo.ok"; say "download wall_ms=$(( $(ms) - t0 ))"
fi
node_up() {
  nohup "$T" node --chain mainnet --datadir "$D/tempo" --follow --http --http.addr 127.0.0.1 --http.port 8545 \
    --http.api debug,eth --disable-discovery --max-outbound-peers 0 --max-inbound-peers 0 \
    --rpc.max-response-size 1000 --rpc.max-connections 2000 > "$D/node.log" 2>&1 &
  echo $! > "$W/node.pid"
}
node_up
# 2. the follower from the genesis, its snapshot kept at every base
mkdir -p "$W/snaps"
for S in $STARTS; do
  if [ ! -s "$W/snaps/$S.bin" ]; then
    t0=$(ms)
    D=$D FOLLOW=0 SNAP_EVERY=250000 KEEP=2 SENDERS=${SENDERS:-8} sh scripts/node-replay/box-run.sh "$S" > "$W/gen-$S.log" 2>&1
    [ "$(sh scripts/node-replay/box-run.sh block "$D/snap.bin")" = "$S" ] || { say "genesis replay did not reach $S: $(tail -2 "$D/A.log" | tr '\n' ' ' | cut -c1-200)"; break; }
    cp "$D/snap.bin" "$W/snaps/$S.bin"; say "genesis replay to $S wall_ms=$(( $(ms) - t0 ))"
  fi
  F=$W/blocks-$S.rlp
  if [ ! -s "$F" ]; then
    JOBS=16 REQ=200 sh scripts/node-replay/fetch.sh http://127.0.0.1:8545 "$((S + 1))" "$((S + N))" \
      | cut -c3- | sed 's/^0x//' | tr -d '\n' | tr a-f A-F | basenc --base16 -d > "$F.tmp" && mv "$F.tmp" "$F"
  fi
done
kill "$(cat "$W/node.pid")" 2> /dev/null; sleep 10
# 3. per range: tl one core (best of 3), tl chunks, tempo re-execute
gzip -dc tests/node/vectors/presto_genesis.txt.gz | awk '/^B [1-9]/ { exit } /^[CEV] / { print }' > "$W/head.txt"
for S in $STARTS; do
  [ -s "$W/snaps/$S.bin" ] && [ -s "$W/blocks-$S.rlp" ] || continue
  a=$((S + 1)); b=$((S + N)); best=
  for i in 1 2 3; do
    { cat "$W/head.txt"; echo "Q 100000 1"; echo "U $W/snaps/$S.bin"; echo "Y $W/blocks-$S.rlp"; } | taskset -c 2 "$D/bin/node_follow" > "$W/tl-$S.log" 2>&1
    s=$(grep '^summary ' "$W/tl-$S.log" | tail -1)
    v() { echo "$s" | tr ' ' '\n' | sed -n "s/^$1=//p"; }
    [ "$(v all_ok)" = "$N" ] || { say "$a..$b tl all_ok=$(v all_ok) $(grep '^blk ' "$W/tl-$S.log" | head -1 | cut -c1-160)"; break; }
    w=$(v wall_ms); [ -n "$best" ] && [ "$best" -le "$w" ] || best=$w
  done
  [ -z "$best" ] || say "$a..$b tl 1core wall_ms=$best txs=$(v txs_total) mgas_per_s=$(( $(v mgas_per_s_x100) / 100 )) load: $(grep '^snapshot_load' "$W/tl-$S.log" | cut -c1-100)"
  W=$W/par-$S TLSNAP=$W/snaps/$S.bin B=$S BLOCKS=$W/blocks-$S.rlp BIN=$D/bin/node_follow JOBS=$JOBS RUNS=2 \
    sh scripts/node-replay/bench-par.sh tests/crypto/tlc.sh "$N" > "$W/par-$S.log" 2>&1
  say "$a..$b tl $JOBS chunks: $(tail -1 "$W/par-$S.log" | cut -c1-200)"
  t0=$(ms)
  if taskset -c 2 "$T" re-execute --chain mainnet --datadir "$D/tempo" --from "$a" --to "$b" --num-tasks 1 > "$W/rx1-$S.log" 2>&1
  then say "$a..$b tempo re-execute 1 task wall_ms=$(( $(ms) - t0 ))"; else say "$a..$b tempo re-execute 1 task failed: $(tail -1 "$W/rx1-$S.log" | cut -c1-160)"; fi
  t0=$(ms)
  if "$T" re-execute --chain mainnet --datadir "$D/tempo" --from "$a" --to "$b" > "$W/rxn-$S.log" 2>&1
  then say "$a..$b tempo re-execute $(nproc) cpus wall_ms=$(( $(ms) - t0 ))"; else say "$a..$b tempo re-execute all failed: $(tail -1 "$W/rxn-$S.log" | cut -c1-160)"; fi
done
