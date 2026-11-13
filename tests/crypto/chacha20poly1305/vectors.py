# Random ChaCha20-Poly1305 vectors from the 'cryptography' package for
# drivers/chacha20poly1305.tl. usage: vectors.py OUT COUNT SEED
# Writes OUT: seal lines (round trip), tampered opens (must fail), raw
# ChaCha20 at random counters and Poly1305 over random lengths.
import random, sys
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms
from cryptography.hazmat.primitives.poly1305 import Poly1305

out, count, seed = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
rng = random.Random(seed)
rb = lambda n: bytes(rng.getrandbits(8) for _ in range(n))
h = lambda b: b.hex() if b else '-'
lens = [0, 1, 15, 16, 17, 31, 32, 33, 63, 64, 65, 127, 128, 129, 255, 256, 257, 1000]
lines = []
for i in range(count):
    key, nonce = rb(32), rb(12)
    n = lens[i] if i < len(lens) else rng.randrange(0, 600)
    an = rng.choice([0, 0, 1, 12, 16, 17, rng.randrange(0, 80)])
    pt, aad = rb(n), rb(an)
    ct = ChaCha20Poly1305(key).encrypt(nonce, pt, aad)
    lines.append('s %s %s %s %s %s' % (key.hex(), nonce.hex(), h(aad), h(pt), ct.hex()))
    bad = bytearray(ct)
    which = rng.randrange(3) if an else rng.randrange(2)
    if which == 0:
        bad[rng.randrange(len(bad))] ^= 1 << rng.randrange(8)
        lines.append('o %s %s %s %s fail' % (key.hex(), nonce.hex(), h(aad), bad.hex()))
    elif which == 1:
        bad[-1 - rng.randrange(16)] ^= 0x80
        lines.append('o %s %s %s %s fail' % (key.hex(), nonce.hex(), h(aad), bad.hex()))
    else:
        a2 = bytearray(aad); a2[rng.randrange(an)] ^= 4
        lines.append('o %s %s %s %s fail' % (key.hex(), nonce.hex(), bytes(a2).hex(), ct.hex()))
    lines.append('o %s %s %s %s %s' % (key.hex(), nonce.hex(), h(aad), ct.hex(), h(pt)))
    ctr = rng.choice([0, 1, rng.randrange(1 << 31), (1 << 32) - 20])
    m = rb(rng.randrange(1, 700))
    enc = Cipher(algorithms.ChaCha20(key, ctr.to_bytes(4, 'little') + nonce), None).encryptor().update(m)
    lines.append('c %s %s %d %s %s' % (key.hex(), nonce.hex(), ctr, m.hex(), enc.hex()))
    pk = rb(32)
    mm = rb(lens[i] if i < len(lens) else rng.randrange(0, 300))
    lines.append('p %s %s %s' % (pk.hex(), h(mm), Poly1305.generate_tag(pk, mm).hex()))
open(out, 'w').write('\n'.join(lines) + '\n')
print(len(lines))
