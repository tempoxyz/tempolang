#!/bin/sh
# tempo regenesis (bin/tempo/src/regenesis.rs) on tempolang's two datadirs
# against Rust tempo 1.19.0. Fixture: the val_full localnet genesis (G1,
# chain 1337) initialized plain and with a 3,000-entry state-bloat dump
# (tests/node/bloat/dump.py nototal), then regenesis to G3 with
# --sync-validator-config-v2, G3 being G1 with ValidatorConfigV2's storage
# changed (a slot dropped, one added) and one account added: G3's alloc is
# not the datadir's, as when load.sh regenesises a localnet dataset to its
# devnet genesis. Rust writes G3's own header (block 0's hash is the hash
# tempo init --chain G3 writes; its state root G3's alloc-only root) over
# the datadir's state with the synced account replaced (a state root
# Rust logs as synced_state_root and only warns differs).
# Checked, for v0 (the in-memory node's datadir: node input of the state
# alloc and its N line, scripts/harness/tl-datadir) and v2 (disk3's
# datadir, the datadir tool's store), plain and with the dump:
#  - block 0's header root is Rust's (v0: the N line; v2: G3's lines);
#  - the state root is Rust's (v0: the alloc, or the validator's state
#    files root; v2: the store's root, and the disk3 validator's);
#  - the full (v0) and the disk3 (v2) validator anchor Rust's block 0 hash;
#  - a chain built on that block 0 (scripts/node-build/bench.sh over the v0
#    node input) is checked by the full validator, from its R line and
#    from the E line the node input synthesizes block 0 from: block 1's
#    parent root is G3's alloc root, its state the datadir's (the alias,
#    node/state_full.tl prestate_header_root);
#  - canary: the v0 node input without its N line anchors another block 0
#    (the node input before the N line) and so cannot import block 1.
# The Rust numbers below are tempo-reth 1.19.0's on this fixture: init (or
# init-from-binary-dump) --chain G1, regenesis --chain G3
# --sync-validator-config-v2 (its "Regenesis complete" new_genesis_hash and
# synced_state_root, and the WARN's genesis_state_root). TEMPO_RETH=<tempo
# 1.19.0 binary> derives them again and checks them too.
# usage: tests/node/regenesis/run.sh <tlc>   (from the repository root;
# $TL0C the build0 compiler, default seed/tlc)
set -eu
TLC=$1
TL0C=${TL0C:-seed/tlc}
export TL0C
W=$(mktemp -d); [ -z "${KEEP:-}" ] || echo "work: $W"
PIDS=""
trap 'for p in $PIDS; do kill $p 2> /dev/null || :; done; [ -n "${KEEP:-}" ] || rm -rf "$W"' EXIT
HASH0=0x499e33bdbc4e4b7593d09319968bc7bdbebc765bb1c7e1e00f8b1280f641c861
HROOT=0x22654469d1bdffbe4c6bb52f96b221c134a2672578ac841c188755cac2eda274
SPLAIN=0xd93d6f20275b56e79ddf7d79e7063191345dad8034c930815f9aedde88086c73
SDUMP=0xf8601447062196ba8db0281242a4b25eb84f3f4deaca207bbb45db9e318a7951
G1HASH=0x9ca7eec25492d7008cd441aa27ee8f760d7cea6dea03557e5117e3b2cf1fdd8b
VC=0xcccccccc00000000000000000000000000000001
fail=0
ok() { echo "$1: ok"; }
bad() { echo "$1: FAIL${2:+ ($2)}"; fail=1; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got $2, want $3"; fi; }

gzip -dc tests/node/val_full/genesis.json.gz > "$W/G1.json"
jq --arg v $VC '.alloc[$v].storage |= (del(.["0x15524a53e65f99fc1d1f35e9fa52f51ca5a287e3b60648ff80117cdee3a13267"])
    + {"0x00000000000000000000000000000000000000000000000000000000000abc01": "0x0000000000000000000000000000000000000000000000000000000000000001"})
  | .alloc["0x00000000000000000000000000000000000abcde"] = {balance: "0x1234"}' "$W/G1.json" > "$W/G3.json"
