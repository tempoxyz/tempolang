#!/bin/sh
# Offline node import checks over the pinned vectors in tests/node/vectors
# (gzip'd fetch.sh / genesis.sh lines; see docs/ARCHITECTURE.md, Node).
# usage: tests/node/run.sh <tlc>        (from the repository root)
# Builds the node drivers with tlc with src-tl/node/sources.sh (the
# CRYPTO_DIR / STORE_DIR / EXEC_DIR / PC_FILES / STATE_FILES / HANDLER_FILES
# seams, defaulting to the in-tree lanes or stubs), runs every driver over
# every vector plus derived negative cases, and compares all summary lines
# with tests/node/expected.txt exactly. UPDATE=1 rewrites expected.txt
# (do that only when a dependency lane changes what is reachable, and review
# the diff). Exits 1 on any difference.
set -eu
TLC=$1
S=src-tl
D=tests/node
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
. "$S/node/sources.sh" > /dev/null
HEAD="$S/rt.tl $S/node/hex.tl"
CODEC="$S/rlp.tl $S/node/rlp.tl $S/node/codec.tl $S/node/tempo.tl $S/node/sig.tl"
V="$S/node/vectors.tl"
SIG="$S/node/sighash.tl $S/node/authhash.tl"
"$TLC" build0 $HEAD $CRYPTO $CODEC $V $SIG $S/drivers/node_replay.tl -o "$OUT/replay" > /dev/null
"$TLC" build0 $HEAD $CRYPTO $CODEC $V $SIG $S/drivers/node_canary.tl -o "$OUT/canary" > /dev/null
"$TLC" build0 $HEAD $CRYPTO $CODEC $V $SIG $S/drivers/node_sighash.tl -o "$OUT/sighash" > /dev/null
"$TLC" build0 $HEAD $CRYPTO $CODEC $V $SIG $S/node/iface.tl $HOOKS $TRIE $S/node/import.tl $S/drivers/node_import.tl -o "$OUT/import" > /dev/null

# One driver over one vector file: its lines except per-tx sighash/feepay
# lines, each prefixed with the case name.
run() { name=$1; drv=$2; file=$3
  "$OUT/$drv" < "$file" > "$OUT/log" || echo "$drv exited $?" >> "$OUT/log"
  grep -vE '^(sighash|feepay|TXG|x|y|wx|wy) ' "$OUT/log" | sed "s|^|$name $drv: |" >> "$OUT/actual"
}
: > "$OUT/actual"
for gz in $D/vectors/*.txt.gz; do
  n=$(basename "$gz" .txt.gz)
  gzip -dc "$gz" > "$OUT/$n.txt"
  for d in import replay canary sighash; do run "$n" "$d" "$OUT/$n.txt"; done
done
# Gap canary: block 20636960 missing; reorder canary: 20636961 before 20636960.
P=$OUT/presto_t4.txt
awk '/^B /{s=($2==20636960)} !s' "$P" > "$OUT/gap.txt"
awk '/^B /{b=$2} b==20636960{print > "'"$OUT"'/x60"; next} b==20636961{print > "'"$OUT"'/x61"; next} b<20636960{print > "'"$OUT"'/pre"; next} {print > "'"$OUT"'/post"}' "$P"
cat "$OUT/pre" "$OUT/x61" "$OUT/x60" "$OUT/post" > "$OUT/reorder.txt"
run gap import "$OUT/gap.txt"
run reorder import "$OUT/reorder.txt"
# Genesis canaries: one alloc storage value changed, the G timestamp changed.
G=$OUT/presto_genesis.txt
awk '/^S /&&!d{$4="00000000000000000000000000000000000000000000000000000000000000ff"; d=1} {print}' "$G" > "$OUT/genesis_alloc.txt"
awk '/^G /{$3=1} {print}' "$G" > "$OUT/genesis_header.txt"
run genesis_alloc import "$OUT/genesis_alloc.txt"
run genesis_header import "$OUT/genesis_header.txt"

# Capacity canary: a block whose tx list has more items than the codec pool
# holds is unavailable (cap_full), neither a crash nor a reject.
awk 'function hx(s,  i,v){v=0; for(i=1;i<=length(s);i++) v=v*16+index("0123456789abcdef",substr(s,i,1))-1; return v}
  /^B /&&!b{print; b=1; next}
  /^R /&&b&&!d{h=substr($2,3); hl=3+hx(substr(h,9,4)); hdr=substr(h,7,2*hl); n=1100000;
    t=sprintf("fa%06x",n); pay=hl+4+n+1;
    printf "R 0x%s%06x%s%s", "fa", pay, hdr, t; for(i=0;i<n;i++) printf "80"; print "c0"; d=1}' "$P" > "$OUT/cap_pool.txt"
run cap_pool import "$OUT/cap_pool.txt"


if [ "${UPDATE:-0}" = 1 ]; then
  cp "$OUT/actual" $D/expected.txt
  echo "updated $D/expected.txt ($(wc -l < $D/expected.txt) lines)"
  exit 0
fi
if diff -u $D/expected.txt "$OUT/actual" > "$OUT/diff"; then
  echo "node vectors: ok ($(wc -l < $D/expected.txt) lines match)"
else
  cat "$OUT/diff"
  echo "node vectors: MISMATCH"
  exit 1
fi
