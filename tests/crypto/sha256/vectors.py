#!/usr/bin/env python3
# Vector generator for src-tl/crypto/drivers/sha256.tl (test data only):
# OUT/msgs.txt (hex per line) and OUT/expected.txt (digest per line), from
# hashlib (OpenSSL) plus the FIPS 180-4 examples pinned below.
import hashlib, os, random, sys
out = sys.argv[1]
rng = random.Random(0x5a256)
pinned = [
    (b"", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
    (b"abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
    (b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
     "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"),
]
msgs = [m for m, _ in pinned]
for m, want in pinned:
    assert hashlib.sha256(m).hexdigest() == want
for L in list(range(0, 200)) + [447, 448, 449, 511, 512, 513, 1000, 4096]:
    msgs.append(bytes(rng.getrandbits(8) for _ in range(L)))
for _ in range(100):
    msgs.append(bytes(rng.getrandbits(8) for _ in range(rng.randrange(0, 1500))))
with open(os.path.join(out, "msgs.txt"), "w") as f, open(os.path.join(out, "expected.txt"), "w") as g:
    for m in msgs:
        f.write(m.hex() + "\n")
        g.write(hashlib.sha256(m).hexdigest() + "\n")
print(len(msgs))
