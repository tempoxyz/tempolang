#!/bin/bash
# resumable gate queue: gate.sh <repo> <step>... ; each step's result kept per HEAD sha
repo=$1; shift
cd "$repo" || exit 1
sha=$(git rev-parse --short=10 HEAD)
d=~/w10/gates/$sha; mkdir -p "$d"
echo "$repo $sha" > "$d/repo"
for s in "$@"; do
  [ -f "$d/$s.rc" ] && [ "$(cat "$d/$s.rc")" = 0 ] && continue
  case $s in
    scorecard) scripts/scorecard.sh --check > "$d/$s.out" 2>&1 ;;
    meter) scripts/meter.sh --check > "$d/$s.out" 2>&1 ;;
    *) GROUP=$s BUILD_JOBS=3 bash scripts/test.sh > "$d/$s.out" 2>&1 ;;
  esac
  echo $? > "$d/$s.rc"
  echo "$(date -u +%H:%MZ) $sha $s rc=$(cat "$d/$s.rc") $(grep -h '^summary' "$d/$s.out" | tail -1)" >> ~/w10/gates/log
done
echo "$(date -u +%H:%MZ) $sha DONE" >> ~/w10/gates/log
