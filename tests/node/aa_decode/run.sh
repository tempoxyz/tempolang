#!/bin/sh
# The 0x76 decode rules (node/tempo.tl dec_tempo_ok = tempo
# crates/primitives/src/transaction/tempo_transaction.rs rlp_decode_fields ->
# TempoTransaction::validate, and decode_calls): a calls list that is not
# empty, a CREATE only as the first call and not beside a non-empty
# tempo_authorization_list, and valid_before > valid_after when both are
# set. gen.py writes one node vector per case (a block of one such
# transaction); the import driver must refuse each refused case's block at
# decode (decode_fail) and decode each accepted one (it goes on to refuse
# the synthetic block later, as its header and signatures are made up).
# usage: tests/node/aa_decode/run.sh <tlc>   (from the repository root)
set -eu
TLC=$1
S=src-tl
D=tests/node/aa_decode
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
. "$S/node/sources.sh" > /dev/null
HEAD="$S/rt.tl $S/lib/os.tl $S/node/hex.tl"
CODEC="$S/rlp.tl $S/lib/mem.tl $S/lib/layout.tl $S/node/rlp.tl $S/node/codec.tl $S/node/tempo.tl $S/node/sig.tl"
V="$S/node/vectors.tl"
SIG="$S/node/sighash.tl $S/node/authhash.tl"
"$TLC" build0 $HEAD $CRYPTO $CODEC $V $SIG $S/node/iface.tl $HOOKS $TRIE $S/node/import.tl $S/drivers/node_import.tl -o "$OUT/import" > /dev/null
mkdir "$OUT/v"
python3 -I $D/gen.py tests/node/vectors/moderato_t7.txt.gz "$OUT/v"
cases=0; pass=0; fail=0
while read -r c ok; do
  "$OUT/import" < "$OUT/v/$c.txt" > "$OUT/log" 2>&1 || echo "driver exited $?" >> "$OUT/log"
  d=$(grep -c '^reject 1 decode_fail' "$OUT/log" || true)
  n=$(sed -n 's/^blocks=[0-9]* decoded=\([0-9]*\) .*/\1/p' "$OUT/log")
  cases=$((cases + 1))
  if { [ "$ok" = 1 ] && [ "$d" = 0 ] && [ "$n" = 1 ]; } || { [ "$ok" = 0 ] && [ "$d" = 1 ] && [ "$n" = 0 ]; }; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1)); echo "FAIL $c: decode_fail=$d decoded=${n:-none} (want $([ "$ok" = 1 ] && echo decoded || echo refused))"
  fi
done < "$OUT/v/cases"
echo "aa_decode cases=$cases pass=$pass fail=$fail"
[ $fail = 0 ]
