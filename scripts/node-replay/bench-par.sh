#!/bin/sh
# Parallel replay: mainnet blocks 1..LAST (the block file bench-rust.sh
# fetches) in JOBS chunks at once, one follower process per chunk, each
# from the follower's own snapshot of the block before its chunk, the way
# tempo re-execute splits its range into tasks over the state its import
# stored. Every chunk checks every block's state root, receipts root, bloom
# and gas, and links its first block to its snapshot's block hash; a chunk
# whose snapshot state were wrong would fail its first block's state root.
#  1. prep (untimed, like tempo import): one follower over the whole file
#     writes a snapshot every C = ceil(LAST / JOBS) blocks ("P C <path> 1")
#     with each one's byte offset in the file (yoff=); kept in $W/par
#     while the binary, the file and C stay the same.
#  2. timed: chunk 0 from the genesis, chunk k from snapshot k * C, each
#     "Y <file> <offset> <count>"; wall time from the first start to the
#     last exit, the fastest of RUNS runs.
# usage: scripts/node-replay/bench-par.sh <tlc> [LAST]   (from the repo root)
# env: W      work directory (default target/bench-rust, shared with
#             bench-rust.sh, whose block file it uses)
#      BLOCKS the file of blocks 1..LAST (default $W/blocks-LAST.rlp)
#      BIN    a built follower (default: built here with STATE_FILES=full)
#      JOBS   chunks and processes (default nproc)
#      RUNS   timed runs (default 3)
#      TLSNAP a follower snapshot of block B (with B=<its block>) and
#             BLOCKS the file of blocks B+1..B+LAST (bench-later.sh's):
#             the same over that later range, the prep and chunk 0 from
#             that snapshot; chunk k starts at the k-th multiple of
#             ceil(LAST / JOBS) after B, so the first and last chunks are
#             shorter and there may be one chunk more than JOBS
set -eu
TLC=$1; LAST=${2:-999999}
R=$(cd "$(dirname "$0")/../.." && pwd)
W=${W:-$R/target/bench-rust}; JOBS=${JOBS:-$(nproc)}; RUNS=${RUNS:-3}; BIN=${BIN:-}
F=${BLOCKS:-$W/blocks-$LAST.rlp}
[ -s "$F" ] || { echo "bench-par: no block file $F (scripts/node-replay/bench-rust.sh fetches it)" >&2; exit 1; }
mkdir -p "$W/par"
if [ -z "$BIN" ]; then
  BIN=$W/node_follow
  [ -x "$BIN" ] || (cd "$R" && STATE_FILES=full sh scripts/node-follow/build.sh "$TLC" "$BIN") >&2
fi
ms() { echo $(( $(date +%s%N) / 1000000 )); }
if [ -n "${TLSNAP:-}" ]; then
  [ -n "${B:-}" ] && [ -n "${BLOCKS:-}" ] || { echo "bench-par: TLSNAP needs B and BLOCKS" >&2; exit 1; }
  N=$LAST; END=$((B + N)); C=$(( (N + JOBS - 1) / JOBS ))
  stamp="later $B $N $C $(wc -c < "$F") $(cksum < "$BIN")"
  if [ "$(cat "$W/par/stamp" 2> /dev/null)" != "$stamp" ]; then
    rm -f "$W/par/stamp" "$W/par/s."*
    t0=$(ms)
    { echo "C 4217"; echo "Q 1000000000 1"; echo "P $C $W/par/s 1"; echo "U $TLSNAP"; echo "Y $F"; } | "$BIN" > "$W/par/prep.log" 2>&1 \
      || { echo "bench-par: prep exit $?" >&2; tail -3 "$W/par/prep.log" >&2; exit 1; }
    echo "tl prep (snapshots every $C blocks): wall_ms=$(( $(ms) - t0 ))"
    sed -n 's/^snapshot \([0-9]*\) .* yoff=\([0-9]*\).*/\1 \2/p' "$W/par/prep.log" | awk -v e="$END" '$1 < e' > "$W/par/yoff"
    echo "$stamp" > "$W/par/stamp"
  fi
  # chunks: B (offset 0) and every kept snapshot, each up to the next or END
  { echo "$B 0"; cat "$W/par/yoff"; } > "$W/par/starts"
  K=$(wc -l < "$W/par/starts")
  best=
  i=1
  while [ "$i" -le "$RUNS" ]; do
    t0=$(ms)
    k=0
    while read -r a o; do
      nx=$(awk -v k="$k" 'NR == k + 2 { print $1 }' "$W/par/starts"); [ -n "$nx" ] || nx=$END
      s=$TLSNAP; [ "$k" = 0 ] || s=$W/par/s.$a
      { echo "C 4217"; echo "Q 1000000000 1"; echo "U $s"; echo "Y $F $o $((nx - a))"; } | "$BIN" > "$W/par/c$k.log" 2>&1 &
      k=$((k + 1))
    done < "$W/par/starts"
    wait
    t=$(( $(ms) - t0 ))
    k=0; gas=0
    while read -r a o; do
      nx=$(awk -v k="$k" 'NR == k + 2 { print $1 }' "$W/par/starts"); [ -n "$nx" ] || nx=$END
      s=$(grep '^summary ' "$W/par/c$k.log" | tail -1)
      v() { echo "$s" | tr ' ' '\n' | sed -n "s/^$1=//p"; }
      [ "$(v all_ok)" = "$((nx - a))" ] || { echo "bench-par: chunk $k after block $a: all_ok=$(v all_ok) of $((nx - a))" >&2; tail -3 "$W/par/c$k.log" >&2; exit 1; }
      grep -q 'snapshot_root=ok' "$W/par/c$k.log" || { echo "bench-par: chunk $k: snapshot root" >&2; exit 1; }
      gas=$(( gas + $(v gas_used) ))
      k=$((k + 1))
    done < "$W/par/starts"
    echo "tl par run $i: chunks=$K blocks=$N wall_ms=$t blocks_per_s=$(( N * 1000 / t )) mgas_per_s=$(awk -v g="$gas" -v t="$t" 'BEGIN { printf "%.2f", g / t / 1000 }')"
    if [ -z "$best" ] || [ "$t" -lt "$best" ]; then best=$t; fi
    i=$((i + 1))
  done
  echo "tl par $K chunks: wall_ms=$best"
  exit 0
