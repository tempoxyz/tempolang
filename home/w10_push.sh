#!/bin/bash
cd ~/repos/tl-alloc
git checkout -- tests/node/fetch_live/__pycache__ 2>/dev/null
if ! git pull -q --rebase; then
  python3 ~/w10_g.py
  git add docs/ARCHITECTURE.md docs/scorecard.txt
  GIT_EDITOR=true git rebase --continue >/dev/null || { echo REBASE_FAIL; git status --short | head; exit 1; }
fi
git log --oneline -1
scripts/scorecard.sh --check > ~/w10/sc.out 2>&1 & p1=$!
scripts/meter.sh --check > ~/w10/meter.out 2>&1; m=$?
wait $p1; s=$?
echo sc=$s meter=$m
grep "FAIL" ~/w10/sc.out ~/w10/meter.out | head -5
grep "scorecard: note: trusted" ~/w10/sc.out
mv=$(grep "  trusted_lines .*can move to" ~/w10/meter.out | sed 's/.*can move to \([0-9]*\).*/\1/')
mf=$(grep "  trusted  .*can move to" ~/w10/meter.out | sed 's/.*can move to \([0-9]*\).*/\1/')
[ "$s" = 0 ] && [ "$m" = 0 ] || exit 1
ch=0
if [ -n "$mv" ]; then sed -i "s/^Trusted lines ratchet: trusted_lines <= [0-9]* function lines/Trusted lines ratchet: trusted_lines <= $mv function lines/" docs/ARCHITECTURE.md; ch=1; fi
if [ -n "$mf" ]; then sed -i "s/^Trusted ratchet: trusted <= [0-9]* functions/Trusted ratchet: trusted <= $mf functions/" docs/ARCHITECTURE.md; ch=1; fi
for k in trusted_lines trusted_fns; do v=$(grep "scorecard: note: $k improved" ~/w10/sc.out | sed 's/.*-> \([0-9]*\)).*/\1/'); [ -n "$v" ] && sed -i "s/^max $k [0-9]*$/max $k $v/" docs/scorecard.txt && ch=1; done
git checkout -- tests/node/fetch_live/__pycache__ 2>/dev/null
[ $ch = 1 ] && git add docs/ARCHITECTURE.md docs/scorecard.txt && git commit -q --amend --no-edit
git fetch -q
if [ -n "$(git log --oneline HEAD..origin/main)" ]; then
  echo "moved: $(git diff --name-only HEAD...origin/main | tr '\n' ' ' | cut -c1-400)"
  git rebase -q origin/main || { git rebase --abort; echo CONFLICT_AFTER; exit 2; }
fi
git push origin HEAD:main 2>&1 | tail -2
git log --oneline -1
