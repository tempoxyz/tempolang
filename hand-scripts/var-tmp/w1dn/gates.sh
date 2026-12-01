#!/bin/sh
cd ~/wt/w1dn
export TMPDIR=/var/tmp/w1dn
G=/var/tmp/w1dn/gates; mkdir -p $G
run() { n=$1; shift; s=$(date +%s); if "$@" > $G/$n.log 2>&1; then r=ok; else r="FAIL($?)"; fi; echo "$n $r $(( $(date +%s) - s ))s" >> $G/summary; }
: > $G/summary
run bootstrap sh scripts/bootstrap.sh
run scorecard sh scripts/scorecard.sh --check
run meter sh scripts/meter.sh --check
run lint sh scripts/lint-tree.sh
run guards sh tests/harness/guards.sh
run node env GROUP=node bash scripts/test.sh
echo done >> $G/summary
