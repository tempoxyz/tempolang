#!/bin/sh
# Storage scorecard axis "load": sustained txgen load on the datadir import.sh
# left (docs/ARCHITECTURE.md, "Storage scorecard"; docs/REAL_STATE.md).
#   scripts/storage/load.sh <impl> <dataset>
#   CPUS=0-7 MEM_CAP=24G COLD=1 scripts/storage/load.sh tempolang bloat10g
# Both implementations run the same way: the imported datadir is copied
# (unmeasured) to $SD/dd/load-<impl>-<dataset>, regenesis writes the
# one-validator devnet genesis of startup.sh into the copy, and the node runs as
# a lone validator (consensus on 127.0.0.1:8000, HTTP RPC on $PORT) with the
# argv of tempo's bench-e2e.nu (scripts/storage/txgen.nu node-args: its base
# args and E2E_LOCAL_RETH_ARGS, each one the binary lacks dropped and logged),
# taskset -c $CPUS, MEM_CAP and COLD as every axis. The copy is deleted after.
# Then two txgen phases of DURATION s (default 90) at TPS offered (default
# 50000), bench-e2e.nu's PRESET (default tip20) through its own
# txgen-run-preset-pipeline (txgen.nu pipeline; accounts funded by the dump):
#   cold  right after the node answers (COLD=1: page cache dropped at start)
#   warm  on the same running node, right after cold
# Per phase, over the blocks after the first 5 (bench-e2e.nu's summary): tps
# and mgas_s (included txs and gas of the kept blocks after the first, over the
# first-to-last kept timestamp span), block time p50/p99, and read_b_per_tx:
# bytes the block device holding the datadir read over the phase per included
# tx (read amplification: the state bytes a payment costs from disk). Needs
# TXGEN_TEMPO_BIN, TXGEN_BENCH_BIN and nu; the reference's source at $SD/src/tempo.
set -eu
. "$(dirname "$0")/lib.sh"; . "$(dirname "$0")/impl.sh"
impl=$1; ds=$2
bin=$(impl_bin "$impl"); src=$(impl_datadir "$impl" "$ds")
case ${CPUS:-} in *-*) [ -n "${TXGEN_CPUS:-}" ] || TXGEN_CPUS=$(( ${CPUS#*-} + 1 ))-$(( ${CPUS#*-} * 2 + 1 - ${CPUS%-*} )) ;; esac
export TXGEN_CPUS=${TXGEN_CPUS:-} TXGEN_WORKERS=${TXGEN_WORKERS:-8}
PORT=${PORT:-18545}; TPS=${TPS:-50000}; DURATION=${DURATION:-90}; PRESET=${PRESET:-tip20}
READY_TIMEOUT=${READY_TIMEOUT:-1800}
[ -d "$src" ] && [ -n "$bin" ] || { sb_emit load "$impl" "$ds" supported 0 bool; exit 0; }
export TL_DATADIR_V1=${TL_DATADIR_V1:-1}
SB_IMPL_VERSION=$(sb_impl_version "$impl" "$bin")
sb_counts "$SD/$ds"; bloat_mib=$(( ${DUMP_BYTES:-0} / 1048576 ))
mkdir -p "$SD/logs"; log=$SD/logs/load-$impl-$ds-$(date +%s).log; out=$log.d; mkdir -p "$out"
url=http://127.0.0.1:$PORT
[ -z "$(sb_head "$url")" ] || sb_die "load: something already answers on $url"
nd=$(impl_lone_devnet "$ds" "$log")
dd=$SD/dd/load-$impl-$ds
rm -rf "$dd"; cp -a "$src" "$dd"
"$bin" regenesis --chain "$nd/genesis.json" --datadir "$dd" --sync-validator-config-v2 > "$log.regenesis" 2>&1 ||
  sb_die "load: regenesis failed ($log.regenesis)"
"$bin" --version > /dev/null 2>&1 || :
# txgen-tempo without --gas-weighted-mix, for both implementations: the
# pipeline always passes it, and it only reweights a mix from eth_simulateV1
# samples (tempolang's validator RPC has no eth_simulateV1). A one-template
# preset (tip20: tip20_weight=1.0, the rest 0) generates the same stream
# either way; a mixed preset would not, so only one-template presets run here.
# Its generate gets --signing-workers TXGEN_WORKERS (default 8; txgen's own
# default of 2 signs about 1,400 tx/s, under what either node includes), and
# txgen runs on TXGEN_CPUS (default: the cores after CPUS's, off the node's).
cat > "$out/txgen-tempo" << EOF
#!/bin/sh
g=0; for a; do shift; [ "\$a" = --gas-weighted-mix ] || set -- "\$@" "\$a"; [ "\$a" != generate ] || g=1; done
[ \$g = 0 ] || set -- "\$@" --signing-workers ${TXGEN_WORKERS:-8}
exec ${TXGEN_CPUS:+taskset -c $TXGEN_CPUS} "$TXGEN_TEMPO_BIN" "\$@"
EOF
cat > "$out/bench" << EOF
#!/bin/sh
exec ${TXGEN_CPUS:+taskset -c $TXGEN_CPUS} "$TXGEN_BENCH_BIN" "\$@"
EOF
chmod +x "$out/bench"
chmod +x "$out/txgen-tempo"
tnu() { (cd "$SD/src/tempo" && nu -I "$SD/src/tempo" "$SB_ROOT/scripts/storage/txgen.nu" "$@"); }
tnu node-args --tempo-bin "$bin" --genesis "$nd/genesis.json" --datadir "$dd" --log-dir "$out/node" \
  --keys "$nd/127.0.0.1:8000" --http-port "$PORT" > "$out/argv.raw" 2> "$out/argv.removed"
awk 'f; /^ARGV$/ { f = 1 }' "$out/argv.raw" > "$out/argv"; [ -s "$out/argv" ] || sb_die "load: no node argv ($out/argv.raw)"
spec=$(tnu render-spec --preset "$PRESET" --out-dir "$out" | tail -n 1)
set --; while IFS= read -r a || [ -n "$a" ]; do set -- "$@" "$a"; done < "$out/argv"
SB_DIR=$dd sb_start "$log" "$bin" "$@"
# tempolang's validator forks workers that keep its ports: stop every process
# whose argv names the copy
reap() { pkill -f -- "$dd" 2> /dev/null || :; sleep 1; pkill -9 -f -- "$dd" 2> /dev/null || :; }
stopped=0; trap '[ $stopped = 1 ] || sb_stop; reap; rm -rf "$dd"' EXIT
ok=0; end=$(( $(sb_now_ms) + READY_TIMEOUT * 1000 ))
while kill -0 "$SB_PID" 2> /dev/null && [ "$(sb_now_ms)" -lt $end ]; do
  sb_sample > /dev/null
  h=$(sb_head "$url"); [ -z "$h" ] || [ "$h" -lt 1 ] || { ok=1; break; }
  sleep "$SB_TICK"
done
sb_emit load "$impl" "$ds" ok $ok bool
dev=$(sb_dev "$dd")
rsect() { awk -v d="$1" '$3 == d { print $6; exit }' /proc/diskstats; }
for phase in cold warm; do
  [ $ok = 1 ] && kill -0 "$SB_PID" 2> /dev/null || break
  r0=$(rsect "$dev")
  ( while :; do sb_sample > /dev/null 2>&1 || :; sleep 1; done ) & smp=$!
  TXGEN_TEMPO_BIN=$out/txgen-tempo TXGEN_BENCH_BIN=$out/bench tnu pipeline --preset "$PRESET" --preset-path "$spec" \
    --rpc-url "$url" --metrics-url "http://127.0.0.1:$((PORT + 2))/metrics" --report-path "$out/report-$phase.json" \
    --tps "$TPS" --duration "$DURATION" --bloat-mib "$bloat_mib" --phase "$phase" --git-ref "$SB_IMPL_VERSION" \
    > "$out/txgen-$phase.log" 2>&1 || echo "storage: load $impl $ds $phase: txgen exit $? ($out/txgen-$phase.log)" >&2
  kill "$smp" 2> /dev/null || :; wait "$smp" 2> /dev/null || :
  r1=$(rsect "$dev")
  [ -f "$out/report-$phase.json" ] || continue
  python3 -I - "$out/report-$phase.json" $(( (r1 - r0) * 512 )) > "$out/sum-$phase" << 'EOF' && sok=1 || sok=0
import json, sys
bl = sorted(json.load(open(sys.argv[1])).get("blocks") or [], key=lambda b: b.get("timestamp_ms", b.get("timestamp", 0) * 1000))
ts = lambda b: b.get("timestamp_ms", b.get("timestamp", 0) * 1000)
k = bl[5:]
span = (ts(k[-1]) - ts(k[0])) / 1000 if len(k) > 1 else 0
tx = sum(b.get("tx_count", b.get("transactions", 0)) for b in k[1:]); gas = sum(b.get("gas_used", 0) for b in k[1:])
bt = sorted(ts(b) - ts(a) for a, b in zip(k, k[1:]))
q = lambda p: bt[min(len(bt) - 1, int(len(bt) * p))] if bt else ""
f = lambda x: "" if x == "" else x
print("blocks", len(k)); print("txs", tx)
print("tps", round(tx / span, 1) if span else ""); print("mgas_s", round(gas / span / 1e6, 2) if span else "")
print("block_p50_ms", q(0.5)); print("block_p99_ms", q(0.99))
print("read_b_per_tx", round(int(sys.argv[2]) / tx, 1) if tx else "")
EOF
  [ $sok = 1 ] || { echo "storage: load $impl $ds $phase: no summary of $out/report-$phase.json" >&2; continue; }
  while read -r m v; do
    case $m in blocks | txs) u=1 ;; tps) u=tx/s ;; mgas_s) u=Mgas/s ;; *_ms) u=ms ;; *) u=B ;; esac
    sb_emit "load_$phase" "$impl" "$ds" "$m" "$v" "$u"
  done < "$out/sum-$phase"
done
sb_stop; stopped=1; reap
[ $ok = 1 ] || { echo "storage: load $impl $ds not ready (log $log):" >&2; tail -5 "$log" >&2; }
sb_emit load "$impl" "$ds" oom "$SB_OOM" bool
sb_emit load "$impl" "$ds" peak_rss_bytes "$SB_PEAK_RSS" B
sb_emit load "$impl" "$ds" cgroup_peak_bytes "$SB_CG_PEAK" B
sb_emit load "$impl" "$ds" cpu_ms "$SB_CPU_MS" ms
rm -rf "$dd"