fi
gzip -dc "$R/tests/node/vectors/presto_genesis.txt.gz" | awk '/^B [1-9]/ { exit } { print }' > "$W/genesis.txt"
awk '/^[CEV] / { print }' "$W/genesis.txt" > "$W/chain.txt"
C=$(( (LAST + JOBS - 1) / JOBS ))
stamp="$LAST $C $(wc -c < "$F") $(cksum < "$BIN")"
if [ "$(cat "$W/par/stamp" 2> /dev/null)" != "$stamp" ]; then
  rm -f "$W/par/stamp" "$W/par/s."*
  t0=$(ms)
  { cat "$W/genesis.txt"; echo "Q 1000000000 1"; echo "P $C $W/par/s 1"; echo "Y $F"; } | "$BIN" > "$W/par/prep.log" 2>&1 \
    || { echo "bench-par: prep exit $?" >&2; grep -v '^fin_identity' "$W/par/prep.log" | tail -3 >&2; exit 1; }
  echo "tl prep (snapshots every $C blocks): wall_ms=$(( $(ms) - t0 ))"
  sed -n 's/^snapshot \([0-9]*\) .* yoff=\([0-9]*\).*/\1 \2/p' "$W/par/prep.log" > "$W/par/yoff"
  echo "$stamp" > "$W/par/stamp"
fi
off() { awk -v n="$1" '$1 == n { print $2 }' "$W/par/yoff"; }
# chunk k: its first block's parent (0 for the genesis) and block count
first() { echo $(( $1 * C )); }
count() { a=$(( $1 * C )); if [ $(( a + C )) -le "$LAST" ]; then echo "$C"; else echo $(( LAST - a )); fi; }
best=
i=1
while [ "$i" -le "$RUNS" ]; do
  t0=$(ms)
  k=0
  while [ "$k" -lt "$JOBS" ]; do
    a=$(first $k); n=$(count $k)
    if [ "$k" = 0 ]; then
      { cat "$W/genesis.txt"; echo "Q 1000000000 1"; echo "Y $F 0 $n"; } | "$BIN" > "$W/par/c$k.log" 2>&1 &
    else
      o=$(off "$a"); [ -n "$o" ] || { echo "bench-par: no snapshot at block $a" >&2; exit 1; }
      { cat "$W/chain.txt"; echo "Q 1000000000 1"; echo "U $W/par/s.$a"; echo "Y $F $o $n"; } | "$BIN" > "$W/par/c$k.log" 2>&1 &
    fi
    k=$((k + 1))
  done
  wait
  t=$(( $(ms) - t0 ))
  k=0; gas=0
  while [ "$k" -lt "$JOBS" ]; do
    a=$(first $k); n=$(count $k)
    [ "$k" != 0 ] || n=$((n + 1))
    s=$(grep '^summary ' "$W/par/c$k.log" | tail -1)
    v() { echo "$s" | tr ' ' '\n' | sed -n "s/^$1=//p"; }
    [ "$(v all_ok)" = "$n" ] || { echo "bench-par: chunk $k after block $a: all_ok=$(v all_ok) of $n" >&2; grep -v '^fin_identity' "$W/par/c$k.log" | tail -3 >&2; exit 1; }
    [ "$k" = 0 ] || grep -q 'snapshot_root=ok' "$W/par/c$k.log" || { echo "bench-par: chunk $k: snapshot root" >&2; exit 1; }
    gas=$(( gas + $(v gas_used) ))
    k=$((k + 1))
  done
  echo "tl par run $i: jobs=$JOBS blocks=$LAST wall_ms=$t blocks_per_s=$(( LAST * 1000 / t )) mgas_per_s=$(awk -v g="$gas" -v t="$t" 'BEGIN { printf "%.2f", g / t / 1000 }')"
  if [ -z "$best" ] || [ "$t" -lt "$best" ]; then best=$t; fi
  i=$((i + 1))
done
echo "tl par $JOBS jobs: wall_ms=$best"
