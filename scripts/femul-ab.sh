#!/bin/sh
# A/B the fe_mul bench: scripts/femul-ab.sh OLD_TLC NEW_TLC [reps]
set -eu
cd "$(dirname "$0")/.."
t=$(mktemp -d)
for c in old new; do
  if [ $c = old ]; then tlc=$1; else tlc=$2; fi
  for f in src-tl/rt.tl src-tl/bench-backend3/secp256k1.tl src-tl/bench-backend3/femul.tl; do cat "$f"; printf '\n\034'; done | "$tlc" build0 > "$t/$c"
  chmod +x "$t/$c"
done
n=${3:-3}
i=0
while [ $i -lt $n ]; do
  for c in old new; do printf '%s ' $c; taskset -c 47 "$t/$c" 2>/dev/null || "$t/$c"; done
  i=$((i+1))
done

