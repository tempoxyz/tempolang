#!/usr/bin/env python3
# Throughput (child CPU time) of the tl0 BLS12-381 driver's bench ops,
# against py_ecc for reference.
import sys, time, subprocess, random, hashlib, resource
sys.path.insert(0, __import__('os').path.dirname(__file__))
from vectors import *
from vectors import _pairing
exe = sys.argv[1]
random.seed(5)
def cpu():
    u = resource.getrusage(resource.RUSAGE_CHILDREN); return u.ru_utime + u.ru_stime
def run(op, n, toks, pre=''):
    s = '%x %x ' % (op, n) + pre + ' '.join(h(t) for t in toks) + '\n'
    t = cpu(); subprocess.run([exe], input=s.encode(), capture_output=True, check=True)
    return cpu() - t
base = min(run(0x40, 0, [1, 2]) for _ in range(3))
def rate(op, n, toks, pre=''): return n / max(run(op, n, toks, pre) - base, 1e-9)
P, Q = rnd_pt(G1), rnd_pt(G2)
k = random.randrange(r)
sk = 12345; Hm = hash_to_G1(b'm', DST, hashlib.sha256)
zs = compress_G1(multiply(Hm, sk)); z1, z2 = compress_G2(multiply(G2, sk))
msg = b'tempo block 0000000000000000000000000000000000000000000000000000'
zp = compress_G1(multiply(hash_to_G1(msg, DST_POP, hashlib.sha256), sk))
res = {}
res['tl0 fp_mul/s'] = rate(0x40, 400000, [rnd(), rnd()])
res['tl0 fp_sqr/s'] = rate(0x46, 400000, [rnd()])
res['tl0 fp2_mul/s'] = rate(0x4a, 200000, [rnd() for _ in range(12)])
res['tl0 fp12_mul/s'] = rate(0x47, 20000, [rnd() for _ in range(12)])
res['tl0 cyc_sqr/s'] = rate(0x48, 20000, [rnd() for _ in range(12)])
res['tl0 fp12_mul_line/s'] = rate(0x49, 20000, [rnd() for _ in range(12)])
res['tl0 g1_ct_mul/s'] = rate(0x43, 20, aff1(P)[:2] + [k])
res['tl0 pairing/s'] = rate(0x41, 10, aff1(P)[:2] + aff2(Q)[:4])
res['tl0 minsig_verify(H given)/s'] = rate(0x42, 6, [zs, z1, z2] + aff1(Hm)[:2])
res['tl0 minsig_verify(cold key, H given)/s'] = rate(0x4b, 6, [zs, z1, z2] + aff1(Hm)[:2])
res['tl0 hash_to_g1/s'] = rate(0x44, 20, [], bx(msg) + ' ')
res['tl0 minsig_verify_msg/s'] = rate(0x45, 6, [zp, z1, z2], bx(msg) + ' ')
a, b = FQ(rnd()), FQ(rnd())
t = time.process_time()
for _ in range(200000): a * b
res['py_ecc fp_mul/s'] = 200000 / (time.process_time() - t)
t = time.process_time(); multiply(P, k); res['py_ecc g1_mul/s'] = 1 / (time.process_time() - t)
t = time.process_time(); _pairing(Q, P); _pairing(Q, P); res['py_ecc pairing/s'] = 2 / (time.process_time() - t)
for k2, v in res.items(): print('%s %.2f' % (k2, v))

