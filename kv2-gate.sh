cd ~/kv2-push || exit 1
sh scripts/meter.sh --check > ~/kv2-meter4.out 2>&1; rc=$?; echo METER_RC=$rc
[ $rc = 0 ] || exit 1
git fetch -q; n=$(git log --oneline HEAD..origin/main | wc -l); echo behind=$n
[ $n = 0 ] || exit 2
git push origin HEAD:main 2>&1 | tail -2; git fetch -q
git merge-base --is-ancestor HEAD origin/main && echo ON_MAIN $(git rev-parse HEAD)
