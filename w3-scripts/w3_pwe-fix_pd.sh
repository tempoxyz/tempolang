#!/bin/sh
# pd.sh BIN NAME "VAL_ENV" [extra env...]: pipe_devnet lone on ~/w3/pwe-fix/bin/BIN at big blocks, kept in ~/w3/pwe-fix/pd/BIN-NAME
b=$1; n=$2; e=$3; shift 3
D=$HOME/w3/pwe-fix/pd/$b-$n
rm -rf $D; mkdir -p $D
cd ~/wt/pwe-fix
env -u BIN "$@" KEEP=1 W=$D VAL=$HOME/w3/pwe-fix/bin/$b VAL_STATE=disk3 VAL_ENV="$e" SPEC= STEPS="${STEPS:-1}" PER=${PER:-600} EXP=${EXP:-1000} CHUNK=${CHUNK:-24000} VAL_K=${VAL_K:-450} GAS_LIMIT=${GAS_LIMIT:-3000000000} TIMEOUT=900 bash tests/node/pipe_devnet/run.sh > $D.log 2>&1
echo "rc=$?" >> $D.log
# keep the logs, drop the bulk
rm -rf $D/dd-* $D/master-* $D/*.mp $D/tx.proto $D/*.br $D/dump*.bin $D/*.exp
