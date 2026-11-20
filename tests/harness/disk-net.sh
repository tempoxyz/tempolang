#!/usr/bin/env bash
# tests/harness/disk-net.sh: a local net of tempolang validators over one
# state-bloat datadir v1 (Store Format 2), for STATE_FILES=disk
# (node/state_disk.tl). As tests/harness/local-net.sh, tempo-xtask
# generate-devnet makes the run genesis R (validators on 127.0.0.1) and a
# snapshot genesis G; the datadir is built once as the benchmark does
# (tempo init --chain G, tempo-setup init-from-binary-dump --chain G DUMP,
# tempo-setup regenesis --chain R --sync-validator-config-v2) and copied
# to every node (NODES of R's 4 validators run).
#
#   XTASK=tempo-xtask bash tests/harness/disk-net.sh TEMPO_BUNDLE DUMP [SECONDS] [RESTART]
#
# Checks: the store root after regenesis (EXPECT_ROOT when set), every
# node's start (process start to "node: state files root", the root the
# node starts block 1 on, which must be the store's), its RSS then and
# after blocks (VmRSS / VmHWM), that every node finalizes >= MIN_FIN
# blocks with one state root per height, and with RESTART=1 that node 0,
# stopped with SIGINT and started again, resumes from its store and
# finalizes past where it stopped. SNAP_GENESIS replaces G (the bloat
# dump's own genesis, so EXPECT_IMPORT_ROOT can check the import). ALT_BUNDLE runs node ALT_NODE (default
# the last) on another bundle, such as a STATE_FILES=full build, so every
# block's root is checked by both backends in one net. Logs and numbers in
# $W (kept; KEEP=0 removes them). The bundle's tl-datadir makes a v0
# datadir by default; the net needs v1, so TL_DATADIR_V1=1 (exported, for
# init, init-from-binary-dump and every node's node input).
set -euo pipefail
export TL_DATADIR_V1=1
T=$(readlink -f "$1"); DUMP=$(readlink -f "$2")
SECS=${3:-180}; RESTART=${4:-0}; MIN_FIN=${MIN_FIN:-3}
W=$(mktemp -d "${TMPDIR:-/tmp}/tl-disknet.XXXXXX")
BIN=$W/opt/bin; mkdir -p "$BIN"
cp "$T" "$BIN/tempo"; ln -s tempo "$BIN/tempo-setup"
if [ -n "${ALT_BUNDLE:-}" ]; then mkdir -p "$W/alt/bin"; cp "$ALT_BUNDLE" "$W/alt/bin/tempo"; fi
X=${XTASK:-tempo-xtask}
V=127.0.0.1:8000,127.0.0.1:8100,127.0.0.1:8200,127.0.0.1:8300
common=(--force --image-tag x --genesis-url file:///opt/tempo/config/genesis.json --chain-id 42429
  --gas-limit 5000000000 --general-gas-limit 1500000000 --epoch-length 302400 --accounts 20)
