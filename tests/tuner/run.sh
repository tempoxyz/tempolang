#!/bin/sh
# The tuner harness driver (src-tl/drivers/tuner_harness.tl, docs/FUZZ.md)
# over pinned requests: each tests/tuner/vectors/NAME.req.gz must print
# NAME.out exactly. The requests are the line requests tuner's shim wrote
# for tuner's generated seeds (state, blockchain and transaction mode at
# T12) on the dev genesis; when they were pinned tempo's own harness gave
# the same error class, receipts (status, gas, cumulative gas, logs) and
# state root for each, so a change here is a divergence from tempo unless
# tempo changed too. Then canaries that must bite: a block with one byte
# more (P decode), a pre-state balance changed (the G and W roots move), a
# transaction with its signature cut (T decode).
# usage: tests/tuner/run.sh <tlc>   (from the repository root; TH_BIN=<built
# driver> skips the build)
set -eu
TLC=$1
D=tests/tuner/vectors
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
B=${TH_BIN:-}
if [ -z "$B" ]; then
  B=$OUT/th
  sh scripts/tuner/build.sh "$TLC" "$B" > /dev/null
fi
bad=0; n=0
for req in $D/*.req.gz; do
  name=$(basename "$req" .req.gz)
  gzip -dc "$req" | "$B" > "$OUT/$name.out" || { echo "$name: exit $?"; bad=1; continue; }
  if cmp -s "$OUT/$name.out" "$D/$name.out"; then n=$((n + 1)); else echo "$name: differs"; diff "$D/$name.out" "$OUT/$name.out" | head -n 6; bad=1; fi
done
# canary 1: one byte past the block
gzip -dc $D/state_transfer.req.gz | sed '/^R /s/$/00/' | "$B" > "$OUT/c1" || true
grep -qx 'P 0 decode' "$OUT/c1" && n=$((n + 1)) || { echo "canary decode: not caught: $(head -n 2 "$OUT/c1" | tr '\n' ' ')"; bad=1; }
# canary 2: the first account's balance changed
gzip -dc $D/state_transfer.req.gz | awk '/^A / && !d {$3 = "00000000000000000000000000000000000000000000000000000000000000ff"; d = 1} {print}' | "$B" > "$OUT/c2" || true
if [ "$(grep '^G ' "$OUT/c2")" != "$(grep '^G ' $D/state_transfer.out)" ] && [ "$(grep '^W ' "$OUT/c2")" != "$(grep '^W ' $D/state_transfer.out)" ]; then n=$((n + 1)); else echo "canary root: not caught"; bad=1; fi
# canary 3: a transaction cut short
gzip -dc $D/tx_tempo.req.gz | sed 's/..$//' | "$B" > "$OUT/c3" || true
grep -qx 'T decode' "$OUT/c3" && n=$((n + 1)) || { echo "canary tx: not caught: $(head -n 1 "$OUT/c3")"; bad=1; }
echo "tuner: $n checks"
exit $bad
