#!/bin/bash
# ab.sh OUTDIR ROUNDS "name=VAL|env;...": pipe_devnet step 1, a lone disk3 validator (TL_SPEC_LONE=1 TL_D3_PW=1), arms rotated
O=$1; ROUNDS=${2:-1}; ARMS=$3
mkdir -p $O
cd ~/wt/pwchf
IFS=';' read -ra A <<< "$ARMS"
n=${#A[@]}
for r in $(seq 0 $((ROUNDS-1))); do
  for i in $(seq 0 $((n-1))); do
    k=$(( (i + r) % n )); spec=${A[$k]}; name=${spec%%=*}; rest=${spec#*=}; val=${rest%%|*}; e=${rest#*|}
    W=$O/w_${name}_r$r; rm -rf $W
    env -u BIN VAL=$val VAL_STATE=disk3 VAL_ENV="TL_SPEC_LONE=1 TL_D3_PW=1 $e" SPEC= STEPS=1 PER=${PER:-300} EXP=${EXP:-1000} CHUNK=${CHUNK:-12000} GAS_LIMIT=${GAS_LIMIT:-3000000000} TIMEOUT=600 KEEP=1 W=$W LOCK=- bash tests/node/pipe_devnet/run.sh > $O/${name}_r$r.log 2>&1
    echo "$name r$r rc=$? $(date -u +%T)" >> $O/summary
    python3 -I ~/w3/pwchfast/pws.py $name $W >> $O/summary
    rm -rf $W/dd-lone $W/master-* $W/*.mp $W/tx.proto $W/*.br $W/dump*.bin $W/*.exp
  done
done
echo DONE >> $O/summary
