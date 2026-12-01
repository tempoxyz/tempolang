#!/usr/bin/env bash
cd ~/wt6
pkill -f '/tmp/xe_in\.' 2>/dev/null
O=/tmp/g21; rm -rf $O; mkdir -p $O
echo HEAD=$(git rev-parse --short HEAD)
git worktree remove --force ~/wt8 2>/dev/null; git worktree add -q ~/wt8 ae0524e7
for m in "STATE_FILES=disk3" "STATE_FILES=disk3 D3_XE=1" "STATE_FILES=xe XE_COLD=disk3" "STATE_FILES=full" "STATE_FILES=xe"; do
  n=$(echo $m | tr ' =' '__')
  (cd ~/wt8 && env -u STATE_FILES $m sh scripts/node-devnet/build-validator.sh $PWD/seed/tlc $O/base_$n > /dev/null 2>&1)
  env -u STATE_FILES $m sh scripts/node-devnet/build-validator.sh $PWD/seed/tlc $O/new_$n > $O/new_$n.log 2>&1 || echo "BUILD_FAIL $m"
  cmp -s $O/base_$n $O/new_$n && echo "SAME $m" || echo "DIFF $m"
done
git worktree remove --force ~/wt8
/bin/bash scripts/scorecard.sh --check 2>&1 | tail -1; echo SC=${PIPESTATUS[0]}
/bin/bash scripts/bootstrap.sh 2>&1 | tail -1; echo BOOT=${PIPESTATUS[0]}
PREFLIGHT=0 ONLY=state_full /bin/bash scripts/test.sh > $O/sf.out 2>&1; echo SF=$?; grep -E '^FAIL|summary' $O/sf.out | cut -c1-150
PREFLIGHT=0 GROUP=disk ONLY=state_disk /bin/bash scripts/test.sh > $O/sd.out 2>&1; echo SD=$?; grep -E '^(PASS|FAIL)|summary' $O/sd.out | cut -c1-150
/bin/bash scripts/meter.sh --check > $O/meter.out 2>&1; echo METER=$?; grep -E 'FAIL|meter: ok|implicit_state' $O/meter.out | tail -4
pkill -f '/tmp/xe_in\.' 2>/dev/null
echo DONE
