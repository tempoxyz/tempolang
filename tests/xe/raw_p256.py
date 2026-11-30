#!/usr/bin/env python3
# tests/xe/raw_send.sh's Tempo (0x76) transactions signed by a P-256 key,
# as a passkey would: a plain P256 signature (type 0x01, pre_hash false) or
# a WebAuthn one (type 0x02: authenticatorData || clientDataJSON, its
# challenge the signing hash). The key is drawn from <seed>; its address is
# keccak256(x || y)[12..] (Tempo's derive_p256_address). keccak256 comes
# from cast (Foundry); P-256 from python3's cryptography.
#   raw_p256.py addr <seed>
#   raw_p256.py tx <seed> p256|webauthn <chain> <nonce> <gas> <max fee>
#       <token> <fee token> <to> <calls>
#   raw_p256.py tx <secp256k1 key> k1|k1memo <chain> ... (the same): a 0x76
#       from a secp256k1 sender (its 65-byte r || s || v signature, no
#       type byte, from cast wallet sign); k1memo's calls are
#       transferWithMemo(to, 1 + i, memo)
# tx prints 0x76 || rlp([chain, 0, max fee, gas, calls x [token, 0,
# transfer(to, 1 + i)], [], 0, nonce, none, none, fee token, no fee payer,
# [], signature]), signed over keccak256 of the same without the signature
# (s made low, as Tempo requires).
import base64, hashlib, subprocess, sys
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import Prehashed, decode_dss_signature

N = 0xFFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551

def keccak(b):
    return bytes.fromhex(subprocess.check_output(["cast", "keccak", "0x" + b.hex()], text=True).strip()[2:])

def rlp(x):
    if isinstance(x, list):
        p = b"".join(rlp(i) for i in x)
        return hdr(0xc0, len(p)) + p
    if isinstance(x, int):
        x = x.to_bytes((x.bit_length() + 7) // 8, "big") if x else b""
    if len(x) == 1 and x[0] < 0x80:
        return x
    return hdr(0x80, len(x)) + x

def hdr(base, n):
    if n < 56:
        return bytes([base + n])
    l = n.to_bytes((n.bit_length() + 7) // 8, "big")
    return bytes([base + 55 + len(l)]) + l

def key(seed):
    d = int.from_bytes(hashlib.sha256(b"tl-xe-raw-p256:" + seed.encode()).digest(), "big") % (N - 1) + 1
    k = ec.derive_private_key(d, ec.SECP256R1())
    pn = k.public_key().public_numbers()
    return k, pn.x.to_bytes(32, "big"), pn.y.to_bytes(32, "big")

def addr(seed):
    _, x, y = key(seed)
    return keccak(x + y)[12:]

def sign(k, digest):
    r, s = decode_dss_signature(k.sign(digest, ec.ECDSA(Prehashed(hashes.SHA256()))))
    if s > N // 2:
        s = N - s
    return r.to_bytes(32, "big") + s.to_bytes(32, "big")

def h20(a):
    return bytes.fromhex(a[2:] if a.startswith("0x") else a)

def main():
    a = sys.argv[1:]
    if a[0] == "addr":
        print("0x" + addr(a[1]).hex())
        return
    seed, kind, chain, nonce, gas, maxfee = a[1], a[2], int(a[3]), int(a[4]), int(a[5]), int(a[6])
    tok, ftok, to, ncalls = h20(a[7]), h20(a[8]), h20(a[9]), int(a[10])
    if kind == "k1memo":
        calls = [[tok, 0, bytes.fromhex("95777d59") + b"\0" * 12 + to + (1 + i).to_bytes(32, "big") + hashlib.sha256(b"memo:%d" % i).digest()] for i in range(ncalls)]
    else:
        calls = [[tok, 0, bytes.fromhex("a9059cbb") + b"\0" * 12 + to + (1 + i).to_bytes(32, "big")] for i in range(ncalls)]
    fields = [chain, 0, maxfee, gas, calls, [], 0, nonce, 0, 0, ftok, b"", []]
    # the fee payer slot is 0x80 (an empty string); the rest as node_load
    # writes them (valid_before and valid_after 0: none)
    h = keccak(b"\x76" + rlp(fields))
    if kind in ("k1", "k1memo"):
        out = subprocess.check_output(["cast", "wallet", "sign", "--no-hash", "--private-key", seed, "0x" + h.hex()], text=True).strip()
        sig = bytes.fromhex(out[2:])
        if len(sig) != 65:
            sys.exit("cast wallet sign gave %d bytes" % len(sig))
        print("0x76" + rlp(fields + [sig]).hex())
        return
    k, x, y = key(seed)
    if kind == "p256":
        sig = b"\x01" + sign(k, h) + x + y + b"\x00"
    else:
        ad = hashlib.sha256(b"localhost").digest() + b"\x05" + b"\0\0\0\0"
        ch = base64.urlsafe_b64encode(h).rstrip(b"=")
        cd = b'{"type":"webauthn.get","challenge":"' + ch + b'","origin":"http://localhost","crossOrigin":false}'
        sig = b"\x02" + ad + cd + sign(k, hashlib.sha256(ad + hashlib.sha256(cd).digest()).digest()) + x + y
    print("0x76" + rlp(fields + [sig]).hex())

main()
