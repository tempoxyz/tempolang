#!/bin/bash
export PATH=$HOME/.local/bin:$PATH
cd ~/w10/land2
d=~/w10/land11; mkdir -p $d
h=$(git rev-parse --short=10 HEAD); echo $h > $d/head
sh scripts/bootstrap.sh > $d/boot.out 2>&1; echo "boot=$?" >> $d/rc
scripts/scorecard.sh --check > $d/sc.out 2>&1; echo "sc=$?" >> $d/rc
scripts/meter.sh --check > $d/me.out 2>&1; echo "me=$?" >> $d/rc
for g in drivers node disk store; do GROUP=$g BUILD_JOBS=3 bash scripts/test.sh > $d/$g.out 2>&1; echo "$g=$?" >> $d/rc; done
echo DONE >> $d/rc