python3 -I tests/node/bloat/dump.py "$W/d.bin" 3000 nototal
sh scripts/harness/build-datadir.sh "$W/dt" > /dev/null
TL_DATADIR_TOOL=$W/dt; export TL_DATADIR_TOOL
sh scripts/node-devnet/build-validator.sh "$TL0C" "$W/vf" > /dev/null
STATE_FILES=disk3 sh scripts/node-devnet/build-validator.sh "$TL0C" "$W/v3" > /dev/null

# Rust itself, when given
if [ -n "${TEMPO_RETH:-}" ]; then
  rust() { # rust <datadir> <init args...>: regenesis's log, colours off
    d=$1; shift
    "$TEMPO_RETH" "$@" --chain "$W/G1.json" --datadir "$d" > "$d.init" 2>&1
    "$TEMPO_RETH" regenesis --chain "$W/G3.json" --datadir "$d" --sync-validator-config-v2 2>&1 | sed 's/\x1b\[[0-9;]*m//g'
  }
  kv() { sed -n "s/.* $1=\"*\(0x[0-9a-f]*\).*/\1/p" | head -n 1; }
  lp=$(rust "$W/rp" init); ld=$(rust "$W/rd" init-from-binary-dump "$W/d.bin")
  eq "rust: block 0 hash" "$(echo "$lp" | grep 'Regenesis complete' | kv new_genesis_hash)" $HASH0
  eq "rust: old block 0 hash" "$(echo "$lp" | grep 'Regenesis complete' | kv old_genesis_hash)" $G1HASH
  eq "rust: header root" "$(echo "$lp" | grep 'WARN' | kv genesis_state_root)" $HROOT
  eq "rust: state root" "$(echo "$lp" | grep 'Regenesis complete' | kv synced_state_root)" $SPLAIN
  eq "rust: state root, dump" "$(echo "$ld" | grep 'Regenesis complete' | kv synced_state_root)" $SDUMP
fi

TD=scripts/harness/tl-datadir
for v in 0 1; do
  for m in plain dump; do
    d=$W/t$v$m
    if [ $m = dump ]; then TL_DATADIR_V2=$v $TD init-from-binary-dump --chain "$W/G1.json" --datadir "$d" "$W/d.bin" > /dev/null
    else TL_DATADIR_V2=$v $TD init --chain "$W/G1.json" --datadir "$d" > /dev/null; fi
    TL_DATADIR_V2=$v $TD regenesis --chain "$W/G3.json" --datadir "$d" --sync-validator-config-v2 > /dev/null 2>&1
    $TD node-input --datadir "$d" > "$d.in"
  done
done
s=$SPLAIN
for m in plain dump; do
  [ $m = plain ] || s=$SDUMP
  eq "v0 $m: header root (N line)" "$(awk '$1 == "N" { print $2 }' "$W/t0$m.in")" $HROOT
  eq "v2 $m: header root" "$(grep -E '^[CVGEAS] ' "$W/t1$m.in" | "$W/dt" alloc-root)" $HROOT
  eq "v2 $m: state root" "$("$W/dt" meta "$W/t1$m/tempolang/state.v2" | tr ' ' '\n' | sed -n 's/^root=//p')" $s
done
eq "v0 plain: state root" "$(grep -E '^[CVGEAS] ' "$W/t0plain.in" | "$W/dt" alloc-root)" $SPLAIN

