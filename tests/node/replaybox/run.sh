#!/bin/sh
# The box tooling's non-network parts (scripts/node-replay/box-setup.sh,
# box-run.sh, tempo-snap.sh; docs/ARCHITECTURE.md, Node): the scripts
# parse, and box-run.sh replays presto blocks 1..39 from the pinned genesis
# vector through scripts/node-replay/run.sh, with SENDERS=2 sender workers,
# against a stand-in RPC (a curl on PATH that answers eth_blockNumber and
# batched debug_getRawBlock from the vector's R lines): first to block 20
# with snapshots every 10 blocks, then resuming from that snapshot to 39.
# Every block must be all ok, the snapshots must carry their block numbers
# (box-run.sh block) and keep the newest KEEP (box-run.sh keep).
# usage: tests/node/replaybox/run.sh <tlc>   (from the repository root)
# Exits 1 on any failure.
set -eu
TLC=$1
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
fail=0; n=0
ok() { n=$((n + 1)); if [ "$1" = 1 ]; then echo "ok   $2"; else echo "FAIL $2"; fail=1; fi; }
s=1; for f in box-setup.sh box-run.sh tempo-snap.sh run.sh fetch.sh senders.sh state-lines.sh; do sh -n "scripts/node-replay/$f" || s=0; done
ok "$s" "scripts parse"
D=$OUT/d; mkdir -p "$D/bin"
STATE_FILES=full sh scripts/node-follow/build.sh "$TLC" "$D/bin/node_follow" > /dev/null
sh scripts/node-replay/senders.sh build "$TLC" "$D/bin/node_senders"
# the stand-in RPC: blocks 0..39 (the vector's R lines, in order), head 39
gzip -dc tests/node/vectors/presto_genesis.txt.gz | awk '/^R / { h = $2; sub(/^0x/, "", h); print "0x" h }' | jq -R . | jq -s . > "$OUT/blocks.json"
mkdir -p "$OUT/path"
cat > "$OUT/path/curl" << 'EOF'
#!/bin/sh
o=; d=
while [ $# -gt 0 ]; do
  case $1 in -o) o=$2; shift 2 ;; --data|-d) d=$2; shift 2 ;; -m|-H|-X|-w) shift 2 ;; *) shift ;; esac
done
case $d in @*) d=$(cat "${d#@}") ;; esac
r=$(printf '%s' "$d" | jq -c --slurpfile b "$STUB_BLOCKS" '
  def num: .[2:] | ascii_downcase | explode | reduce .[] as $c (0; . * 16 + (if $c >= 97 then $c - 87 else $c - 48 end));
  def one: if .method == "eth_blockNumber" then {jsonrpc: "2.0", id, result: "0x27"}
    else {jsonrpc: "2.0", id, result: $b[0][.params[0] | num]} end;
  if type == "array" then map(one) else one end') || exit 22
if [ -n "$o" ]; then printf '%s\n' "$r" > "$o"; else printf '%s\n' "$r"; fi
EOF
chmod +x "$OUT/path/curl"
export PATH="$OUT/path:$PATH" STUB_BLOCKS="$OUT/blocks.json"
sm() { grep '^summary ' "$D/A.log" | tail -1; }
D=$D RPC=http://stub FOLLOW=0 SENDERS=2 SNAP_EVERY=10 KEEP=2 sh scripts/node-replay/box-run.sh 20 2> "$OUT/r1.err" || true
ok "$(sm | grep -q ' all_ok=21 ' && tail -1 "$D/A.log" | grep -q '^exit=0 ' && echo 1)" "replay 0..20 with 2 sender workers: all ok ($(sm | grep -o 'all_ok=[0-9]*'))"
ok "$( [ "$(sh scripts/node-replay/box-run.sh block "$D/snap.bin")" = 20 ] && echo 1)" "snapshot at block 20"
ok "$( [ "$(ls "$D/snaps")" = "$(printf "snap-20.bin")" ] && echo 1)" "snapshots kept: $(ls "$D/snaps" | tr '\n' ' ')"
D=$D RPC=http://stub FOLLOW=0 SENDERS=2 SNAP_EVERY=10 KEEP=2 sh scripts/node-replay/box-run.sh 39 2> "$OUT/r2.err" || true
ok "$(grep -q 'resuming from .* at block 21' "$D/A.log" && grep -q '^snapshot_load .*snapshot_root=ok' "$D/A.log" && sm | grep -q ' all_ok=19 ' && echo 1)" "resumed from block 20: 21..39 all ok ($(sm | grep -o 'all_ok=[0-9]*'))"
ok "$( [ "$(sh scripts/node-replay/box-run.sh block "$D/snap.bin")" = 39 ] && [ "$(ls "$D/snaps")" = "$(printf "snap-20.bin\nsnap-39.bin")" ] && echo 1)" "snapshot at block 39, newest 2 kept: $(ls "$D/snaps" | tr '\n' ' ')"
sh scripts/node-replay/box-run.sh keep "$D/snap.bin" "$D/snaps" 1
ok "$( [ "$(ls "$D/snaps")" = snap-39.bin ] && echo 1)" "keep 1: $(ls "$D/snaps" | tr "\n" " ")"
[ "$fail" = 0 ] || { tail -n 5 "$D/A.log" "$OUT"/r*.err >&2; exit 1; }
echo "$n checks"
