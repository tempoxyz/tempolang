#!/bin/bash
# the stub onto main: rebase, bootstrap --update, scorecard, meter (fully green), GROUP=xe, then push after W11's TL_D3_R3_PROV=3 commit is on main
set -u
cd ~/repos/tempoxyz/tempolang || exit 1
git checkout -q w13-stub; git checkout -q -- tests/node/fetch_live/__pycache__ 2>/dev/null
w11() { git log --oneline origin/main -40 | grep -i -q 'PROV' ; }
gate() {
  echo "head $(git rev-parse --short HEAD) base $(git rev-parse --short HEAD~1) files: $(git diff --name-only origin/main.. | tr '\n' ' ')"
  sh scripts/bootstrap.sh --update > /tmp/w13p_bs.log 2>&1 || { echo "bootstrap red"; tail -3 /tmp/w13p_bs.log; return 1; }
  sh scripts/scorecard.sh --check > /tmp/w13p_sc.log 2>&1 || { echo "scorecard red"; tail -5 /tmp/w13p_sc.log; return 1; }
  sh scripts/meter.sh --check > /tmp/w13p_m.log 2>&1 || { echo "meter red"; grep FAIL /tmp/w13p_m.log | cut -c1-160; return 1; }
  echo "scorecard, meter green"
  return 0
}
group() {
  pkill -f '/tmp/xe_in\..*/val_xe' 2>/dev/null
  GROUP=xe /bin/bash scripts/test.sh > /tmp/w13p_xe.log 2>&1; local rc=$?
  pkill -f '/tmp/xe_in\..*/val_xe' 2>/dev/null
  echo "xe rc=$rc $(grep summary /tmp/w13p_xe.log)"; grep '^FAIL' /tmp/w13p_xe.log | cut -c1-160
  if [ $rc != 0 ]; then
    # a flaky xe_gen (seen once, passed 2/2 on rerun): rerun just the failures once
    for t in $(grep '^FAIL' /tmp/w13p_xe.log | sed 's/^FAIL \([a-z0-9_/]*\).*/\1/' | sort -u); do
      GROUP=xe ONLY=$t /bin/bash scripts/test.sh 2>&1 | grep -E "^(PASS|FAIL) $t" | head -1
      GROUP=xe ONLY=$t /bin/bash scripts/test.sh 2>&1 | grep -q "^FAIL $t" && { echo "$t still red"; return 1; }
    done
  fi
  return 0
}
git fetch -q origin main && git rebase -q origin/main || exit 1
gate || exit 1
group || exit 1
for i in $(seq 1 60); do
  git fetch -q origin main
  if ! w11; then echo "waiting for W11's PROV commit ($(date -u +%H:%M))"; sleep 60; continue; fi
  if [ "$(git rev-parse origin/main)" != "$(git rev-parse HEAD~1)" ]; then
    OLD=$(git rev-parse HEAD~1)
    git rebase -q origin/main || exit 1
    gate || exit 1
    if git diff --name-only $OLD HEAD~1 | grep -q -E '^(src-tl/(xe|node|store)/|seed/|scripts/node-devnet/)'; then group || exit 1; fi
  fi
  git fetch -q origin main
  if [ "$(git rev-parse origin/main)" = "$(git rev-parse HEAD~1)" ]; then
    H=$(git rev-parse HEAD); git push -q origin HEAD:main 2>&1 | tail -2; git fetch -q origin main
    if git merge-base --is-ancestor $H origin/main; then echo "LANDED $H"; exit 0; fi
  fi
done
echo gave up; exit 1
