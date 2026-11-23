#!/bin/sh
# Datadir v2's parallel import (src-tl/store/v2_import.tl through the
# datadir tool built V2=1) against datadir v1's (the tool over eng.tl, whose
# roots tests/store/datadir.sh checks against Rust's): the same genesis
# (tests/store/vectors/tempo_dev.json) and TEMPOSB dump into both, the same
# state root. The dump has two big owners (D >= 1: partitions by hslot),
# every genesis account as a small owner (shared partitions), zero values,
# repeated keys and genesis slots repeated with larger and smaller values.
# Runs: default workers, one worker, three workers with 4-leaf buckets (deep
# tries), and slot preimages, whose dump-lines (every A and S line) must
# equal v1's byte for byte; then one put-lines block on v1 and v2 (the same
# root) and a reopen. The canaries (TL_V2_CANARY 1: a repeated key keeps its
# first value; 2: a bucket summary drops a leaf) must change the root.
# Usage: sh tests/store/v2_import.sh [PAIRS]   (pairs per big-owner block)
set -u
cd "$(dirname "$0")/../.."
R=$(pwd)
PAIRS=${1:-60000}
T=${TMPDIR:-/tmp}/tl-store-v2i.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
sh scripts/harness/build-datadir.sh "$T/dt1" > /dev/null 2>&1 || { echo "v2_import: v1 tool build FAILED"; exit 1; }
V2=1 sh scripts/harness/build-datadir.sh "$T/dt2" > /dev/null 2>&1 || { echo "v2_import: v2 tool build FAILED"; exit 1; }
sh src-tl/node/genesis.sh tests/store/vectors/tempo_dev.json - > "$T/g.lines" 2> /dev/null || { echo "v2_import: genesis FAILED"; exit 1; }
B0=0x20c0000000000000000000000000000000000000
B1=0x20c0000000000000000000000000000000000001
python3 -I tests/store/temposb_gen.py "$T/big.bin" $B0,$B1 "$PAIRS" --blocks-per-addr 3 --seed 7 --zero-every 13 --dup-every 7 || exit 1
ACCTS=$(sed -n 's/^A \(0x[0-9a-fA-F]*\) .*/\1/p' "$T/g.lines" | tr '\n' ',' | sed 's/,$//')
python3 -I tests/store/temposb_gen.py "$T/small.bin" "$ACCTS" 40 --seed 9 --dup-every 5 || exit 1
# genesis slots of the big owners again: even ones larger, odd ones smaller
python3 -I - "$T/g.lines" "$T/coll.bin" $B0 <<'EOF'
import struct, sys
lines, out, addr = sys.argv[1], sys.argv[2], sys.argv[3].lower()
pairs = []
for l in open(lines):
    f = l.split()
    if len(f) == 4 and f[0] == "S" and f[1].lower() == addr:
        s, v = bytes.fromhex(f[2]), int(f[3], 16)
        nv = min(v + 1, (1 << 256) - 1) if len(pairs) % 2 == 0 else max(v - 1, 1)
        pairs.append(s + nv.to_bytes(32, "big"))
with open(out, "wb") as o:
    o.write(b"TEMPOSB\0" + struct.pack(">HH", 1, 0) + bytes.fromhex(addr[2:]) + struct.pack(">Q", len(pairs)))
    o.write(b"".join(pairs))
EOF
cat "$T/big.bin" "$T/small.bin" "$T/coll.bin" > "$T/d.bin"
fail=0
root() { sed -n 's/.* root=\(0x[0-9a-f]*\).*/\1/p' | head -1; }
"$T/dt1" import "$T/a.kv" "$T/d.bin" < "$T/g.lines" > "$T/v1.out" 2>&1 || { echo "v2_import: v1 import FAILED"; cat "$T/v1.out"; exit 1; }
R1=$(root < "$T/v1.out")
E1=$(sed -n 's/.* entries=\([0-9]*\).*/\1/p' "$T/v1.out" | head -1)
echo "v2_import v1 root=$R1 entries=$E1"
run() {   # name env...
    name=$1; shift
    rm -f "$T/b.v2"
    env "$@" "$T/dt2" import "$T/b.v2" "$T/d.bin" < "$T/g.lines" > "$T/v2.out" 2>&1; rc=$?
    r2=$(root < "$T/v2.out")
    e2=$(sed -n 's/.* entries=\([0-9]*\).*/\1/p' "$T/v2.out" | head -1)
    m2=$("$T/dt2" meta "$T/b.v2" 2>&1 | root)
    if [ $rc -eq 0 ] && [ "$r2" = "$R1" ] && [ "$m2" = "$R1" ] && [ "$e2" = "$E1" ]; then
        echo "v2_import $name: ok ($(sed -n 's/.*seconds=\([0-9.]*\).*/\1/p' "$T/v2.out" | head -1) s)"
    else
        echo "v2_import $name: FAIL rc=$rc root=$r2 reopened=$m2 entries=$e2"; head -3 "$T/v2.out"; fail=1
    fi
}
run default
run w1 TL_V2_WORKERS=1
run w3_bucket4 TL_V2_WORKERS=3 TL_V2_BUCKET=4
run preimages TL_V2_PREIMAGES=1 TL_V2_WORKERS=2
"$T/dt1" dump-lines "$T/a.kv" > "$T/l1" 2>&1
"$T/dt2" dump-lines "$T/b.v2" > "$T/l2" 2>&1
if cmp -s "$T/l1" "$T/l2"; then echo "v2_import dump-lines: ok ($(wc -l < "$T/l1") lines)"; else echo "v2_import dump-lines: FAIL"; diff "$T/l1" "$T/l2" | head -5; fail=1; fi
# one more block through put-lines on both: slot writes, deletes, an account wipe
python3 -I - "$T/l1" > "$T/blk.lines" <<'EOF'
import random, sys
rng = random.Random(3)
s = [l.split() for l in open(sys.argv[1]) if l.startswith("S ")]
for f in rng.sample(s, 200):
    print("S", f[1], f[2], "%064x" % rng.randrange(1, 1 << 64))
for f in rng.sample(s, 50):
    print("S", f[1], f[2], "0" * 64)
for _ in range(100):
    print("S", s[0][1], "%064x" % rng.randrange(1 << 256), "%064x" % rng.randrange(1, 1 << 64))
EOF
"$T/dt1" put-lines "$T/a.kv" 1 < "$T/blk.lines" > "$T/p1.out" 2>&1
"$T/dt2" put-lines "$T/b.v2" 1 < "$T/blk.lines" > "$T/p2.out" 2>&1
P1=$("$T/dt1" meta "$T/a.kv" | root); P2=$("$T/dt2" meta "$T/b.v2" | root)
if [ -n "$P1" ] && [ "$P1" = "$P2" ] && [ "$P1" != "$R1" ]; then echo "v2_import put-lines: ok"; else echo "v2_import put-lines: FAIL v1=$P1 v2=$P2"; cat "$T/p2.out" | head -3; fail=1; fi
for c in 1 2; do
    rm -f "$T/b.v2"
    rc2=$(TL_V2_CANARY=$c TL_V2_BUCKET=8 "$T/dt2" import "$T/b.v2" "$T/d.bin" < "$T/g.lines" 2>&1 | root)
    if [ "$rc2" = "$R1" ]; then echo "v2_import canary $c NOT caught"; fail=1; else echo "v2_import canary $c caught"; fi
done
[ $fail -eq 0 ] && echo "v2_import PASS"
exit $fail
