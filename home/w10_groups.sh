#!/bin/bash
cd ~/repos/tl-alloc
for g in core drivers node store xe disk state_full fee val_full fin_follow; do
  GROUP=$g BUILD_JOBS=3 bash scripts/test.sh > ~/w10/g_$g.out 2>&1
  echo "$g rc=$? $(grep summary ~/w10/g_$g.out)" >> ~/w10/groups.txt
done
echo DONE >> ~/w10/groups.txt
