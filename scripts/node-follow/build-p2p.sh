#!/bin/sh
# Builds net/p2p_fetch.tl (scripts/node-follow/p2p.sh's block source) with the seed.
# usage: scripts/node-follow/build-p2p.sh <tl0c> <out binary>   (from anywhere)
set -eu
S=$(cd "$(dirname "$0")/../../src-tl" && pwd)
T=$(mktemp); trap 'rm -f "$T"' EXIT
for f in rt.tl lib/mem.tl sys.tl rlp.tl crypto/sha256.tl crypto/hmac_sha256.tl crypto/aes.tl crypto/aes_ctr.tl \
  crypto/keccak.tl crypto/keccak_f.tl crypto/keccak_stream.tl crypto/secp256k1.tl crypto/secp256k1_sign.tl \
  crypto/secp256k1_ecdh.tl net/sock.tl net/args.tl net/ecies.tl net/rlpx.tl net/snappy.tl net/forkid.tl \
  net/devp2p.tl net/p2p_fetch.tl; do
  cat "$S/$f"; printf '\n\034'
done > "$T"
"$1" build0 < "$T" > "$2"
chmod +x "$2"
echo "built $2"
