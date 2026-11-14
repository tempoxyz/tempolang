#!/bin/sh
# A Tempo network of tempolang validators only: 5 of a 7-validator localnet
# (tempo v1.18.3 generate-localnet --seed 1, chain 1337, slots on
# 127.0.0.1:8000 + 100 i; genesis.json.gz with its epoch length set to 20)
# run the full-state validator (scripts/node-devnet/build-validator.sh)
# from genesis on loopback, slots 2..6 (slots.txt: slot, ed25519 key, BLS
# share; test keys), node0.txt.gz the genesis-only node input. The two
# missing slots leave exactly a quorum (5 of 7), so the chain finalizes only
# while all five vote and propose, and no tempo node is there to start it.
#  1. from genesis, every validator finalizes block 45 (two DKG reshares
#     among the five, at blocks 20 and 40) with the same digests, and each
#     one proposed blocks and ended epochs 0 and 1.
#  2. slot 6 stopped: finality stalls (4 of 7).
#  3. slot 6 restarted from its journal and the genesis input: it commits
#     the blocks it had from its own block store (JOURNAL.blocks), catches
#     up the rest from its peers and finality resumes; all five agree on
#     every digest, and every F line is whole.
# usage: tests/node/tlnet/run.sh <tlc>   (from the repository root)
# env: BIN (a validator already built from this tree), KEEP (a directory
#      to copy the validators' logs and journals into on failure)
# Exits 1 on any failure.
set -eu
TLC=$1
D=$(pwd)/tests/node/tlnet
OUT=$(mktemp -d)
PIDS=""
trap 'for p in $PIDS; do kill $p 2> /dev/null || :; done; rm -rf "$OUT"' EXIT
V=${BIN:-}
if [ -z "$V" ]; then V=$OUT/val; sh scripts/node-devnet/build-validator.sh "$TLC" "$V"; fi
gzip -dc $D/genesis.json.gz > "$OUT/genesis.json"
gzip -dc $D/node0.txt.gz > "$OUT/node0.txt"
SLOTS="2 3 4 5 6"
while read -r i k s; do echo "$k" > "$OUT/key$i"; echo "$s" > "$OUT/share$i"; done < $D/slots.txt
start() {
  "$V" "8${1}00" "$(cat "$OUT/key$1")" "$OUT/share$1" "$OUT/genesis.json" 1000 "$OUT/j$1" 2000 0 < "$OUT/node0.txt" >> "$OUT/o$1" 2>> "$OUT/e$1" &
  eval "P$1=$!"; PIDS="$PIDS $!"
}
# the highest finalized height of slot $1 (F <view> <digest>[ *] n=<height>;
# a finalization still missing blocks says pending, and n= comes later)
fin() { awk '$1 == "F" { for (i = 4; i <= NF; i++) if ($i ~ /^n=/ && substr($i, 3) + 0 > m) m = substr($i, 3) + 0 } END { print m + 0 }' "$OUT/o$1" 2> /dev/null || echo 0; }
low() { m=; for i in $SLOTS; do f=$(fin $i); [ -z "$m" ] || [ "$f" -lt "$m" ] && m=$f; done; echo "$m"; }
high() { m=0; for i in $SLOTS; do f=$(fin $i); [ "$f" -gt "$m" ] && m=$f; done; echo "$m"; }
# every slot reaches height $1 within $2 seconds: the seconds it took, or fails
reach() { t=0; while [ "$(low)" -lt "$1" ]; do [ $t -lt "$2" ] || return 1; sleep 1; t=$((t + 1)); done; echo $t; }
# heights at which two validators finalized different digests
disagree() { cat "$OUT"/o? | awk '$1 == "F" { n = ""; for (i = 4; i <= NF; i++) if ($i ~ /^n=/) n = substr($i, 3); if (n == "") next; if (n in d && d[n] != $3) { bad++; print "tlnet: height " n ": " d[n] " and " $3 > "/dev/stderr" } d[n] = $3 } END { print bad + 0 }'; }
fail=0
for i in $SLOTS; do start $i; done
if t=$(reach 45 240); then echo "genesis to 45: ok"; echo "  took ${t}s" >&2; else echo "genesis to 45: FAIL (lowest $(low))"; fail=1; fi
bad=$(disagree); [ "$bad" = 0 ] && echo "digests agree: ok" || { echo "digests agree: FAIL ($bad heights)"; fail=1; }
np=0; for i in $SLOTS; do [ "$(grep -c '^P ' "$OUT/o$i")" -gt 0 ] && np=$((np + 1)); done
[ $np = 5 ] && echo "proposers: 5 of 5" || { echo "proposers: FAIL ($np of 5)"; fail=1; }
ne=0; for i in $SLOTS; do grep -q '^EPOCH 0 ' "$OUT/e$i" && grep -q '^EPOCH 1 ' "$OUT/e$i" && ne=$((ne + 1)); done
[ $ne = 5 ] && echo "epochs 0 and 1 ended: 5 of 5" || { echo "epochs 0 and 1 ended: FAIL ($ne of 5)"; fail=1; }
kill $P6; wait $P6 2> /dev/null || :
SLOTS="2 3 4 5"
sleep 8; a=$(high); sleep 20; b=$(high)
[ "$b" -le $((a + 1)) ] && echo "4 of 7 stall: ok" || { echo "4 of 7 stall: FAIL ($a -> $b)"; fail=1; }
start 6; SLOTS="2 3 4 5 6"
if t=$(reach $((b + 10)) 180); then echo "slot 6 back, finality resumed: ok"; echo "  took ${t}s" >&2; else echo "slot 6 back, finality resumed: FAIL (lowest $(low), stalled at $b)"; fail=1; fi
bad=$(disagree); [ "$bad" = 0 ] && echo "digests agree: ok" || { echo "digests agree: FAIL ($bad heights)"; fail=1; }
# the restart resumed from its own block store, not from its peers
sr=$(sed -n 's/^node: from the block store \([0-9]*\) blocks 1\.\..*/\1/p' "$OUT/o6" | tail -n 1)
[ "${sr:-0}" -ge 45 ] && echo "slot 6 restart from its block store: ok" || { echo "slot 6 restart from its block store: FAIL (${sr:-none})"; fail=1; }
# every F line whole: nothing printed while a block commits lands in it
nf=$(cat "$OUT"/o? | grep '^F' | grep -cvE '^F [0-9]+ [0-9a-f]{64}( \*)?( n=[0-9]+| pending| fail=[0-9]+)$' || :)
[ "$nf" = 0 ] && echo "F lines whole: ok" || { echo "F lines whole: FAIL ($nf)"; fail=1; }
echo "tlnet: finalized $(low)..$(high), disagreements $bad" >&2
[ $fail = 0 ] && echo "tlnet: ok" || { echo "tlnet: FAIL"; [ -z "${KEEP:-}" ] || { mkdir -p "$KEEP"; cp "$OUT"/o? "$OUT"/e? "$OUT"/j? "$KEEP"/ 2> /dev/null || :; }; }
exit $fail
