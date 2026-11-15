#!/bin/sh
# In-block parallel execution (TL_PAR, docs/ARCHITECTURE.md "In-block
# parallel execution") against the sequential import.
# usage: tests/node/par/run.sh <tlc>   (from the repository root; tlc: a
#        stdin build0 like seed/tlc, used as TL0C when TL0C is unset)
#  1. node_follow (STATE_FILES=full) over tests/node/val_full/mix.txt.gz
#     (1201 blocks of a mixed devnet run) sequentially and with TL_PAR=2
#     and TL_PAR=3, TL_PAR_MIN=1 (every block with transactions goes
#     through the forked workers and the in-order committer): every blk
#     line (less its timings) identical, all_ok=1201, and par_rep>0
#     (records committed from the workers, not only reruns) and
#     par_skip>0 (reads of keys no tx of the block wrote went unchecked).
#  2. canary TL_PAR_CANARY=1: the committer accepts every record without
#     checking its reads; it must break the chain (all_ok < 1201), so the
#     checks in 1 are what keeps the parallel import correct.
#  3. tests/node/run.sh with TL_PAR=2 TL_PAR_MIN=1 (expected.txt unchanged).
#  4. cross-block TL_PARX (exec/par_ahead.tl): the same blocks as a Y file
#     with 1, 2 and 3 workers and windows of 16 and 1024 blocks: blk lines
#     identical to the sequential Y import, all_ok=1201, parx_rep>0 with one
#     worker; TL_PAR_CANARY=1 with 2 workers must break the chain.
# Exits 1 on any failure.
set -eu
TLC=$1
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
STATE_FILES=full TL0C="${TL0C:-$TLC}" sh scripts/node-follow/build.sh tests/crypto/tlc.sh "$OUT/nf" > /dev/null
gzip -dc tests/node/val_full/mix.txt.gz > "$OUT/mix.txt"
fail=0
blk() { grep '^blk ' "$1" | sed 's/ us=.*//'; }
sum() { grep -o "$1=[0-9]*" "$2" | tail -n 1 | cut -d= -f2; }
TL_PAR=0 "$OUT/nf" < "$OUT/mix.txt" > "$OUT/seq" 2> /dev/null
blk "$OUT/seq" > "$OUT/seq.blk"
echo "seq: all_ok=$(sum all_ok "$OUT/seq") blk_lines=$(wc -l < "$OUT/seq.blk")"
[ "$(sum all_ok "$OUT/seq")" = 1201 ] || { echo "seq: all_ok is not 1201"; fail=1; }
for p in 2 3; do
  TL_PAR=$p TL_PAR_MIN=1 "$OUT/nf" < "$OUT/mix.txt" > "$OUT/par$p" 2> /dev/null
  blk "$OUT/par$p" > "$OUT/par$p.blk"
  ok=$(sum all_ok "$OUT/par$p"); rep=$(sum par_rep "$OUT/par$p"); run=$(sum par_run "$OUT/par$p"); skip=$(sum par_skip "$OUT/par$p")
  echo "par$p: all_ok=$ok par_rep=$rep par_run=$run par_skip=$skip"
  cmp -s "$OUT/seq.blk" "$OUT/par$p.blk" || { echo "par$p: blk lines differ from sequential"; fail=1; }
  [ "$ok" = 1201 ] && [ "${rep:-0}" -gt 0 ] && [ "${skip:-0}" -gt 0 ] || { echo "par$p: all_ok, par_rep or par_skip wrong"; fail=1; }
done
TL_PAR=2 TL_PAR_MIN=1 TL_PAR_CANARY=1 "$OUT/nf" < "$OUT/mix.txt" > "$OUT/can" 2> /dev/null || true
c=$(sum all_ok "$OUT/can")
if [ "${c:-0}" -lt 1201 ]; then echo "canary: caught (all_ok=$c)"; else echo "canary: NOT caught"; fail=1; fi
if TL_PAR=2 TL_PAR_MIN=1 TL0C="${TL0C:-$TLC}" sh tests/node/run.sh tests/crypto/tlc.sh > "$OUT/node" 2>&1; then echo "node vectors under TL_PAR: $(tail -n 1 "$OUT/node")"; else echo "node vectors under TL_PAR: FAIL"; tail -n 3 "$OUT/node"; fail=1; fi
awk '/^B [1-9]/ { exit } { print }' "$OUT/mix.txt" > "$OUT/gen.txt"
awk 'f && /^R / { print substr($2, 3) } /^B [1-9]/ { f = 1 }' "$OUT/mix.txt" | perl -ne 'chomp; print pack("H*", $_)' > "$OUT/mix.rlp"
{ cat "$OUT/gen.txt"; echo "Y $OUT/mix.rlp"; } > "$OUT/y.txt"
"$OUT/nf" < "$OUT/y.txt" > "$OUT/yseq" 2> /dev/null
blk "$OUT/yseq" > "$OUT/yseq.blk"
[ "$(sum all_ok "$OUT/yseq")" = 1201 ] || { echo "Y seq: all_ok is not 1201"; fail=1; }
for p in 1 2 3; do
  for win in 16 1024; do
    TL_PARX=$p TL_PARX_WIN=$win "$OUT/nf" < "$OUT/y.txt" > "$OUT/x" 2> /dev/null
    ok=$(sum all_ok "$OUT/x"); rep=$(sum parx_rep "$OUT/x"); run=$(sum parx_run "$OUT/x")
    echo "parx$p win=$win: all_ok=$ok parx_rep=$rep parx_run=$run"
    blk "$OUT/x" | cmp -s "$OUT/yseq.blk" - || { echo "parx$p win=$win: blk lines differ from sequential"; fail=1; }
    [ "$ok" = 1201 ] || { echo "parx$p win=$win: all_ok wrong"; fail=1; }
    [ $p != 1 ] || [ "${rep:-0}" -gt 0 ] || { echo "parx1: no records replayed"; fail=1; }
  done
done
TL_PARX=2 TL_PARX_WIN=64 TL_PAR_CANARY=1 "$OUT/nf" < "$OUT/y.txt" > "$OUT/xcan" 2> /dev/null || true
c=$(sum all_ok "$OUT/xcan")
if [ "${c:-0}" -lt 1201 ]; then echo "parx canary: caught (all_ok=$c)"; else echo "parx canary: NOT caught"; fail=1; fi
[ $fail = 0 ] && echo "par: ok"
exit $fail
