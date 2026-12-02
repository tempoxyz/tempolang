#!/bin/bash
# build arms under the heavy lock: $1 = name, $2 = commit
set -u
O=~/w3/pwchfast; cd ~/wt/pwchf
n=$1; c=$2
rm -rf $O/src-$n; git worktree add -f --detach $O/src-$n $c > /dev/null 2>&1 || exit 9
cd $O/src-$n
env -u BIN STATE_FILES=disk3 sh scripts/node-devnet/build-validator.sh seed/tlc $O/val-$n > $O/build-$n.log 2>&1
echo "build $n $c rc=$? $(date -u +%T)" >> $O/phase.log
cd ~/wt/pwchf; git worktree remove --force $O/src-$n
