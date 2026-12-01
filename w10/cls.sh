#!/bin/bash
export PATH=$HOME/.local/bin:$PATH
cd ~/repos/tl-os3-base
for o in devnet fetch_live tests/det; do g=node; [ $o = tests/det ] && g=drivers
  GROUP=$g ONLY=$o BUILD_JOBS=2 bash scripts/test.sh > ~/w10/cls_base_$(echo $o | tr / _).out 2>&1; echo "base $o rc=$?" >> ~/w10/cls.log; done
cd ~/w10/os3fix
for o in aa_decode kc_scope max_height devnet fetch_live; do
  GROUP=node ONLY=$o BUILD_JOBS=2 bash scripts/test.sh > ~/w10/cls_fix_$o.out 2>&1; echo "fix $o rc=$?" >> ~/w10/cls.log; done
echo DONE >> ~/w10/cls.log
