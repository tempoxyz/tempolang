#!/bin/sh
# Three Tempo clients on the same mainnet blocks, on one box: tempo (the
# Rust reference, release TEMPO_VERSION), the tempolang follower and zempo
# (tempoxyz/zempo, the Zig node, built outside this tree by
# scripts/mixnet/zempo-build.sh). From the repository root on a boxctl box:
#   scripts/node-replay/bench-three.sh <tlc> [N]     (default N 100000)
# 1. zempo's tempo and zempo-dev (zempo-build.sh, ZEMPO_DIR) and its
#    tools/legacy-import, built with every core.
# 2. tempo's oldest listed mainnet snapshot (block B) as a minimal datadir
#    ($W/rdb, the download bench-later.sh then reuses); a copy of it goes
#    through legacy-import into zempo's pristine datadir of block B
#    ($W/zdb0; its state root and finalization certificate are checked).
# 3. scripts/node-replay/bench-later.sh <tlc> N on the same W: the tl
#    follower from its converted snapshot of B over blocks B+1..B+N on one
#    pinned core (every root checked, best of RUNS), and tempo import of the
#    same block file (its single-threaded Execution stage, its
#    MerkleExecute stage); RSS=<file> makes it record each run's max RSS
#    and CPU time (GNU time).
# 4. zempo-dev replay of B+1..B+N from a copy of zdb0 on the same pinned
#    core (each block's gas, receipts root, bloom and state root checked).
#    It fetches each batch of blocks over RPC between executions, from tempo
#    node on $W/rdb (which holds them after the import; its --follow points
#    nowhere, so it serves debug_getRawBlock and syncs nothing), so its time
#    is the sum of its replay-timing phases: execute, state root, write.
# 5. Startup and live follow, the three at once for FOLLOW_S seconds with
#    nothing else running: tempo node --follow on $W/rdb (at B+N after the
#    import), zempo's tempo node --follow on its replayed datadir, and the
#    tl follower (box-run.sh) from its snapshot of B. Startup is the time
#    from exec to the first answer of its RPC (tempo, zempo) or the
#    snapshot load (tl, which serves no RPC there). Lag is the time from a
#    block's timestamp (timestampMillis) to the first poll that sees it as
#    the node's head (tempo, zempo; every POLL_MS) or to its import (tl's
#    lag_ms), over the blocks from the first one under 5 s (caught up).
# Prints one "three ..." line per measurement, with the CPU and versions.
# env: W (default target/bench-three), CPU (default 2), RUNS (default 3),
#      ZEMPO_DIR (default ~/zempo), ZEMPO_REV (default HEAD: the checkout),
#      TEMPO_VERSION (default 1.18.3), RPC (default https://rpc.tempo.xyz),
#      FOLLOW_S (default 900; 0 skips step 5), POLL_MS (default 100),
#      ZEMPO (default 1 when ZEMPO_DIR is a git checkout, else 0: 0 skips
#      zempo in every step, for a box that can't clone it)
# helper (no network; tests/node/replaybox):
#   bench-three.sh pct <name>   the lag line of the lags (ms) on stdin
set -eu
# p50/p90/p99/max of the lags on stdin, from the first one under 5 s
pct() {
  awk 'c || $1 < 5000 { c = 1; print }' | sort -n | awk -v p="$1" '{ a[NR] = $1 }
    END { if (NR) printf "three follow %s blocks=%d lag_ms p50=%d p90=%d p99=%d max=%d\n", p, NR, a[int(NR * .5) + 1], a[int(NR * .9) + 1], a[int(NR * .99) + 1], a[NR]
          else print "three follow " p " never caught up" }'
}
[ "${1:-}" != pct ] || { pct "$2"; exit 0; }
TLC=$1; N=${2:-100000}
R=$(cd "$(dirname "$0")/../.." && pwd)
W=${W:-$R/target/bench-three}; CPU=${CPU:-2}; TV=${TEMPO_VERSION:-1.18.3}
RPC=${RPC:-https://rpc.tempo.xyz}; FOLLOW_S=${FOLLOW_S:-900}; POLL_MS=${POLL_MS:-100}
export ZEMPO_DIR=${ZEMPO_DIR:-$HOME/zempo} ZEMPO_REV=${ZEMPO_REV:-HEAD}
[ -d "$ZEMPO_DIR/.git" ] && Z=1 || Z=0; Z=${ZEMPO:-$Z}
mkdir -p "$W"
ms() { echo $(( $(date +%s%N) / 1000000 )); }
mb() { echo $(( $(du -sk "$1" | cut -f1) / 1024 )); }
for t in jq curl /usr/bin/time taskset; do
  command -v $t > /dev/null || { sudo apt-get update -qq && sudo apt-get install -y -qq jq curl time util-linux; } > /dev/null 2>&1
done
echo "three cpu=\"$(lscpu | sed -n 's/^Model name: *//p' | head -1)\" cpus=$(nproc) mem_gb=$(( $(awk '/MemTotal/ { print $2 }' /proc/meminfo) / 1048576 )) kernel=$(uname -r)"
echo "three tempolang=$(git -C "$R" rev-parse HEAD 2> /dev/null || cat "$R/.commit" 2> /dev/null || echo unknown)"

# 1. zempo
ZT=$W/zempo-tempo; ZD=$W/zempo-dev; LI=$W/legacy-import
if [ "$Z" = 0 ]; then echo "three zempo=skipped (no checkout at $ZEMPO_DIR)"; else
if [ ! -x "$ZD" ]; then
  out=$(ZEMPO_JOBS=$(nproc) ZEMPO_OPT=ReleaseSafe sh "$R/scripts/mixnet/zempo-build.sh" 2> "$W/zempo-build.log")
  cp "$(echo "$out" | sed -n 1p)" "$ZT"; cp "$(echo "$out" | sed -n 2p)" "$ZD"
fi
ZIG=$(sed -n 's/^zempo-build: zig .* at //p' "$W/zempo-build.log" | tail -1)
if [ ! -x "$LI" ]; then
  (cd "$ZEMPO_DIR/tools/legacy-import" && "$ZIG" build -Doptimize=ReleaseSafe) > "$W/li-build.log" 2>&1
  cp "$ZEMPO_DIR/tools/legacy-import/zig-out/bin/legacy-import" "$LI"
fi
echo "three zempo=$(git -C "$ZEMPO_DIR" rev-parse HEAD) $("$ZT" --version 2>&1 | head -1)"
fi

# 2. the snapshot, tempo's datadir and zempo's import of it
TEMPO=$W/tempo-$TV
if [ ! -x "$TEMPO" ]; then
  curl -sfL "https://github.com/tempoxyz/tempo/releases/download/tempo%2Fv$TV/tempo-v$TV-x86_64-unknown-linux-gnu.tar.gz" | tar xz -C "$W"
  mv "$W/tempo-v$TV-x86_64-unknown-linux-gnu" "$TEMPO"
fi
echo "three tempo=$("$TEMPO" --version 2>&1 | tr -s ' \n' ' ' | cut -c1-160)"
if [ ! -s "$W/snap.url" ]; then
  "$TEMPO" download --chain mainnet --list 2> /dev/null | awk '/manifest.json/ { u = $NF } END { print u }' > "$W/snap.url"
fi
SNAP=$(cat "$W/snap.url"); B=$(curl -sf "$SNAP" | jq -r .block); LAST=$((B + N))
echo "three range snapshot=$SNAP blocks $((B + 1))..$LAST"
if [ ! -e "$W/rdb.ok" ]; then
  rm -rf "$W/rdb"; t0=$(ms)
  "$TEMPO" download --chain mainnet --manifest-url "$SNAP" -y --minimal --datadir "$W/rdb" > "$W/download.log" 2>&1
  echo "three tempo_download wall_ms=$(( $(ms) - t0 ))"; touch "$W/rdb.ok"
fi
if [ "$Z" = 1 ] && [ ! -e "$W/zdb0.ok" ]; then
  [ ! -e "$W/rdb.imported" ] || { echo "three: $W/rdb is past block $B" >&2; exit 1; }
  rm -rf "$W/zdb0" "$W/rdb.copy"; cp -a "$W/rdb" "$W/rdb.copy"; t0=$(ms)
  "$LI" import --chain mainnet --from "$W/rdb.copy" --datadir "$W/zdb0" --rpc "$RPC" > "$W/li.log" 2>&1 \
    || { echo "three: legacy-import failed" >&2; tail -3 "$W/li.log" >&2; exit 1; }
  echo "three zempo_import wall_ms=$(( $(ms) - t0 )) disk_mb=$(mb "$W/zdb0")"
  rm -rf "$W/rdb.copy"; touch "$W/zdb0.ok"
fi

# 3. tl and tempo (bench-later.sh; LATER=0 skips it on a rerun)
RSS=$W/rss.txt
if [ "${LATER:-1}" = 1 ]; then
  : > "$RSS"
  W=$W RUNS=${RUNS:-3} CPU=$CPU SNAP=$SNAP TEMPO=$TEMPO RSS=$RSS sh "$R/scripts/node-replay/bench-later.sh" "$TLC" "$N" | sed 's/^/three later /'
fi
sed 's/^/three /' "$RSS"
echo "three disk tempo_rdb_mb=$(mb "$W/rdb") tl_snap_mb=$(mb "$W/tl-$B.snap")"

# 4. zempo, its blocks from tempo node on the imported datadir
if [ "$Z" = 1 ]; then
"$TEMPO" node --chain mainnet --datadir "$W/rdb" --follow http://127.0.0.1:9 --http --http.addr 127.0.0.1 \
  --http.port 18645 --http.api eth,debug --port 30333 --discovery.port 30333 --authrpc.port 18651 \
  --disable-discovery > "$W/src.log" 2>&1 &
SP=$!
SRC=http://127.0.0.1:18645
until curl -sf -m 2 -H 'content-type: application/json' -d '{"jsonrpc":"2.0","id":1,"method":"debug_getRawBlock","params":["'"$(printf '0x%x' "$LAST")"'"]}' "$SRC" | grep -q '"result":"0x'; do
  kill -0 "$SP" 2> /dev/null || { echo "three: tempo source node exited" >&2; tail -3 "$W/src.log" >&2; exit 1; }; sleep 1
done
rm -rf "$W/zdb1"; cp -a "$W/zdb0" "$W/zdb1"
/usr/bin/time -o "$W/zr.time" -f "maxrss_kb=%M user_s=%U sys_s=%S wall_s=%e" \
  taskset -c "$CPU" "$ZD" replay --datadir "$W/zdb1" --rpc "$SRC" --to "$LAST" --report 10000 --timings 1 > "$W/zr.log" 2>&1 \
  || { echo "three: zempo replay failed" >&2; tail -3 "$W/zr.log" >&2; exit 1; }
grep -q "replay: done at $LAST: $N blocks" "$W/zr.log" || { echo "three: zempo replay did not reach $LAST" >&2; tail -2 "$W/zr.log" >&2; exit 1; }
awk '/replay-timing:/ { n++; g += $(NF-4); x += $(NF-2); r += $(NF-1); w += $NF }
  END { printf "three zempo_replay blocks=%d gas=%d execute_ms=%d root_ms=%d write_ms=%d total_ms=%d\n", n, g, x / 1000, r / 1000, w / 1000, (x + r + w) / 1000 }' "$W/zr.log"
echo "three zempo_replay $(cat "$W/zr.time") disk_mb=$(mb "$W/zdb1")"
kill "$SP"; wait "$SP" 2> /dev/null || :
fi

# 5. startup and live follow
[ "$FOLLOW_S" != 0 ] || exit 0
F=$W/follow; rm -rf "$F"; mkdir -p "$F/tl/bin"
cp "$W/node_follow" "$F/tl/bin/node_follow"; cp "$W/tl-$B.snap" "$F/tl/snap.bin"
(cd "$R" && sh scripts/node-replay/senders.sh build "$TLC" "$F/tl/bin/node_senders") > /dev/null 2>&1
up() { # name url pid: ms from now until the RPC answers
  t0=$(ms)
  while ! curl -sf -m 2 -H 'content-type: application/json' \
    -d '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}' "$2" > /dev/null 2>&1; do
    kill -0 "$3" 2> /dev/null || { echo "three startup $1 exited"; return 0; }; sleep 0.05
  done
  echo "three startup $1 rpc_ms=$(( $(ms) - t0 ))"
}
poll() { # name url: "<now ms> <number> <timestamp ms>" whenever the head moves
  last=0; end=$(( $(date +%s) + FOLLOW_S )); s=$(awk -v m="$POLL_MS" 'BEGIN { print m / 1000 }')
  while [ "$(date +%s)" -lt "$end" ]; do
    l=$(curl -sf -m 2 -H 'content-type: application/json' \
      -d '{"jsonrpc":"2.0","id":1,"method":"eth_getBlockByNumber","params":["latest",false]}' "$2" \
      | jq -r '.result | "\(.number | tonumber) \(if .timestampMillis then (.timestampMillis | tonumber) else ((.timestamp | tonumber) * 1000 + ((.timestampMillisPart // "0x0") | tonumber)) end)"' 2> /dev/null) || l=
    case $l in [0-9]*) [ "${l%% *}" -le "$last" ] || { echo "$(ms) $l"; last=${l%% *}; } ;; esac
    sleep "$s"
  done > "$F/$1.poll"
}
t0=$(ms)
"$TEMPO" node --chain mainnet --datadir "$W/rdb" --follow --http --http.addr 127.0.0.1 --http.port 18545 \
  --http.api eth --port 30313 --discovery.port 30313 --authrpc.port 18551 > "$F/tempo.log" 2>&1 &
