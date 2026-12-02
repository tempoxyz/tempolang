#!/bin/sh
# bs.sh REV OUT: build the pipelined disk3 validator at REV with its symbol file (OUT.syms)
REV=$(git -C ~/wt/pwe-land rev-parse --short=9 $1); OUT=$(realpath -m $2)
S=$HOME/wt/prof-b$REV
[ -d $S ] || git -C ~/wt/pwe-land worktree add -q --detach $S $REV
cd $S
env -u BIN TL_SYMS=1 PIPE_PROPOSE=1 STATE_FILES=disk3 sh scripts/node-devnet/build-validator.sh seed/tlc $OUT > $OUT.build.log 2>&1
rc=$?; tail -3 $OUT.build.log; ls -la $OUT $OUT.syms
cd ~; git -C ~/wt/pwe-land worktree remove --force $S
exit $rc

