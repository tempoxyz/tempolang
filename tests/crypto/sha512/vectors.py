#!/usr/bin/env python3
# Vector generator for the SHA-512 driver (test data only):
# OUT/msgs.txt (hex per line) and OUT/expected.txt (digest per line), from
# hashlib (OpenSSL) plus the FIPS 180-4 examples pinned below.
import hashlib, os, random, sys
out = sys.argv[1]
rng = random.Random(0x5a512)
pinned = [
    (b"", "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e"),
    (b"abc", "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"),
    (b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
     "204a8fc6dda82f0a0ced7beb8e08a41657c16ef468b228a8279be331a703c33596fd15c13b1b07f9aa1d3bea57789ca031ad85c7a71dd70354ec631238ca3445"),
    (b"abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu",
     "8e959b75dae313da8cf4f72814fc143f8f7779c6eb9f7fa17299aeadb6889018501d289e4900f7e4331b99dec4b5433ac7d329eeb6dd26545e96e55b874be909"),
]
msgs = [m for m, _ in pinned]
for m, want in pinned:
    assert hashlib.sha512(m).hexdigest() == want, m
lens = list(range(0, 261)) + [111, 112, 113, 127, 128, 129, 239, 240, 255, 256, 257]
for L in lens:
    msgs.append(bytes(rng.getrandbits(8) for _ in range(L)))
for _ in range(100):
    msgs.append(bytes(rng.getrandbits(8) for _ in range(rng.randrange(0, 3000))))
with open(os.path.join(out, "msgs.txt"), "w") as f, open(os.path.join(out, "expected.txt"), "w") as g:
    for m in msgs:
        f.write(m.hex() + "\n")
        g.write(hashlib.sha512(m).hexdigest() + "\n")
print(len(msgs))
