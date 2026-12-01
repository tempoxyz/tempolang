#!/bin/bash
# usage: drv.sh TREE OUT : builds the store test drivers' build0 lines
T0=$1; O=$2; mkdir -p $O; cd $T0
TLC=tests/store/tlc
for f in tests/store/v2_dst.sh tests/store/v2g.sh tests/store/v2_kill.sh tests/store/v2_ring.sh tests/store/v2_root.sh tests/store/v2_dx.sh tests/store/v3_pf.sh tests/store/v3_r3p.sh; do
  b=$(basename $f .sh)
  S=src-tl/store
  eval "$(grep -E '^(S|L)=' $f)"
  i=0
  grep -E '^"\$TLC" build0' $f | while read -r line; do
    i=$((i+1))
    n="$b"_"$i"
    cmd=$(echo "$line" | sed -E 's/ -o "\$T\/[^"]*"/ -o "$O\/'"$n"'"/; s/ >\/dev\/null.*$//')
    eval "$cmd" > "$O/$n.log" 2>&1 || echo "FAIL $n: $(grep -m1 'error' "$O/$n.log")"
  done
done
ls $O | grep -v log | wc -l

