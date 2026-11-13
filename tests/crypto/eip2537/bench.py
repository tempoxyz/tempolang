#!/usr/bin/env python3
# EIP-2537 MSM bench: child CPU time of the driver's bench op (0x30) for
# G1MSM / G2MSM at k = 1, 8, 128 (random subgroup points, random 32-byte
# scalars), minus a count-0 baseline run; min of REPS runs.
# Usage: tests/crypto/eip2537/bench.py DRIVER [REPS]
import sys, os, struct, random, resource, subprocess, tempfile
from py_ecc.optimized_bls12_381 import G1, G2, multiply, normalize, curve_order

def fp(v):
    return int(v).to_bytes(64, 'big')

def g1(pt):
    x, y = normalize(pt)
    return fp(x.n) + fp(y.n)

def g2(pt):
    x, y = normalize(pt)
    return fp(x.coeffs[0]) + fp(x.coeffs[1]) + fp(y.coeffs[0]) + fp(y.coeffs[1])

def rec(op, b1, b2, b3):
    return bytes([op, 1]) + struct.pack('>I', len(b1)) + b1 + struct.pack('>I', len(b2)) + b2 + struct.pack('>I', len(b3)) + b3

def cpu(driver, data):
    with tempfile.NamedTemporaryFile(delete=False) as f:
        f.write(data)
        path = f.name
    before = resource.getrusage(resource.RUSAGE_CHILDREN)
    with open(path, 'rb') as fin:
        r = subprocess.run([driver], stdin=fin, capture_output=True)
    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    os.unlink(path)
    if r.returncode != 0 or b'fail 0' not in r.stdout:
        sys.exit('bench: driver failed: %r' % r.stdout)
    return (after.ru_utime + after.ru_stime) - (before.ru_utime + before.ru_stime)

def main():
    driver = sys.argv[1]
    reps = int(sys.argv[2]) if len(sys.argv) > 2 else 3
    rnd = random.Random(2537)
    for name, op, gen, enc in (('G1MSM', 12, G1, g1), ('G2MSM', 14, G2, g2)):
        for k in (1, 8, 128):
            pts = [multiply(gen, rnd.randrange(1, curve_order)) for _ in range(k)]
            body = b''.join(enc(p) + rnd.randrange(1 << 256).to_bytes(32, 'big') for p in pts)
            n = max(1, 256 // k) if op == 12 else max(1, 128 // k)
            base = min(cpu(driver, rec(48, body, b'', bytes([op]) + struct.pack('>I', 0))) for _ in range(reps))
            t = min(cpu(driver, rec(48, body, b'', bytes([op]) + struct.pack('>I', n))) for _ in range(reps))
            dt = max(t - base, 1e-9)
            print('%s k=%d: %.1f ops/s (%d calls, %.3f s)' % (name, k, n / dt, n, dt))
            sys.stdout.flush()

main()
