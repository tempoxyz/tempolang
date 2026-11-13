#!/bin/sh
# Builds the tl0 P-256 / WebAuthn driver, generates webauthn vectors
# (gen_vectors.py: serde_json clientDataJSON rules, authenticatorData flags, random end-to-end signatures, real Tempo WebAuthn approvals) and checks every line.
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
python3 "$here/gen_vectors.py" "$OUT/vectors.txt" "${2:-60}" "${3:-1}" >/dev/null
if ! "$OUT/p256" < "$OUT/vectors.txt" > "$OUT/got.txt"; then
    sed 's/^p256:/webauthn:/' "$OUT/got.txt" | tail -21
    exit 1
fi
sed 's/^p256:/webauthn vectors:/' "$OUT/got.txt"