TP=$!
ZP=
if [ "$Z" = 1 ]; then
  "$ZT" node --chain mainnet --datadir "$W/zdb1" --follow --http --http.addr 127.0.0.1 --http.port 28545 \
    --http.api eth --port 30323 --discovery.port 30323 --authrpc.port 28551 > "$F/zempo.log" 2>&1 &
  ZP=$!
fi
(cd "$R" && D=$F/tl RPC=$RPC sh scripts/node-replay/box-run.sh head) > "$F/tl.out" 2>&1 &
LP=$!
trap 'kill $TP $ZP $LP 2> /dev/null; pkill -f "$F/tl/bin/" 2> /dev/null || :' EXIT
up tempo http://127.0.0.1:18545 "$TP" > "$F/up.tempo" & U1=$!
: > "$F/up.zempo"; : > "$F/zempo.poll"; U2=
[ "$Z" = 0 ] || { up zempo http://127.0.0.1:28545 "$ZP" > "$F/up.zempo" & U2=$!; }
poll pub "$RPC" & Q0=$!
wait $U1 $U2; cat "$F/up.tempo" "$F/up.zempo"
poll tempo http://127.0.0.1:18545 & Q1=$!
Q2=; [ "$Z" = 0 ] || { poll zempo http://127.0.0.1:28545 & Q2=$!; }
wait $Q0 $Q1 $Q2
hwm() { awk '/VmHWM/ { print $2 }' "/proc/$1/status" 2> /dev/null; }
TLP=$(pgrep -f "$F/tl/bin/node_follow" | head -1 || :)
echo "three follow maxrss_kb tempo=$(hwm "$TP") zempo=$([ -z "$ZP" ] || hwm "$ZP") tl=$([ -z "$TLP" ] || hwm "$TLP") disk_mb tempo=$(mb "$W/rdb") zempo=$([ "$Z" = 0 ] || mb "$W/zdb1")"
grep -m1 '^snapshot_load' "$F/tl/A.log" | cut -c1-200 | sed 's/^/three startup tl /' || :
for p in tempo $([ "$Z" = 0 ] || echo zempo) pub; do awk '{ print $1 - $3 }' "$F/$p.poll" | pct "$p"; done
sed -n 's/^blk .*lag_ms=\([0-9-]*\).*/\1/p' "$F/tl/A.log" | pct tl
