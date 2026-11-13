# Random X25519 vectors from the 'cryptography' package for
# drivers/x25519.tl. usage: vectors.py OUT COUNT SEED
# Writes OUT: public keys (x25519_base) and shared secrets for random
# scalars and peer keys, including peer u values with bit 255 set (which
# RFC 7748 masks).
import random, sys
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
from cryptography.hazmat.primitives import serialization as ser

out, count, seed = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
rng = random.Random(seed)
rb = lambda n: bytes(rng.getrandbits(8) for _ in range(n))
raw = dict(encoding=ser.Encoding.Raw, format=ser.PublicFormat.Raw)
lines = []
for i in range(count):
    k = rb(32)
    sk = X25519PrivateKey.from_private_bytes(k)
    lines.append('b %s %s' % (k.hex(), sk.public_key().public_bytes(**raw).hex()))
    peer = X25519PrivateKey.from_private_bytes(rb(32)).public_key().public_bytes(**raw)
    shared = sk.exchange(X25519PublicKey.from_public_bytes(peer))
    u = bytearray(peer)
    if i % 3 == 0:
        u[31] |= 0x80
    lines.append('x %s %s %s' % (k.hex(), bytes(u).hex(), shared.hex()))
open(out, 'w').write('\n'.join(lines) + '\n')
print(len(lines))
