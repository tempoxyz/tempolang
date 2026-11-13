#!/bin/sh
# Follower snapshots (src-tl/node/snap.tl, drivers/node_follow.tl P / U
# lines) over the pinned presto_genesis vector (blocks 0..39), no network.
# usage: tests/node/snap/run.sh <tlc>   (from the repository root)
#  1. blocks 0..20 with "P 0" (a snapshot at EOF: block 20); resume from it
#     ("U") for 21..39; the full run 0..39. Both runs all ok, and the
#     resumed run's end snapshot has the full run's state root.
#  2. A snapshot written every 7 blocks (7, 14 and 20 at EOF).
#  3. Stop: block 30 with a flipped state root byte (replay mode stops on
#     it; it commits nothing) leaves a snapshot of block 29; resuming from
#     it with the real block 30 imports 30..39 all ok.
#  4. Canaries: a flipped byte in an account's balance, its config
#     commitment (zero in this chain: a flip makes one), a slot value and a
#     code byte each make the load fail (snapshot_root=bad, exit 9); a
#     truncated file too.
# Exits 1 on any failure.
set -eu
TLC=$1
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
STATE_FILES=full sh scripts/node-follow/build.sh "$TLC" "$OUT/nf" > /dev/null
gzip -dc tests/node/vectors/presto_genesis.txt.gz > "$OUT/g.txt"
fail=0
ok() { if [ "$1" = 1 ]; then echo "ok   $2"; else echo "FAIL $2"; fail=1; fi; }
# 1: snapshot at 20, resume 21..39, and the full run
{ head -1 "$OUT/g.txt"; echo "Q 100 1"; echo "P 7 $OUT/a.snap"; awk '/^B 21 /{exit} {print}' "$OUT/g.txt"; } | "$OUT/nf" > "$OUT/a.log"
{ head -1 "$OUT/g.txt"; echo "Q 100 1"; echo "P 0 $OUT/b.snap"; echo "U $OUT/a.snap"; awk '/^B 21 /{p=1} p' "$OUT/g.txt"; } | "$OUT/nf" > "$OUT/b.log"
{ head -1 "$OUT/g.txt"; echo "Q 100 1"; echo "P 0 $OUT/f.snap"; tail -n +2 "$OUT/g.txt"; } | "$OUT/nf" > "$OUT/f.log"
grep -v '^summary' "$OUT/a.log" "$OUT/b.log" "$OUT/f.log" | sed "s|$OUT/||" | cut -c1-200
root() { sed -n "s/^snapshot $2 .* root=\(0x[0-9a-f]*\).*/\1/p" "$1"; }
allok() { tail -1 "$1" | awk -v n="$2" '{ for (i = 1; i <= NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] } } END { exit !(v["blocks"] == n && v["all_ok"] == n) }'; }
allok "$OUT/a.log" 21 && ok 1 "blocks 0..20 all ok" || ok 0 "blocks 0..20 all ok"
allok "$OUT/b.log" 19 && ok 1 "resumed 21..39 all ok" || ok 0 "resumed 21..39 all ok"
allok "$OUT/f.log" 40 && ok 1 "full 0..39 all ok" || ok 0 "full 0..39 all ok"
grep -q '^snapshot_load 20 .* snapshot_root=ok' "$OUT/b.log" && ok 1 "snapshot 20 loads, root ok" || ok 0 "snapshot 20 loads, root ok"
RB=$(root "$OUT/b.log" 39); RF=$(root "$OUT/f.log" 39)
[ -n "$RB" ] && [ "$RB" = "$RF" ] && ok 1 "resumed and full end roots equal ($RF)" || ok 0 "resumed and full end roots equal ($RB / $RF)"
# 2: periodic
[ "$(grep -c '^snapshot \(7\|14\|20\) ' "$OUT/a.log")" = 3 ] && ok 1 "snapshots at 7, 14, 20" || ok 0 "snapshots at 7, 14, 20"
# 3: stop snapshot (the inner header is "f90260": parent, ommers hash,
#    beneficiary, then the state root)
awk '/^B 30 /{b=1} b && /^R / { i = index($0, "f90260a0"); p = i + 182; c = substr($0, p, 1); $0 = substr($0, 1, p - 1) ((c == "0") ? "1" : "0") substr($0, p + 1); b = 0 } { print }' "$OUT/g.txt" > "$OUT/gbad.txt"
if { head -1 "$OUT/g.txt"; echo "Q 100 1"; echo "P 1000 $OUT/s.snap"; tail -n +2 "$OUT/gbad.txt"; } | "$OUT/nf" > "$OUT/s.log"; then st=0; else st=$?; fi
[ "$st" = 7 ] && grep -q '^blk 30 .*state=bad' "$OUT/s.log" && grep -q '^snapshot 29 ' "$OUT/s.log" && ok 1 "stop at bad block 30 leaves snapshot 29" || ok 0 "stop at bad block 30 leaves snapshot 29 (exit $st)"
{ head -1 "$OUT/g.txt"; echo "Q 100 1"; echo "U $OUT/s.snap"; awk '/^B 30 /{p=1} p' "$OUT/g.txt"; } | "$OUT/nf" > "$OUT/s2.log" || true
allok "$OUT/s2.log" 10 && ok 1 "resumed from 29: 30..39 all ok" || ok 0 "resumed from 29: 30..39 all ok"
# 4: canaries (offsets: header 1096; first account: balance at +40, config
#    commitment at +104, its first slot's value at +144+32; the trailer is
#    16 bytes, the last code byte padding aside)
flip() {
  cp "$OUT/a.snap" "$OUT/c.snap"
  b=$(od -An -tu1 -j"$1" -N1 "$OUT/c.snap" | tr -d ' ')
  printf "$(printf '\\%03o' $(( (b + 1) % 256 )))" | dd of="$OUT/c.snap" bs=1 seek="$1" conv=notrunc 2> /dev/null
}
canary() {
  if { head -1 "$OUT/g.txt"; echo "U $OUT/c.snap"; awk '/^B 21 /{p=1} p' "$OUT/g.txt"; } | "$OUT/nf" > "$OUT/c.log"; then st=0; else st=$?; fi
  [ "$st" = 9 ] && grep -q 'snapshot_root=bad' "$OUT/c.log" && ok 1 "canary $1: snapshot_root=bad" || ok 0 "canary $1: snapshot_root=bad (exit $st)"
}
flip 1136; canary balance
flip 1200; canary commitment
flip 1272; canary slot
# a code byte: the last code entry ends just before the trailer; find the
# first nonzero byte in the 64 bytes before it
SZ=$(wc -c < "$OUT/a.snap")
o=$(( SZ - 80 )); while [ "$(od -An -tu1 -j$o -N1 "$OUT/a.snap" | tr -d ' ')" = 0 ]; do o=$((o - 1)); done
flip $o; canary code
head -c $(( SZ - 8 )) "$OUT/a.snap" > "$OUT/c.snap"; canary truncated
[ "$fail" = 0 ] && echo "snap: all ok" || { echo "snap: FAILED"; exit 1; }
