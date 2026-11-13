#!/bin/sh
# Regenerates the frozen vectors under tests/crypto/*/frozen/ that the
# Rust-free, Python-free drivers src-tl/tests/crypto_*.tl read (run by
# scripts/test.sh). Python is only the generator here: the same generators
# the shell runners call, at a small size and subsampled so the repository
# stays small. usage: tests/crypto/freeze.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
# pick IN OUT KEEP: copy the lines of IN whose 0-based index KEEP (a python
# expression over i, n and L = the line) accepts.
pick() {
  python3 - "$1" "$2" "$3" <<'PY'
import sys
src, dst, keep = sys.argv[1], sys.argv[2], sys.argv[3]
lines = open(src).read().split("\n")
if lines and lines[-1] == "":
    lines.pop()
n = len(lines)
with open(dst, "w") as f:
    for i, L in enumerate(lines):
        if eval(keep):
            f.write(L + "\n")
PY
}
# pick2 A B KEEP: the same index selection on two parallel files, in place.
pick2() {
  python3 - "$1" "$2" "$3" <<'PY'
import sys
a, b, keep = sys.argv[1], sys.argv[2], sys.argv[3]
la = open(a).read().split("\n")[:-1]
lb = open(b).read().split("\n")[:-1]
assert len(la) == len(lb), (a, b)
n = len(la)
idx = [i for i in range(n) if (lambda i, L: eval(keep))(i, la[i])]
open(a, "w").write("".join(la[i] + "\n" for i in idx))
open(b, "w").write("".join(lb[i] + "\n" for i in idx))
PY
}
fz() { mkdir -p "$here/$1/frozen"; echo "$here/$1/frozen"; }

# keccak: the published vectors, short and rate-boundary lengths, a sample.
d=$(fz keccak); mkdir -p "$t/k"
python3 "$here/keccak/vectors.py" "$t/k" 40 >/dev/null
pick2 "$t/k/msgs.txt" "$t/k/expected.txt" 'len(L) // 2 <= 8 or len(L) // 2 in (135, 136, 137, 271, 272, 273, 407, 408, 409, 543, 544, 545, 1000, 4096) or (i % 11 == 0 and len(L) < 1600) or i < 12'
cp "$t/k/msgs.txt" "$d/msgs.txt"; cp "$t/k/expected.txt" "$d/expected.txt"

# sha256: pinned vectors, block-boundary lengths, a sample.
d=$(fz sha256); mkdir -p "$t/s"
python3 "$here/sha256/vectors.py" "$t/s" >/dev/null
pick2 "$t/s/msgs.txt" "$t/s/expected.txt" 'len(L) // 2 <= 4 or len(L) // 2 in (55, 56, 57, 63, 64, 65, 119, 120, 447, 448, 449, 511, 512, 513, 1000) or (i % 9 == 0 and len(L) < 1600) or i < 6'
cp "$t/s/msgs.txt" "$d/msgs.txt"; cp "$t/s/expected.txt" "$d/expected.txt"

# sha512: pinned vectors, block-boundary lengths, a sample.
d=$(fz sha512); mkdir -p "$t/s5"
python3 "$here/sha512/vectors.py" "$t/s5" >/dev/null
pick2 "$t/s5/msgs.txt" "$t/s5/expected.txt" 'len(L) // 2 <= 4 or len(L) // 2 in (111, 112, 113, 127, 128, 129, 239, 240, 255, 256, 257) or (i % 9 == 0 and len(L) < 1600) or i < 6'
cp "$t/s5/msgs.txt" "$d/msgs.txt"; cp "$t/s5/expected.txt" "$d/expected.txt"

# ed25519: small mode (every RFC 8032, speccheck and edge case, every
# fourth Wycheproof case, a few random ones) plus commonware namespaces.
d=$(fz ed25519); mkdir -p "$t/ed"
python3 "$here/ed25519/vectors.py" "$t/ed" 8 1 >/dev/null 2>&1
python3 "$here/ed25519/ns_vectors.py" "$t/ed" 4 1 >/dev/null
cp "$t/ed/in.txt" "$d/in.txt"; cp "$t/ed/expected.txt" "$d/expected.txt"

# hooks: every fourth vector.
d=$(fz hooks); mkdir -p "$t/h"
python3 "$here/hooks/vectors.py" "$t/h" >/dev/null
pick2 "$t/h/vectors.txt" "$t/h/expected.txt" 'i % 4 == 0 or i < 8'
cp "$t/h/vectors.txt" "$d/vectors.txt"; cp "$t/h/expected.txt" "$d/expected.txt"

# secp256k1: ecrecover (published + random + invalid) and signing; the
# precompile and Tempo tx files are already committed and read in place.
d=$(fz secp256k1); mkdir -p "$t/e"
python3 "$here/secp256k1/gen_vectors.py" "$t/e" 24 1 >/dev/null
cp "$t/e/vectors.txt" "$d/vectors.txt"; cp "$t/e/expected.txt" "$d/expected.txt"
python3 "$here/secp256k1/gen_sign.py" "$t/e" 8 1 >/dev/null
cp "$t/e/sign_in.txt" "$d/sign_in.txt"; cp "$t/e/sign_exp.txt" "$d/sign_exp.txt"
# The round trip's input as run.sh builds it from the signatures (the
# expected ones: the sign check proves the driver's equal them).
paste -d' ' "$t/e/sign_in.txt" "$t/e/sign_exp.txt" | awk '$3 != "err" {print $2, substr($3, 1, 64), substr($3, 65, 64), substr($3, 129, 2) + 0}' > "$d/rt_in.txt"
cp "$t/e/recover_exp.txt" "$d/rt_exp.txt"

# p256: every sixth Wycheproof/random line, every Tempo approval.
d=$(fz p256)
python3 "$here/p256/gen_vectors.py" "$t/p.txt" 12 1 >/dev/null
nt=$(wc -l < "$here/p256/tempo_txs.txt")
pick "$t/p.txt" "$d/vectors.txt" "i % 6 == 0 or i >= n - $nt"

# webauthn: every other JSON/flag rule and random case, every Tempo approval.
d=$(fz webauthn)
python3 "$here/webauthn/gen_vectors.py" "$t/w.txt" 6 1 >/dev/null
nt=$(wc -l < "$here/webauthn/tempo_txs.txt")
pick "$t/w.txt" "$d/vectors.txt" "i % 2 == 0 or i >= n - $nt"

# bls: every stage at a small count (rfc9380_g1.txt is read in place).
d=$(fz bls)
for st in "fp 6" "tower 1" "curve 2" "pairing 1" "h2c 2" "minsig 1" "fr 6" "threshold 1"; do
  set -- $st
  python3 "$here/bls/vectors.py" $1 $2 11 > "$d/$1.txt"
done
# ripemd160, blake2f, bn254: the runners' generators at a small size
python3 "$here/ripemd160/vectors.py" "$(fz ripemd160)/random.txt" 40 7 >/dev/null
python3 "$here/blake2f/vectors.py" "$(fz blake2f)/random.txt" 40 7 >/dev/null
python3 "$here/bn254/vectors.py" "$(fz bn254)/random.txt" 12 13 >/dev/null
du -sh "$here"/*/frozen

