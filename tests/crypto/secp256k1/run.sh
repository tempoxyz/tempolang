#!/bin/sh
# Builds the tl0 ecrecover driver, generates vectors with coincurve
# (libsecp256k1) and diffs. usage: run.sh [TLC] [N_RANDOM] [SEED]
set -e
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
TLC=${1:-$root/tests/crypto/tlc.sh}
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
build() {
    for i in 1 2 3 4 5; do
        "$TLC" build0 "$root/src-tl/rt.tl" "$root/src-tl/crypto/keccak.tl" \
            "$root/src-tl/crypto/keccak_f.tl" "$root/src-tl/crypto/secp256k1.tl" \
            "$root/src-tl/crypto/ecrecover.tl" "$root/src-tl/crypto/drivers/ecrecover.tl" -o "$OUT/ecrecover" >/dev/null && return 0
        sleep 1
    done
    return 1
}
build
python3 "$here/gen_vectors.py" "$OUT" "${2:-200}" "${3:-1}" >/dev/null
"$OUT/ecrecover" addr < "$OUT/vectors.txt" > "$OUT/got.txt"
total=$(wc -l < "$OUT/expected.txt")
pass=$(paste -d'|' "$OUT/got.txt" "$OUT/expected.txt" | awk -F'|' '$1 == $2' | wc -l)
echo "ecrecover vectors: $pass / $total passed"
# Precompile format: go-ethereum's ecRecover.json plus generated edge cases
# (v word, r/s bounds, truncated and over-long inputs).
cut -d' ' -f1 "$here/precompile_vectors.txt" | "$OUT/ecrecover" pre > "$OUT/pre_got.txt"
cut -d' ' -f2 "$here/precompile_vectors.txt" > "$OUT/pre_exp.txt"
ptotal=$(wc -l < "$OUT/pre_exp.txt")
ppass=$(paste -d'|' "$OUT/pre_got.txt" "$OUT/pre_exp.txt" | awk -F'|' '$1 == $2' | wc -l)
echo "ecrecover precompile vectors: $ppass / $ptotal passed"
# Real Tempo transactions: the sender (RPC 'from') must recover.
awk '{print $1, $2, $3, $4}' "$here/tempo_txs.txt" | "$OUT/ecrecover" addr | awk '{print $3}' > "$OUT/tx_got.txt"
awk '{print $5}' "$here/tempo_txs.txt" > "$OUT/tx_exp.txt"
ttotal=$(wc -l < "$OUT/tx_exp.txt")
tpass=$(paste -d'|' "$OUT/tx_got.txt" "$OUT/tx_exp.txt" | awk -F'|' '$1 == $2' | wc -l)
echo "tempo tx sender vectors: $tpass / $ttotal passed"
# Signing (secp256k1_sign.tl): RFC 6979 vectors, edge keys/hashes and
# random cases against coincurve's sign_recoverable, rejected keys, and the
# round trip: every signature must recover its public key.
for i in 1 2 3 4 5; do
    "$TLC" build0 "$root/src-tl/rt.tl" "$root/src-tl/crypto/sha256.tl"         "$root/src-tl/crypto/secp256k1.tl" "$root/src-tl/crypto/secp256k1_sign.tl"         "$root/src-tl/crypto/drivers/sign.tl" -o "$OUT/sign" >/dev/null && break
    sleep 1
done
set -- $(python3 "$here/gen_sign.py" "$OUT" "${SIGN_N:-300}" "${3:-1}")
"$OUT/sign" < "$OUT/sign_in.txt" > "$OUT/sign_got.txt"
stotal=$(wc -l < "$OUT/sign_exp.txt")
spass=$(paste -d'|' "$OUT/sign_got.txt" "$OUT/sign_exp.txt" | awk -F'|' '$1 == $2' | wc -l)
echo "sign vectors: $spass / $stotal passed (published RFC 6979 signatures equal to libsecp256k1's: $2 / 4)"
paste -d' ' "$OUT/sign_in.txt" "$OUT/sign_got.txt" | awk '$3 != "err" {print $2, substr($3, 1, 64), substr($3, 65, 64), substr($3, 129, 2) + 0}'     | "$OUT/ecrecover" > "$OUT/rt_got.txt"
rtotal=$(wc -l < "$OUT/recover_exp.txt")
rpass=$(paste -d'|' "$OUT/rt_got.txt" "$OUT/recover_exp.txt" | awk -F'|' '$1 == $2' | wc -l)
echo "sign -> ecrecover round trip: $rpass / $rtotal passed"
fail=0
if [ "$spass" -ne "$stotal" ] || [ "$rpass" -ne "$rtotal" ] || [ "$2" -ne 4 ]; then
    fail=1
fi
if ! diff -q "$OUT/got.txt" "$OUT/expected.txt" >/dev/null; then
    diff "$OUT/got.txt" "$OUT/expected.txt" | head -20
    fail=1
fi
if [ "$ppass" -ne "$ptotal" ] || [ "$tpass" -ne "$ttotal" ]; then
    fail=1
fi
exit $fail

