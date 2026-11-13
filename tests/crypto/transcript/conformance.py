# Cross-checks vectors.py's Transcript port against commonware itself: it
# recomputes the conformance logs of cryptography/src/transcript.rs's
# TranscriptV0Ops / TranscriptV1Ops (4096 seeds each: summaries, forks,
# resume, noise read as u32 / u64 / bytes, shuffle, sample, Ed25519
# signatures over summaries) and compares their SHA-256 with the hashes
# committed in cryptography/conformance.toml at monorepo v2026.10.0.
# Needs 'blake3' and 'cryptography'. usage: conformance.py
import hashlib, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from vectors import T
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms

EXPECTED = {0: '9115bb89c941947d7bfabb3c67b7812c842c3ab8be196a61e3378a873e2e5837',
            1: '8b67a5feb9019c290bb51a632a042cf302a66eb16f69a91c45f599602ce27fcf'}
M64 = (1 << 64) - 1

class Rng:
    """transcript.rs's noise Rng: the XOF stream read in order."""
    def __init__(s, t, label):
        s.t, s.label, s.pos = t, label, 0
    def take(s, n):
        out = s.t.noise(s.label, n, s.pos)
        s.pos += n
        return out
    def u32(s):
        return int.from_bytes(s.take(4), 'little')
    def u64(s):
        return int.from_bytes(s.take(8), 'little')

def sample(rng, bound):
    zone = bound * (M64 // bound)
    while True:
        v = rng.u64()
        if v < zone:
            return v % bound

def from_seed(seed):
    # ChaCha20Rng::seed_from_u64 (rand_core 0.10: PCG32 fills the key), then
    # SigningKey::new takes the first 32 keystream bytes
    st, key = seed, b''
    for _ in range(8):
        st = (st * 0x5851F42D4C957F2D + 0xA17654E46FBE17F3) & M64
        x = (((st >> 18) ^ st) >> 27) & 0xffffffff
        r = st >> 59
        key += (((x >> r) | (x << (32 - r))) & 0xffffffff).to_bytes(4, 'little')
    ks = Cipher(algorithms.ChaCha20(key, bytes(16)), None).encryptor().update(bytes(32))
    return Ed25519PrivateKey.from_private_bytes(ks)

def sign(sk, summary):
    return sk.sign(b'\x00' + summary)      # union_unique(b"", msg)

def ops(seed, ver):
    sb = seed.to_bytes(8, 'little')
    ns = sb[:seed % 8 + 1]
    data = bytes(((seed & 255) + 3 * i) & 255 for i in range(seed % 256))
    sp = len(data) // 2
    t = T.new(ns, ver).append(data[:sp]).commit(data[sp:])
    log = t.summarize()
    log += T.new(ns, ver).commit(data[:sp]).commit(data[sp:]).summarize()
    log += T.new(ns, ver).append(data).commit(b'').summarize()
    log += T.resume(t.summarize(), ver).summarize()
    log += t.fork(b'left').summarize() + t.fork(b'right').summarize()
    rng = Rng(t, b'noise')
    log += rng.u32().to_bytes(4, 'big') + rng.u64().to_bytes(8, 'big')
    log += rng.take(31) + rng.take(49)
    idx = list(range(seed % 100))
    rng = Rng(t, b'shuffle')
    for i in range(len(idx) - 1, 0, -1):
        j = sample(rng, i + 1)
        idx[i], idx[j] = idx[j], idx[i]
    for x in idx:
        log += x.to_bytes(4, 'big')
    log += sample(Rng(t, b'sample'), seed | 1).to_bytes(8, 'big')
    sk = from_seed(seed)
    s = t.summarize()
    log += sign(sk, s) + sign(sk, s) + b'\x01\x01' + b'\x01\x01' + b'\x01\x01'
    p = T.new(ns, ver).append(data)
    log += p.summarize() + p.fork(b'pending fork').summarize() + p.noise(b'pending noise', 37)
    log += sign(sk, p.summarize()) + b'\x01'
    return log

def main():
    ok = True
    for ver in (0, 1):
        h = hashlib.sha256()
        for seed in range(4096):
            log = ops(seed, ver)
            h.update(len(log).to_bytes(8, 'little') + log)
        got = h.hexdigest()
        good = got == EXPECTED[ver]
        ok &= good
        print('TranscriptV%dOps: %s %s' % (ver, 'match' if good else 'MISMATCH', got))
    sys.exit(0 if ok else 1)

if __name__ == '__main__':
    main()
