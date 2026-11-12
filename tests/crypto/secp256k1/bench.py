#!/usr/bin/env python3
"""Throughput: ecrecover/s of the tl0 driver vs coincurve on the same
valid vectors. usage: bench.py DRIVER [N]"""
import os, random, resource, subprocess, sys, time
import coincurve

drv = sys.argv[1]
n = int(sys.argv[2]) if len(sys.argv) > 2 else 200
rng = random.Random(7)
lines, sigs = [], []
for _ in range(n):
    key = coincurve.PrivateKey(rng.getrandbits(256).to_bytes(32, "big"))
    h = rng.getrandbits(256).to_bytes(32, "big")
    sig = key.sign_recoverable(h, hasher=None)
    sigs.append((sig, h))
    lines.append("%s %s %s %d" % (h.hex(), sig[:32].hex(), sig[32:64].hex(), sig[64]))
data = ("\n".join(lines) + "\n").encode()
# CPU time (user + sys of the child): the machine is shared and loaded.
r0 = resource.getrusage(resource.RUSAGE_CHILDREN)
out = subprocess.run([drv], input=data, capture_output=True, check=True).stdout
r1 = resource.getrusage(resource.RUSAGE_CHILDREN)
t_tl = (r1.ru_utime + r1.ru_stime) - (r0.ru_utime + r0.ru_stime)
assert out.count(b"fail") == 0
t = time.process_time()
reps = 20
for _ in range(reps):
    for sig, h in sigs:
        coincurve.PublicKey.from_signature_and_message(sig, h, hasher=None).format(compressed=False)
t_cc = (time.process_time() - t) / reps
print("tl0 %.1f ecrecover/s CPU (%d in %.3fs, incl. process start)" % (n / t_tl, n, t_tl))
print("coincurve %.1f ecrecover/s CPU" % (n / t_cc))
print("ratio %.1fx" % ((n / t_cc) / (n / t_tl)))