"$X" generate-devnet --output "$W/run" "${common[@]}" --validators "$V" --seed 1 > "$W/xtask-run.log" 2>&1
"$X" generate-devnet --output "$W/snap" "${common[@]}" --validators 10.9.9.1:9999,10.9.9.2:9999,10.9.9.3:9999,10.9.9.4:9999 --seed 7 > "$W/xtask-snap.log" 2>&1
R=$W/run/genesis.json
G=${SNAP_GENESIS:-$W/snap/genesis.json}
NN=${NODES:-4}
ALT_NODE=${ALT_NODE:-$((NN - 1))}
PIDS=()
cleanup() { pkill -9 -f "$W/" 2> /dev/null || :; [ "${KEEP:-1}" = 1 ] || rm -rf "$W"; }
trap cleanup EXIT
ok() { echo "ok   $*"; }
fail() { echo "FAIL $*"; exit 1; }
ms() { date +%s%3N; }
TV=/usr/bin/time
D0=$W/n0/data
mkdir -p "$W/n0"
$TV -v -o "$W/init.time" "$BIN/tempo" init --chain "$G" --datadir "$D0" > "$W/init.log" 2>&1
$TV -v -o "$W/import.time" "$BIN/tempo-setup" init-from-binary-dump --chain "$G" --datadir "$D0" "$DUMP" > "$W/import.log" 2>&1
$TV -v -o "$W/regen.time" "$BIN/tempo-setup" regenesis --chain "$R" --datadir "$D0" --sync-validator-config-v2 > "$W/regen.log" 2>&1
IROOT=$(sed -n 's/.* root=\(0x[0-9a-f]*\).*/\1/p' "$W/import.log" | head -1)
if [ -n "${EXPECT_IMPORT_ROOT:-}" ]; then [ "$IROOT" = "$EXPECT_IMPORT_ROOT" ] && ok "import root $IROOT" || fail "import root $IROOT != $EXPECT_IMPORT_ROOT"; fi
ok "datadir: import $(awk -F': ' '/Elapsed/ {print $2}' "$W/import.time"), $(awk '/Maximum resident/ {printf "%.2f GB", $6/1048576}' "$W/import.time") peak RSS"
DT=$(ls "$BIN"/.tempolang/*/bin/datadir_tool | head -1)
SK=$D0/tempolang/state.kv
"$DT" meta "$SK" > "$W/meta0.txt"
ROOT0=$(sed -n 's/.* root=\(0x[0-9a-f]*\).*/\1/p' "$W/meta0.txt")
if [ -n "${EXPECT_ROOT:-}" ]; then [ "$ROOT0" = "$EXPECT_ROOT" ] && ok "store root after regenesis $ROOT0" || fail "store root $ROOT0 != $EXPECT_ROOT"; else ok "store root after regenesis $ROOT0"; fi
du -sk "$D0" > "$W/du.txt"
for i in $(seq 1 $((NN - 1))); do mkdir -p "$W/n$i"; cp -a --sparse=always "$D0" "$W/n$i/data"; done
ok "$NN datadirs ($(awk '{printf "%.1f GiB on disk", $1/1048576}' "$W/du.txt") each)"

start_node() { # i run
  local i=$1 N=$W/n$1 C=$W/n$1/config cfg=$W/run/127.0.0.1:$((8000 + 100 * $1)).json
  mkdir -p "$C"
  printf '%s' "$(jq -r '.consensus_on_disk_signing_key' "$cfg")" > "$C/signing.key"
  printf '%s' "$(jq -r '.consensus_on_disk_signing_share' "$cfg")" > "$C/signing.share"
  printf '%s' "$(jq -r '.execution_p2p_disc_key' "$cfg")" > "$C/enode.key"
  cp "$R" "$C/genesis.json"
  local args=(--datadir "$N/data" --chain "$C/genesis.json"
    --consensus.signing-key "$C/signing.key" --consensus.signing-share "$C/signing.share"
    --consensus.listen-address 0.0.0.0:$((8000 + 100 * i)) --consensus.metrics-address 0.0.0.0:$((8002 + 100 * i))
    --consensus.wait-to-rebroadcast-nullify 5s --consensus.wait-before-peers-redial 500ms
    --consensus.wait-before-peers-reping 1s --consensus.wait-before-peers-discovery 5s
    --consensus.connection-per-peer-min-period 5s --consensus.handshake-per-ip-min-period 5s
    --consensus.use-local-defaults --consensus.bypass-ip-check
    --port $((8001 + 100 * i)) --discovery.port $((8001 + 100 * i)) --p2p-secret-key "$C/enode.key"
    --trusted-peers enode://00@127.0.0.1:8101
    --http --http.addr 0.0.0.0 --http.port $((18545 + 10 * i)) --http.api all
    --metrics 0.0.0.0:$((19000 + 10 * i)))
  ms > "$N/start.ms.$2"
  local tb=$BIN/tempo
  if [ -n "${ALT_BUNDLE:-}" ] && [ "$i" = "$ALT_NODE" ]; then tb=$W/alt/bin/tempo; fi
  (cd "$N" && exec $TV -v -o "$N/node.time.$2" "$tb" node "${args[@]}" > "$N/node.log.$2" 2>&1) &
  PIDS[$i]=$!
  # the ready time, as soon as the line is there
  (for _ in $(seq 1 30000); do grep -q 'state files root' "$N/node.log.$2" 2> /dev/null && { ms > "$N/ready.at.$2"; exit 0; }; sleep 0.01; done) &
}
vpid() { pgrep -f "sx_validator_full $((8000 + 100 * $1)) " | head -1; }
rss() { local p; p=$(vpid "$1"); [ -n "$p" ] && awk '/VmRSS|VmHWM/ {printf "%s %.0f MB  ", $1, $2/1024}' "/proc/$p/status"; }
wait_ready() { # i run -> ms to "state files root"
  local i=$1 L=$W/n$1/node.log.$2 t0 k=0
  t0=$(cat "$W/n$i/start.ms.$2")
  while ! grep -q 'state files root' "$L" 2> /dev/null; do
    sleep 0.05; k=$((k + 1)); [ $k -lt 6000 ] || fail "n$i: no 'state files root' in 300 s"
    [ ! -s "$W/n$i/node.time.$2" ] || { tail -20 "$L"; fail "n$i exited"; }
  done
  while [ ! -s "$W/n$i/ready.at.$2" ]; do sleep 0.01; done
  echo $(( $(cat "$W/n$i/ready.at.$2") - t0 ))
}
rpc() { curl -sf -m 3 -H 'content-type: application/json' --data "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$2\",\"params\":$3}" "http://127.0.0.1:$1"; }
fin_of() { local h; h=$(rpc $((18545 + 10 * $1)) eth_getBlockByNumber '["finalized",false]' | jq -r '.result.number // "0x0"' 2> /dev/null || echo 0x0); echo $((h)); }
root_at() { rpc $((18545 + 10 * $1)) eth_getBlockByNumber "[\"$(printf '0x%x' "$2")\",false]" | jq -r '.result.stateRoot // "none"' 2> /dev/null || echo none; }

for i in $(seq 0 $((NN - 1))); do start_node "$i" 1; done
for i in $(seq 0 $((NN - 1))); do
  t=$(wait_ready "$i" 1)
  sr=$(sed -n 's/.*state files root \([0-9a-f]*\).*/0x\1/p' "$W/n$i/node.log.1" | head -1)
  echo "$t" > "$W/n$i/ready.ms"
  ok "n$i ready in $t ms, block 1 parent state $sr, $(rss "$i")"
  [ "$sr" = "$ROOT0" ] || fail "n$i starts on $sr, the store holds $ROOT0"
done
wait_fin() { # min secs
  local deadline=$((SECONDS + $2)) all; fin=()
  while [ $SECONDS -lt $deadline ]; do
    sleep 3; fin=(); all=1
    for i in $(seq 0 $((NN - 1))); do fin+=("$(fin_of "$i")"); done
    for f in "${fin[@]}"; do [ "$f" -ge "$1" ] || all=0; done
    [ $all = 1 ] && return 0
  done
  return 1
}
wait_fin "$MIN_FIN" "$SECS" || { for i in $(seq 0 $((NN - 1))); do echo "--- n$i"; tail -12 "$W/n$i/node.log.1"; done; fail "finalized ${fin[*]} (want >= $MIN_FIN)"; }
ok "all $NN nodes finalized >= $MIN_FIN: ${fin[*]}"
for h in 1 2 3; do
  rs=(); for i in $(seq 0 $((NN - 1))); do rs+=("$(root_at "$i" "$h")"); done
  [ "$(printf '%s\n' "${rs[@]}" | sort -u | wc -l)" = 1 ] && [ "${rs[0]}" != none ] && ok "block $h state root ${rs[0]} on every node" || fail "block $h roots ${rs[*]}"
done
for i in $(seq 0 $((NN - 1))); do echo "     n$i after blocks: $(rss "$i")"; done
if [ "$RESTART" = 1 ]; then
  f0=$(fin_of 0)
  # a crash, not a clean stop (the validator does not stop on SIGINT)
  pkill -9 -f "$W/n0/" || :
  while pgrep -f "$W/n0/" > /dev/null; do sleep 0.1; done
  "$DT" meta "$W/n0/data/tempolang/state.kv" > "$W/meta-stop.txt"
  sroot=$(sed -n 's/.* root=\(0x[0-9a-f]*\).*/\1/p' "$W/meta-stop.txt")
  ok "n0 stopped at finalized $f0, store root $sroot"
  start_node 0 2
  t=$(wait_ready 0 2)
  ok "n0 restarted: ready in $t ms, $(rss 0); $(grep -h 'from the block store' "$W/n0/node.log.2" | head -1)"
  wait_fin $((f0 + 2)) "$SECS" || { tail -20 "$W/n0/node.log.2"; fail "after restart finalized ${fin[*]} (want >= $((f0 + 2)))"; }
  ok "after the restart all finalized >= $((f0 + 2)): ${fin[*]}"
  h=$((f0 + 1)); rs=(); for i in $(seq 0 $((NN - 1))); do rs+=("$(root_at "$i" "$h")"); done
  [ "$(printf '%s\n' "${rs[@]}" | sort -u | wc -l)" = 1 ] && ok "block $h state root ${rs[0]} on every node" || fail "block $h roots ${rs[*]}"
fi
echo "logs and numbers in $W"
