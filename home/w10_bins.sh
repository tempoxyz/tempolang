#!/bin/bash
# usage: w10_bins.sh <repo dir> <out dir>
R=$1; O=$2; mkdir -p $O; cd $R
modes="validator: validator_pipe:PIPE_PROPOSE=1 validator_xe:STATE_FILES=xe validator_disk3:STATE_FILES=disk3 validator_disk3_xe:STATE_FILES=disk3,D3_XE=1 validator_disk3_pipe:STATE_FILES=disk3,D3_XE=1,PIPE_PROPOSE=1 validator_xe_d3:STATE_FILES=xe,XE_COLD=disk3"
for m in $modes; do
  name=$(echo "$m" | cut -d: -f1); envs=$(echo "$m" | cut -d: -f2)
  ( [ -n "$envs" ] && export $(echo $envs | tr ',' ' '); sh scripts/node-devnet/build-validator.sh seed/tlc $O/$name > $O/$name.log 2>&1; echo "$name $?" ) &
done
( sh scripts/node-follow/build.sh $R/tests/store/tlc $O/follower > $O/follower.log 2>&1; echo "follower $?" ) &
wait