# the validators: block 0 and the state they start from (each killed once
# it has caught up)
NK=1111111111111111111111111111111111111111111111111111111111111111
PORT=$((21000 + $$ % 20000))
# (a port another process holds stops it at once, fail 8: the next one)
val() { # val <binary> <input> <out>
  for try in 1 2 3 4; do
    PORT=$((PORT + 7))
    "$1" $PORT $NK - "$W/G3.json" 0 < "$2" > "$3" 2> "$3.err" &
    p=$!; PIDS="$PIDS $p"; t=0
    while [ $t -lt 600 ] && kill -0 $p 2> /dev/null && ! grep -q '^node: caught up ' "$3"; do sleep 0.1; t=$((t + 1)); done
    kill $p 2> /dev/null || :; wait $p 2> /dev/null || :
    grep -q 'sx_validator: fail 8$' "$3.err" || break
  done
}
anch() { sed -n 's/^node: anchored genesis /0x/p' "$1"; }
sfr() { sed -n 's/^node: state files root \([0-9a-f]*\) .*/0x\1/p' "$1"; }
val "$W/vf" "$W/t0plain.in" "$W/o0plain"
eq "full validator, v0 plain: block 0 hash" "$(anch "$W/o0plain")" $HASH0
val "$W/vf" "$W/t0dump.in" "$W/o0dump"
eq "full validator, v0 dump: block 0 hash" "$(anch "$W/o0dump")" $HASH0
eq "full validator, v0 dump: state root" "$(sfr "$W/o0dump")" $SDUMP
for m in plain dump; do
  val "$W/v3" "$W/t1$m.in" "$W/o1$m"
  eq "disk3 validator, v2 $m: block 0 hash" "$(anch "$W/o1$m")" $HASH0
done
eq "disk3 validator, v2 dump: state root" "$(sfr "$W/o1dump")" $SDUMP

# a chain on Rust's block 0: built over the v0 node input, checked by the
# full validator from block 0's R line (bench.sh CHECK=1)
o=$(env W="$W/bench" GENESIS="$W/G3.json" GLINES="$W/t0plain.in" ACCOUNTS=64 PER=2 FEED=64 GAS_LIMIT=500000000 \
  CHECK=1 SIGNERS=2 TLC="$TLC" sh scripts/node-build/bench.sh 2>&1) || { echo "$o" | tail -n 5; bad "chain build"; }
c=$W/bench/chain.raw
eq "chain: block 0 hash" "$(awk '$1 == "B" && $2 == 0 { print $3 }' "$c" 2> /dev/null)" $HASH0
N=$(awk '$1 == "B" { n = $2 } END { print n + 0 }' "$c" 2> /dev/null || echo 0)
H=$(awk '$1 == "B" { h = substr($3, 3) } END { print h }' "$c" 2> /dev/null || :)
if [ "$N" -ge 1 ] && echo "$o" | grep -Eq "^RESULT check all_ok=1 blocks=$N( |\$)"; then ok "chain: $N block(s) checked from block 0's R line"; else bad "chain: checked from R" "$(echo "$o" | grep '^RESULT check' || :)"; fi
# the same chain from the node input's E line: block 0 synthesized with the
# N line's root, then blocks 1..N
chain_in() { cat "$1"; grep '^[AS] ' "$c"; awk '$1 == "B" && $2 > 0 { on = 1 } $1 == "B" && $2 == 0 { on = 0 } on && ($1 == "B" || $1 == "R")' "$c"; }
chain_in "$W/t0plain.in" > "$W/ce.in"
val "$W/vf" "$W/ce.in" "$W/oce"
if [ "$N" -ge 1 ] && grep -q "^node: caught up to $N $H\$" "$W/oce"; then ok "chain: $N block(s) imported from the E line"; else bad "chain: from the E line" "$(grep '^node: caught' "$W/oce" || :)"; fi
# canary: without the N line, block 0 is the state alloc's and block 1's
# parent is not it
grep -v '^N ' "$W/t0plain.in" > "$W/nn.in"
chain_in "$W/nn.in" > "$W/cn.in"
val "$W/vf" "$W/cn.in" "$W/ocn"
a=$(anch "$W/ocn")
if [ -n "$a" ] && [ "$a" != $HASH0 ] && ! grep -q "^node: caught up to $N $H\$" "$W/ocn"; then ok "canary: no N line, block 0 $a, block 1 refused"; else bad "canary: no N line" "anchored $a"; fi

[ $fail = 0 ] && echo "regenesis: ok" || echo "regenesis: FAIL"
exit $fail
