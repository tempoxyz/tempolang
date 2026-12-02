#!/bin/sh
# Key-authorization call scopes (handler.tl hd_ka_scopes_ok = tempo
# crates/precompiles/src/account_keychain/mod.rs validate_call_scopes,
# validate_call_scope and validate_selector_rules, reached from
# crates/evm/src/handler.rs apply_key_authorization -> authorize_key ->
# replace_allowed_calls): a root-signed 0x76 transaction whose key
# authorization lists call scopes tempo refuses (InvalidCallScope) is
# invalid, and its block with it. gen.py writes one node vector per case
# and fork (T4, T11, T13): a block of one such transaction over a pre-state
# that funds its sender. The import driver (HD_DEBUG = 1: "INV <reason>" per
# invalid tx; HD_TXDEBUG's "TXG <block> <gas> <status>") must, for every
# accepted case, run the transaction (status 0, no INV line) and, for every
# refused one, drop it with INV 68 (KeychainPrecompileError) and refuse the
# block (tx_invalid); every case's summary line must equal expected.txt
# (UPDATE=1 rewrites it). The synthetic headers carry made-up gas and roots,
# so an accepted case's block is refused later (gas_sum): only the
# transaction's verdict and gas are checked.
# usage: tests/node/kc_scope/run.sh <tlc>   (from the repository root)
set -eu
TLC=$1
S=src-tl
D=tests/node/kc_scope
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
sed -e 's/^const HD_DEBUG = 0;/const HD_DEBUG = 1;/' $S/node/handler.tl > "$OUT/handler.tl"
grep -q '^const HD_DEBUG = 1;' "$OUT/handler.tl" || { echo "HD_DEBUG const not found"; exit 1; }
HF=$(unset HANDLER_FILES; . "$S/node/sources.sh" > /dev/null; echo $HANDLER_FILES)
export HANDLER_FILES=$(echo " $HF " | sed "s| $S/node/handler.tl | $OUT/handler.tl |")
. "$S/node/sources.sh" > /dev/null
HEAD="$S/rt.tl $S/lib/os.tl $S/node/hex.tl"
CODEC="$S/rlp.tl $S/lib/mem.tl $S/lib/layout.tl $S/node/rlp.tl $S/node/codec.tl $S/node/tempo.tl $S/node/sig.tl"
V="$S/node/vectors.tl"
SIG="$S/node/sighash.tl $S/node/authhash.tl"
"$TLC" build0 $HEAD $CRYPTO $CODEC $V $SIG $S/node/iface.tl $HOOKS $TRIE $S/node/import.tl $S/drivers/node_import.tl -o "$OUT/import" > /dev/null
mkdir "$OUT/v"
python3 -I $D/gen.py tests/node/vectors/moderato_t7.txt.gz "$OUT/v"
cases=0; pass=0; fail=0
: > "$OUT/got"
while read -r c ok; do
  "$OUT/import" < "$OUT/v/$c.txt" > "$OUT/log" 2>&1 || echo "driver exited $?" >> "$OUT/log"
  txg=$(grep '^TXG ' "$OUT/log" | head -1)
  st=$(echo "$txg" | cut -d' ' -f4); gas=$(echo "$txg" | cut -d' ' -f3)
  inv=$(grep '^INV ' "$OUT/log" | cut -d' ' -f2 | tr '\n' ',' | sed 's/,$//')
  rej=$(sed -n 's/^reject 1 executed //p' "$OUT/log" | head -1)
  line="$c status=${st:-none} gas=${gas:-none} inv=${inv:--} block=${rej:-ok}"
  echo "$line" >> "$OUT/got"
  cases=$((cases + 1))
  if [ "$ok" = 1 ]; then good=$([ "$st" = 0 ] && [ -z "$inv" ] && echo 1 || echo 0)
  else good=$([ "$st" = 2 ] && [ "$inv" = 68 ] && [ "$rej" = tx_invalid ] && echo 1 || echo 0); fi
  if [ "$good" = 1 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL $line (want $([ "$ok" = 1 ] && echo accepted || echo refused))"; fi
done < "$OUT/v/cases"
if [ "${UPDATE:-}" = 1 ]; then cp "$OUT/got" $D/expected.txt; fi
if ! cmp -s "$OUT/got" $D/expected.txt; then
  diff $D/expected.txt "$OUT/got" | head -20
  fail=$((fail + 1))
fi
echo "kc_scope cases=$cases pass=$pass fail=$fail"
[ $fail = 0 ]
