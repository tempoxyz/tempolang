#!/bin/sh
# The full-state validator (scripts/node-devnet/build-validator.sh: drivers/sx_validator.tl
# over node/val_glue.tl, node/voter.tl and node/propose.tl) offline.
# usage: tests/node/val_full/run.sh <tlc>   (from the repository root; tlc:
#        a stdin build0 like seed/tlc, or tests/crypto/tlc.sh's TL0C)
# Pinned: blocks 0..200 of a 7-validator devnet (localnet, chain 1337,
# epoch 302400; scripts/node-devnet/val-input.sh output), its genesis.json,
# and validator 4's devnet ed25519 key and BLS share (test keys).
#  1. usage exit (2) without arguments.
#  2. the node input (genesis alloc as full state, then blocks 1..200
#     executed and committed over it) with SECONDS=0 on an unregistered
#     port: must print "node: caught up to 200 <block 200's hash>"
#     (every block's state root matched).
#  3. a key that is no genesis player: with share "-" it catches up and
#     prints "sx_validator: no share; following from epoch 0"; with a
#     share file it fails 4.
#  4. canaries: one genesis alloc storage value changed must stop the
#     catch-up at block 1; no block 0 must exit 1 (fail 60).
#  5. the voter hook driver (drivers/node_voter.tl, same hooks) over the same
#     blocks: every block valid, and node_propose builds the empty blocks
#     byte for byte (propose_match=150); every fourth block is only held,
#     never verified, and the next one is proposed on it (node_propose
#     verifies the held parent first: propose_held_match=50).
#  6. the snapshot the node writes as it stops (node_stop, JOURNAL.snap):
#     the node input cut at block 150, then the full-state follower
#     (drivers/node_follow.tl) loads it (root ok) and imports 151..200 all
#     ok; epoch 0's identity (from the genesis outcome) is in it.
# Exits 1 on any failure.
set -eu
TLC=$1
D=tests/node/val_full
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
fail=0
sh scripts/node-devnet/build-validator.sh "$TLC" "$OUT/val"
set +e
"$OUT/val" > "$OUT/o" 2>&1; c=$?
set -e
if [ $c = 2 ] && grep -q '^usage: sx_validator' "$OUT/o"; then echo "usage: ok"; else echo "usage: FAIL (exit $c)"; fail=1; fi
gzip -dc $D/devnet200.txt.gz > "$OUT/in.txt"
gzip -dc $D/genesis.json.gz > "$OUT/genesis.json"
PORT=$((20000 + $$ % 20000))
run() { "$OUT/val" $PORT "$(cat $D/signing.key.hex)" $D/signing.share "$OUT/genesis.json" 0 < "$1" > "$OUT/o" 2> "$OUT/e" || true; }
run "$OUT/in.txt"
H=$(awk '$1 == "B" && $2 == 200 {print substr($3, 3)}' "$OUT/in.txt")
grep '^node:' "$OUT/o"
if grep -q "^node: caught up to 200 $H\$" "$OUT/o"; then echo "catch-up: ok"; else echo "catch-up: FAIL"; fail=1; fi
# a key that is no genesis player: without a share ("-") it catches up and
# follows as an observer (it joins through a reshare); with one it fails 4
NK=1111111111111111111111111111111111111111111111111111111111111111
"$OUT/val" $PORT $NK - "$OUT/genesis.json" 0 < "$OUT/in.txt" > "$OUT/o" 2> "$OUT/e" || true
if grep -q '^sx_validator: no share; following from epoch 0$' "$OUT/e" && grep -q "^node: caught up to 200 $H\$" "$OUT/o"; then echo "observer: ok"; else echo "observer: FAIL"; fail=1; fi
"$OUT/val" $PORT $NK $D/signing.share "$OUT/genesis.json" 0 < "$OUT/in.txt" > "$OUT/o" 2> "$OUT/e" || true
if grep -q 'sx_validator: fail 4$' "$OUT/e"; then echo "share of a non-player: caught"; else echo "share of a non-player: NOT caught"; fail=1; fi
awk '/^S /&&!d{$4="00000000000000000000000000000000000000000000000000000000000000ff"; d=1} {print}' "$OUT/in.txt" > "$OUT/alloc.txt"
run "$OUT/alloc.txt"
if grep -q '^node: catch-up failed at 1 ' "$OUT/o" && grep -q '^node: caught up to 0 ' "$OUT/o"; then echo "canary alloc: caught"; else echo "canary alloc: NOT caught"; fail=1; fi
grep -v '^R' "$OUT/in.txt" | head -3 > "$OUT/nogen.txt"
run "$OUT/nogen.txt"
if grep -q 'sx_validator: fail 60' "$OUT/e"; then echo "canary no genesis: caught"; else echo "canary no genesis: NOT caught"; fail=1; fi
STATE_FILES=full TL0C=${TL0C:-$TLC} sh scripts/node-witness/build-voter.sh tests/crypto/tlc.sh "$OUT/voter" > /dev/null
"$OUT/voter" < "$OUT/in.txt" | grep '^voter ' | tee "$OUT/v"
grep -q ' valid=350 invalid=150 pending=200 final=200 finfail=0 .* propose_match=150 propose_held=50 propose_held_match=50' "$OUT/v" || { echo "voter: FAIL"; fail=1; }
# 6: the snapshot after SECONDS (exit 3 on removal writes the same one)
awk '/^B 151 /{exit} {print}' "$OUT/in.txt" > "$OUT/in150.txt"
"$OUT/val" $PORT "$(cat $D/signing.key.hex)" $D/signing.share "$OUT/genesis.json" 0 "$OUT/j" < "$OUT/in150.txt" > "$OUT/o" 2> "$OUT/e" || true
grep '^snapshot ' "$OUT/o" || :
STATE_FILES=full TL0C=${TL0C:-$TLC} sh scripts/node-follow/build.sh tests/crypto/tlc.sh "$OUT/nf" > /dev/null
{ echo "C 1337"; echo "E 302400"; echo "U $OUT/j.snap"; awk '/^B 151 /{p=1} p' "$OUT/in.txt"; } | "$OUT/nf" > "$OUT/f" 2>&1 || true
grep '^snapshot_load' "$OUT/f" || :
if grep -q '^snapshot_load 150 .* snapshot_root=ok' "$OUT/f" && grep -q '^summary blocks=50 first=151 last=200 .* all_ok=50 ' "$OUT/f" &&
   [ "$(od -An -tu8 -j136 -N8 "$OUT/j.snap" | tr -d ' ')" = 1 ]; then echo "snapshot handoff: ok"; else echo "snapshot handoff: FAIL"; fail=1; fi
if [ $fail = 0 ]; then echo "val_full: ok"; else echo "val_full: FAIL"; exit 1; fi
