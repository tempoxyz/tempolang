#!/bin/sh
# Builds the tl0 P-256 / WebAuthn driver, generates webauthn vectors
# (gen_vectors.py: serde_json clientDataJSON rules, authenticatorData flags, random end-to-end signatures, real Tempo WebAuthn approvals) and checks every line.
# Then the frozen tempo-agreed clientDataJSON corpus (frozen/corpus.txt).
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
# Frozen differential corpus: frozen/corpus.txt holds webauthn_fuzz.tl's
# clientDataJSON mutations as D lines whose verdicts tempo's own
# verify_webauthn_data_internal agreed with (tests/crypto/shim: shim webauthn
# frozen/corpus.txt). Check the generator still reproduces it, then judge it.
fz() {
    for i in 1 2 3 4 5; do
        "$TLC" build0 "$s/rt.tl" "$s/crypto/sha256.tl" "$s/crypto/p256.tl"             "$s/crypto/webauthn.tl" "$s/crypto/drivers/webauthn_fuzz.tl" -o "$OUT/wf" >/dev/null && return 0
        sleep 1
    done
    return 1
}
fz
n=$(grep -c '^D' "$here/frozen/corpus.txt")
"$OUT/wf" "$n" 1 > "$OUT/corpus.txt"
if ! cmp -s "$OUT/corpus.txt" "$here/frozen/corpus.txt"; then
    echo "webauthn frozen: webauthn_fuzz no longer reproduces frozen/corpus.txt (generator or verdict changed)"
    exit 1
fi
if ! "$OUT/p256" < "$here/frozen/corpus.txt" > "$OUT/fgot.txt"; then
    sed 's/^p256:/webauthn frozen:/' "$OUT/fgot.txt" | tail -21
    exit 1
fi
sed 's/^p256:/webauthn frozen (tempo-agreed corpus):/' "$OUT/fgot.txt"
