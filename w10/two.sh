#!/bin/bash
export PATH=$HOME/.local/bin:$PATH
for w in mainck10 land2; do (cd ~/w10/$w && for t in net_bstore crypto_ctx86; do GROUP=drivers ONLY=$t BUILD_JOBS=2 bash scripts/test.sh > ~/w10/two-$w-$t.out 2>&1; echo "$w $t rc=$?" >> ~/w10/two.rc; done) & done; wait
echo DONE >> ~/w10/two.rc
