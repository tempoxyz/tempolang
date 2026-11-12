#!/usr/bin/env python3
# Vector generator for src-tl/crypto/drivers/keccak.tl: writes one message
# per line (hex) to OUT/msgs.txt and the expected "k <keccak256> s <sha3-256>"
# lines to OUT/expected.txt. Oracles: pycryptodome's Keccak (Ethereum
# keccak256) and hashlib's sha3_256 (OpenSSL, FIPS 202). published.txt pins
# vectors from the Keccak/NIST/Ethereum literature; they are checked against
# the oracles too.
import hashlib, os, random, sys
from Crypto.Hash import keccak

out = sys.argv[1]
n_random = int(sys.argv[2]) if len(sys.argv) > 2 else 300
rng = random.Random(0x6b656363616b)
msgs = []
# every length 0..299 (rate is 136), boundary lengths, then random ones
for L in list(range(0, 300)) + [407, 408, 409, 543, 544, 545, 1000, 4096, 65535]:
    msgs.append(bytes(rng.getrandbits(8) for _ in range(L)))
for _ in range(n_random):
    L = rng.randrange(0, 1500)
    msgs.append(bytes(rng.getrandbits(8) for _ in range(L)))
here = os.path.dirname(os.path.abspath(__file__))
pub = []
for line in open(os.path.join(here, "published.txt")):
    line = line.strip()
    if not line or line.startswith("#"):
        continue
    kind, msg, want = line.split()
    m = b"" if msg == "-" else (bytes.fromhex(msg[4:]) if msg.startswith("hex:") else msg.encode())
    pub.append((kind, m, want))
for kind, m, want in pub:
    k = keccak.new(digest_bits=256); k.update(m)
    got = k.hexdigest() if kind == "keccak256" else hashlib.sha3_256(m).hexdigest()
    assert got == want, (kind, m, got, want)
with open(os.path.join(out, "msgs.txt"), "w") as f, open(os.path.join(out, "expected.txt"), "w") as g:
    for m in [p[1] for p in pub] + msgs:
        k = keccak.new(digest_bits=256); k.update(m)
        f.write(m.hex() + "\n")
        g.write("k %s s %s\n" % (k.hexdigest(), hashlib.sha3_256(m).hexdigest()))
print(len(pub) + len(msgs))
