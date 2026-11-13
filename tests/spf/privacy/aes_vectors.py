#!/usr/bin/env python3
"""AES and AES-GCM vectors for the privacy crypto lane, from 'cryptography'.

usage: vectors.py OUT COUNT SEED
Writes e (AES block), s (GCM seal/open), o (GCM open, tampered -> fail) and
z (zpc_aes_gcm_decrypt, AES-256) lines for src-tl/spf/drivers/privacy_crypto.tl.
The published vectors (FIPS-197 C.1/C.3, McGrew-Viega GCM test cases 1-4 and
13-16) are checked against 'cryptography' here before they are written.
"""
import random, sys
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

def h(b):
    return b.hex() if b else "-"

def ecb(k, p):
    e = Cipher(algorithms.AES(k), modes.ECB()).encryptor()
    return e.update(p) + e.finalize()

def seal(k, n, a, p):
    r = AESGCM(k).encrypt(n, p, a if a else None)
    return r[:-16], r[-16:]

X = bytes.fromhex
GCM_PUBLISHED = [
    # (K, IV, P, A, C, T): McGrew-Viega test cases 1-4, 13-16
    ("00000000000000000000000000000000", "000000000000000000000000", "", "", "", "58e2fccefa7e3061367f1d57a4e7455a"),
    ("00000000000000000000000000000000", "000000000000000000000000", "00000000000000000000000000000000", "", "0388dace60b6a392f328c2b971b2fe78", "ab6e47d42cec13bdf53a67b21257bddf"),
    ("feffe9928665731c6d6a8f9467308308", "cafebabefacedbaddecaf888",
     "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b391aafd255",
     "", "42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091473f5985",
     "4d5c2af327cd64a62cf35abd2ba6fab4"),
    ("feffe9928665731c6d6a8f9467308308", "cafebabefacedbaddecaf888",
     "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39",
     "feedfacedeadbeeffeedfacedeadbeefabaddad2",
     "42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091",
     "5bc94fbc3221a5db94fae95ae7121a47"),
    ("0000000000000000000000000000000000000000000000000000000000000000", "000000000000000000000000", "", "", "", "530f8afbc74536b9a963b4f1c4cb738b"),
    ("0000000000000000000000000000000000000000000000000000000000000000", "000000000000000000000000", "00000000000000000000000000000000", "", "cea7403d4d606b6e074ec5d3baf39d18", "d0d1c8a799996bf0265b98b5d48ab919"),
    ("feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308", "cafebabefacedbaddecaf888",
     "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b391aafd255",
     "", "522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662898015ad",
     "b094dac5d93471bdec1a502270e3cc6c"),
    ("feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308", "cafebabefacedbaddecaf888",
     "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39",
     "feedfacedeadbeeffeedfacedeadbeefabaddad2",
     "522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662",
     "76fc6ece0f4e1768cddf8853bb2d551b"),
]

def main():
    out, count, seed = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
    rnd = random.Random(seed)
    rb = lambda n: bytes(rnd.getrandbits(8) for _ in range(n))
    lines = ["# published: FIPS-197 C.1, C.3; McGrew-Viega GCM 1-4, 13-16"]
    for k, p, c in [("000102030405060708090a0b0c0d0e0f", "00112233445566778899aabbccddeeff", "69c4e0d86a7b0430d8cdb78070b4c55a"),
                    ("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f", "00112233445566778899aabbccddeeff", "8ea2b7ca516745bfeafc49904b496089")]:
        assert ecb(X(k), X(p)).hex() == c
        lines.append(f"e {k} {p} {c}")
    for k, n, p, a, c, t in GCM_PUBLISHED:
        cc, tt = seal(X(k), X(n), X(a), X(p))
        assert (cc.hex(), tt.hex()) == (c, t), (k, n)
        lines.append(f"s {k} {n} {a or '-'} {p or '-'} {c or '-'} {t}")
    lines.append(f"# random, seed {seed}")
    for i in range(count):
        kn = rnd.choice([16, 32])
        k = rb(kn)
        p = rb(16)
        lines.append(f"e {h(k)} {h(p)} {h(ecb(k, p))}")
        n = rb(12)
        pl = rnd.choice([0, 1, 15, 16, 17, 31, 32, 33, 52, 63, 64, 65, 100, 128, 129, 200, rnd.randrange(0, 600)])
        al = rnd.choice([0, 0, 1, 13, 16, 20, 32, rnd.randrange(0, 100)])
        p, a = rb(pl), rb(al)
        c, t = seal(k, n, a, p)
        lines.append(f"s {h(k)} {h(n)} {h(a)} {h(p)} {h(c)} {h(t)}")
        lines.append(f"o {h(k)} {h(n)} {h(a)} {h(c)} {h(t)} {h(p)}")
        # tamper one of: ciphertext bit, tag bit, aad bit, nonce, key
        what = rnd.randrange(5)
        k2, n2, a2, c2, t2 = bytearray(k), bytearray(n), bytearray(a), bytearray(c), bytearray(t)
        if what == 0 and c2:
            c2[rnd.randrange(len(c2))] ^= 1 << rnd.randrange(8)
        elif what == 1 or (what == 0 and not c2) or (what == 2 and not a2):
            t2[rnd.randrange(16)] ^= 1 << rnd.randrange(8)
        elif what == 2:
            a2[rnd.randrange(len(a2))] ^= 1 << rnd.randrange(8)
        elif what == 3:
            n2[rnd.randrange(12)] ^= 1 << rnd.randrange(8)
        else:
            k2[rnd.randrange(kn)] ^= 1 << rnd.randrange(8)
        lines.append(f"o {h(bytes(k2))} {h(bytes(n2))} {h(bytes(a2))} {h(bytes(c2))} {h(bytes(t2))} fail")
        if kn == 32:
            lines.append(f"z {h(k)} {h(n)} {h(a)} {h(c)} {h(t)} {h(p)}")
            lines.append(f"z {h(bytes(k2))} {h(bytes(n2))} {h(bytes(a2))} {h(bytes(c2))} {h(bytes(t2))} fail")
        else:
            # an AES-128 key is never accepted by the AES-256 entry point
            lines.append(f"z {h(k)} {h(n)} {h(a)} {h(c)} {h(t)} fail")
    with open(out, "w") as f:
        f.write("\n".join(lines) + "\n")

main()
