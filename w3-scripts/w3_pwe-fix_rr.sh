#!/bin/sh
# rr.sh SUM BIN:NAME:ENV ... : pipe_devnet arms (pd.sh) under the heavy lock, one line each into SUM
S=$1; shift
cd ~/w3/pwe-fix
for a in "$@"; do
  b=${a%%:*}; r=${a#*:}; n=${r%%:*}; e=${r#*:}
  flock ~/w3/heavy.lock sh pd.sh $b $n "$e"; echo "$b-$n $(tail -1 pd/$b-$n.log) $(date -u +%T)" >> $S
done
echo RRDONE >> $S
