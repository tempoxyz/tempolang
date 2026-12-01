#!/bin/bash
# r2go.sh (box R2): after the base is in place and check-base --root passed (/home/ubuntu/BASEOK):
# each chain in /home/ubuntu/in/TAG (READY) replayed by xe_box.sh rverify, RR_INCR=1, the rr_patch binary,
# at most MAXP at once.
export SD=/data/storage DS=bloat75gf
RRP=$SD/bin/tempo-1.19.0-rrp
L=/home/ubuntu/rrgo.log
until [ -f /home/ubuntu/BASEOK ]; do sleep 5; done
cd /home/ubuntu/tempolang
mkdir -p $SD/results $SD/$DS/node-devnet
started=" "
while :; do
  for tag in ${ORDER:-d1-n1 x1-n1 d1-n0 x1-n0}; do
    d=/home/ubuntu/in/$tag; [ -f $d/READY ] || continue
    case "$started" in *" $tag "*) continue ;; esac
    [ "$(pgrep -fc 'xe_box.sh rverify')" -lt ${MAXP:-3} ] || continue
    started="$started$tag "
    if [ ! -f $SD/$DS/node-devnet/genesis.json ]; then cp $d/genesis.json $SD/$DS/node-devnet/genesis.json; fi
    cmp -s $d/genesis.json $SD/$DS/node-devnet/genesis.json || echo "$(date -u +%T) $tag GENESIS DIFFERS" >> $L
    ln -sf $d/$tag.store $SD/results/$tag.store
    read -r n h < $d/final.txt
    echo "$(date -u +%T) $tag rverify n=$n h=$h" >> $L
    ( VERIFY_RETH=$RRP RR_INCR=1 bash scripts/engine/xe_box.sh rverify $tag $n $h > /home/ubuntu/rv-$tag.out 2>&1; echo "$(date -u +%T) $tag rc=$? $(tail -1 /home/ubuntu/rv-$tag.out | cut -c1-300)" >> $L ) &
    sleep 2
  done
  [ -f /home/ubuntu/RRSTOP ] && break
  sleep 10
done
wait
