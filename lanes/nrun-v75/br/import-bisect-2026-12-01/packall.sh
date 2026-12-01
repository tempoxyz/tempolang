#!/bin/bash
# packall.sh: pack STATE_FILES=disk3 bundles for commits in order given on stdin, 3 at a time
R=~/repos/tempoxyz/tempolang; O=~/ib/bin; W=~/ib/wt; mkdir -p $O $W ~/ib/logs
one() {
  c=$1; s=$(git -C $R rev-parse --short=9 $c)
  [ -f $O/tl-disk3-$s ] && return 0
  git -C $R worktree add -q --detach $W/$s $s 2>/dev/null || true
  ( cd $W/$s && { time STATE_FILES=disk3 sh scripts/harness/pack.sh $O/tl-disk3-$s.tmp ; } > ~/ib/logs/pack-$s.log 2>&1 && mv $O/tl-disk3-$s.tmp $O/tl-disk3-$s && mv $O/tl-disk3-$s.tmp.syms $O/tl-disk3-$s.syms 2>/dev/null; echo "$(date -u +%T) $s rc=$?" >> ~/ib/pack.done )
  git -C $R worktree remove --force $W/$s
}
export -f one; export R O W
xargs -P 3 -I{} bash -c 'one {}'
echo ALLPACKED >> ~/ib/pack.done
