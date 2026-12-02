#!/bin/sh
# b.sh REV OUT: build the pipelined disk3 validator at commit REV (a detached snapshot worktree) into OUT
REV=$(git -C ~/wt/pwe-fix rev-parse --short=9 $1); OUT=$(realpath -m $2)
S=$HOME/wt/pwe-fix-b$REV
[ -d $S ] || git -C ~/wt/pwe-fix worktree add -q --detach $S $REV
cd $S
env -u BIN PIPE_PROPOSE=1 STATE_FILES=disk3 KEEP_SRC=$OUT.all.tl sh scripts/node-devnet/build-validator.sh seed/tlc $OUT > $OUT.build.log 2>&1
rc=$?
tail -3 $OUT.build.log
L=$(grep -o 'error [0-9]* line [0-9]*' $OUT.build.log | tail -1 | awk '{print $4}')
[ -n "$L" ] && sed -n "$((L-3)),$((L+1))p" $OUT.all.tl
cd ~; git -C ~/wt/pwe-fix worktree remove --force $S
exit $rc
