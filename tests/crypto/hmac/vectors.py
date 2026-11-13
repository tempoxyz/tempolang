# Random HMAC-SHA256 / HKDF-SHA256 vectors from the 'cryptography' package
# for drivers/hmac.tl. usage: vectors.py OUT COUNT SEED
# Keys of 0..200 bytes (across the 64-byte block), messages across block
# boundaries, HKDF with empty and long salts and outputs up to 600 bytes.
import random, sys
from cryptography.hazmat.primitives import hashes, hmac
from cryptography.hazmat.primitives.kdf.hkdf import HKDF, HKDFExpand

out, count, seed = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
rng = random.Random(seed)
rb = lambda n: bytes(rng.getrandbits(8) for _ in range(n))
h = lambda b: b.hex() if b else '-'
klens = [0, 1, 31, 32, 33, 63, 64, 65, 100, 128, 200]
mlens = [0, 1, 55, 56, 63, 64, 65, 119, 120, 128, 1000]
lines = []
for i in range(count):
    key = rb(klens[i % len(klens)] if i < 2 * len(klens) else rng.randrange(0, 200))
    msg = rb(mlens[i % len(mlens)] if i < 2 * len(mlens) else rng.randrange(0, 400))
    m = hmac.HMAC(key, hashes.SHA256()); m.update(msg)
    lines.append('h %s %s %s' % (h(key), h(msg), m.finalize().hex()))
    salt, ikm, info = rb(rng.choice([0, 13, 32, 64, 80, 100])), rb(rng.randrange(1, 100)), rb(rng.choice([0, 10, 80]))
    l = rng.choice([1, 31, 32, 33, 42, 64, 82, rng.randrange(1, 600)])
    okm = HKDF(hashes.SHA256(), l, salt if salt else None, info).derive(ikm)
    lines.append('k %s %s %s %d %s' % (h(salt), ikm.hex(), h(info), l, okm.hex()))
    prk = rb(32)
    lines.append('e %s %s %d %s' % (prk.hex(), h(info), l, HKDFExpand(hashes.SHA256(), l, info).derive(prk).hex()))
open(out, 'w').write('\n'.join(lines) + '\n')
print(len(lines))
