#!/bin/sh
# Builds the tl0 P-256 / WebAuthn driver, generates p256 vectors
# (gen_vectors.py: Wycheproof secp256r1 sha256 P1363 + DER, random cryptography signatures and invalid variants, real Tempo P256 approvals; plus EIP-7951 P256VERIFY precompile lines from geth p256Verify.json, the EIP test vectors, Wycheproof with high s valid and edge cases) and checks every line. Speed: bench.py DRIVER [N].
# usage: run.sh [TLC] [N_RANDOM] [SEED]
set -e
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
TLC=${1:-$root/tests/crypto/tlc.sh}
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
s="$root/src-tl"
build() {
    for i in 1 2 3 4 5; do
        "$TLC" build0 "$s/rt.tl" "$s/crypto/sha256.tl" "$s/crypto/p256.tl" \
            "$s/crypto/webauthn.tl" "$s/crypto/drivers/p256.tl" -o "$OUT/p256" >/dev/null && return 0
        sleep 1
    done
    return 1
}
build
python3 "$here/gen_vectors.py" "$OUT/vectors.txt" "${2:-200}" "${3:-1}" >/dev/null
if ! "$OUT/p256" < "$OUT/vectors.txt" > "$OUT/got.txt"; then
    sed 's/^p256:/p256:/' "$OUT/got.txt" | tail -21
    exit 1
fi
sed 's/^p256:/p256 vectors:/' "$OUT/got.txt"
