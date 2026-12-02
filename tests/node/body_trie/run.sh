#!/bin/sh
# The body check fails closed: node/import.tl imp_body refuses a block whose
# transactions root the trie could not compute (#782), rather than
# passing it with its header's root unchecked. The offline importer
# (drivers/node_import.tl, as tests/node/run.sh builds it) is built twice
# over tests/node/vectors/presto_t4.txt: with the real trie seam and with
# tests/node/body_trie/trie_fail.tl, a backend whose every trie call returns
# IF_UNAVAILABLE. With it, every block that passes the body check has its
# transactions root checked (body_valid = tx_root), and the blocks the real
# seam passed with transactions are refused there with tx_root (#782).
# usage: tests/node/body_trie/run.sh <tlc>   (from the repository root)
set -eu
TLC=$1
S=src-tl
D=tests/node
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
. "$S/node/sources.sh" > /dev/null
HEAD="$S/rt.tl $S/lib/os.tl $S/node/hex.tl"
CODEC="$S/rlp.tl $S/lib/mem.tl $S/lib/layout.tl $S/node/rlp.tl $S/node/codec.tl $S/node/tempo.tl $S/node/sig.tl"
V="$S/node/vectors.tl"
SIG="$S/node/sighash.tl $S/node/authhash.tl"
FAIL=$(echo " $TRIE " | sed "s| [^ ]*/trie_iface.tl | $D/body_trie/trie_fail.tl |; s|^ *||; s| *$||")
case " $FAIL " in *trie_fail.tl*) ;; *) echo "body_trie: FAIL no trie_iface.tl in TRIE ($TRIE)"; exit 1 ;; esac
"$TLC" build0 $HEAD $CRYPTO $CODEC $V $SIG $S/node/iface.tl $HOOKS $TRIE $S/node/import.tl $S/drivers/node_import.tl -o "$OUT/import" > /dev/null
"$TLC" build0 $HEAD $CRYPTO $CODEC $V $SIG $S/node/iface.tl $HOOKS $FAIL $S/node/import.tl $S/drivers/node_import.tl -o "$OUT/import_fail" > /dev/null
gzip -dc $D/vectors/presto_t4.txt.gz > "$OUT/t4.txt"
"$OUT/import" < "$OUT/t4.txt" > "$OUT/ok.log" || :
"$OUT/import_fail" < "$OUT/t4.txt" > "$OUT/fail.log" || :
f() { grep '^blocks=' "$2" | tail -n 1 | tr ' ' '\n' | sed -n "s/^$1=//p"; }
OK=$OUT/ok.log; FL=$OUT/fail.log
bo=$(f body_valid "$OK"); bf=$(f body_valid "$FL"); tf=$(f tx_root "$FL")
nr=$(grep -c '^reject [0-9]* body_valid tx_root$' "$FL" || :)
echo "body_trie: real seam body_valid=$bo; failing seam body_valid=$bf tx_root=$tf, $nr refused at the body with tx_root"
fail=0
[ -n "$bo" ] && [ -n "$bf" ] && [ -n "$tf" ] || { echo "body_trie: FAIL no summary line"; tail -n 3 "$OK" "$FL"; exit 1; }
[ "$bf" = "$tf" ] || { echo "body_trie: FAIL $bf bodies passed but only $tf had their transactions root checked"; fail=1; }
[ "$nr" -gt 0 ] && [ $((bf + nr)) -eq "$bo" ] || { echo "body_trie: FAIL expected the $((bo - bf)) bodies only the real seam passed refused with tx_root, got $nr"; fail=1; }
[ $fail = 0 ] && echo "body_trie: ok"
exit $fail
