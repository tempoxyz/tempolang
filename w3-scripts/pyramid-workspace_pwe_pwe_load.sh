#!/bin/bash
# W3 pwe: TL_D3_PWE A/B on one pipelined disk3 bundle (wip/w3-pwsel 1fa0597eb), 150k offered, lone validator
# usage: pwe_load.sh GROUP ROUNDS "arms..." [START_ROUND]
GROUP=${1:-pwe}; ROUNDS=${2:-3}; ARMS=${3:-"d3 pipe pwe pwsele"}; R0=${4:-0}
exec > >(tee -a /home/ubuntu/load-$GROUP.log) 2>&1
. ~/.cargo/env
cd /home/ubuntu/tempolang
export SD=/data/storage CPUS=0-7 MEM_CAP=24G COLD=1
export PATH=$SD/bin:$PATH
export TXGEN_TEMPO_BIN=/data/txgen-target/release/txgen-tempo TXGEN_BENCH_BIN=/data/txgen-target/release/bench
mk() { printf '#!/bin/sh\necho "arm %s: %s" >&2\nexport %s\nexec /data/bundles/tl-pp "$@"\n' "$1" "$2" "$2" > /data/bundles/arm-$1; chmod +x /data/bundles/arm-$1; }
mk d3 "TL_PIPE=0"
mk pipe "TL_PIPE=1 TL_D3_R3=1"
mk pwe "TL_PIPE=1 TL_D3_R3=1 TL_D3_PW=1 TL_D3_PWE=1"
mk pwsele "TL_PIPE=1 TL_D3_R3=1 TL_D3_PW=1 TL_D3_PWSEL=1 TL_D3_PWE=1"
export TL_FRONT_D3=/data/bundles/arm-d3 TL_FRONT_PIPE=/data/bundles/arm-pipe TL_FRONT_PWE=/data/bundles/arm-pwe TL_FRONT_PWSELE=/data/bundles/arm-pwsele
mkdir -p $SD/results /data/runs
set -- $ARMS; n=$#
for r in $(seq $R0 $((ROUNDS-1))); do
  for i in $(seq 0 $((n-1))); do
    k=$(( (i + r) % n + 1 )); a=${!k}
    [ ! -f /data/STOP ] || { echo STOPPED; exit 0; }
    pids=""; for j in $(seq 1 48); do ( while :; do :; done ) & pids="$pids $!"; done
    sleep 4; m=$(awk '/MHz/ { s += $4; n++ } END { printf "%.0f", s / n }' /proc/cpuinfo); kill $pids; wait $pids 2>/dev/null
    tag=$GROUP-r$((r+1))-$a
    echo "PWE round $((r+1))/$ROUNDS arm $a tag $tag loaded_mhz=$m $(date -u +%H:%M:%S)"
    echo "$tag $m" >> /data/runs/mhz.txt
    LOAD_STORE=$SD/results/$tag.store LOAD_CHAIN=$SD/results/$tag.chain XE_CHAIN_RAW=0 LOAD_LOGFILE=$SD/results/$tag.logname \
    TXGEN_CPUS=8-23 TXGEN_PIPES=4 LOAD_ACCOUNTS=1250 TXGEN_SEND_ARGS='--max-pending 0' GROUP=$GROUP ROUNDS=1 DURATION=90 TPS=150000 sh scripts/storage/run.sh bloat10gf load tempolang@$a 2>&1 | grep -E '"metric":"(tps|ok|oom|block_p50_ms)"|failed|not ready|rror' | cut -c1-220
    L=$(cat $SD/results/$tag.logname 2>/dev/null); echo "PWE log $a $L"; cp "$L" /data/runs/$tag.log 2>/dev/null
    grep -a 'disk3 build worker' "$L" | tail -1 | grep -o 'disk3 build worker.*' | cut -c1-300
    grep -a '^PQ ' "$L" | tail -1 | cut -c1-300
  done
done
python3 -I /home/ubuntu/pwe_an.py $GROUP
echo LOAD_DONE $(date -u)
