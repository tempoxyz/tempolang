#!/bin/sh
# Keccak-256 / SHA3-256 vectors and throughput for src-tl/crypto/keccak.tl.
# usage: tests/crypto/keccak/run.sh [TLC] [N_RANDOM] [BENCH_MIB]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
nrand=${2:-300}
mib=${3:-32}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
"$tlc" build0 rt.tl crypto/keccak.tl crypto/keccak_f.tl crypto/drivers/keccak.tl -o "$out/keccak" >/dev/null
n=$(python3 "$here/vectors.py" "$out" "$nrand")
"$out/keccak" < "$out/msgs.txt" > "$out/got.txt" || { echo "keccak: driver exit $?"; exit 1; }
if ! cmp -s "$out/got.txt" "$out/expected.txt"; then
  diff "$out/got.txt" "$out/expected.txt" | head -5
  echo "keccak: FAIL"
  exit 1
fi
echo "keccak: $n vectors pass (keccak256 + sha3-256; fast and reference permutations, arena and buffer paths agree)"
# Throughput in CPU time (user + sys of the process), so a loaded machine
# skews it less than wall time.
python3 - "$out/keccak" "$mib" <<'PY'
import resource, subprocess, sys, time
from Crypto.Hash import keccak
exe, mib = sys.argv[1], int(sys.argv[2])
def cpu(args):
    a = resource.getrusage(resource.RUSAGE_CHILDREN)
    subprocess.run(args, stdout=subprocess.DEVNULL, check=True)
    b = resource.getrusage(resource.RUSAGE_CHILDREN)
    return (b.ru_utime - a.ru_utime) + (b.ru_stime - a.ru_stime)
fast = max(mib / cpu([exe, "bench", str(mib)]) for _ in range(3))
ref = 4 / cpu([exe, "ref", "4"])
small = max(200000 / cpu([exe, "small", "200000"]) for _ in range(3))
buf = bytes(range(256)) * 4096
best = 0
for _ in range(3):
    t = time.process_time()
    for _ in range(mib):
        keccak.new(digest_bits=256, data=buf).digest()
    best = max(best, mib / (time.process_time() - t))
t = time.process_time()
d = bytes(64)
for _ in range(200000):
    d = keccak.new(digest_bits=256, data=d[:32] + d[:32]).digest()
small_ref = 200000 / (time.process_time() - t)
print("keccak 64-byte hashes/s (CPU time): tl0 %.0f, pycryptodome %.0f (python call overhead included)" % (small, small_ref))
print("keccak MiB/s (CPU time, best of 3): tl0 fast %.1f, tl0 reference permutation %.1f, pycryptodome C %.1f" % (fast, ref, best))
PY
