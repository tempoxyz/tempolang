#!/usr/bin/env python3
# The Nonce precompile's WAL (TL_D3_NDB=1, store/ndb_log.tl ndbw_log):
# its records walked from the ring's start (each at a 4096-byte boundary:
# magic, seq, block, epoch, ops, bytes, flags), counted: blocks that
# destroyed the precompile and wrote it again (flags bit 0, ops > 0) and
# blocks that destroyed it and wrote nothing after (flags bit 0, ops 0).
# Prints "ndb wal: records R, destroy-then-write W, destroy-then-close C".
# Usage: ndb_wal_wipes.py <datadir>.ndbw
import mmap
import struct
import sys

MAGIC = 0x3157424E4F4E4C54
path = sys.argv[1]
recs = {}
with open(path, "rb") as f:
    data = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
    off = 0
    n = len(data)
    while off + 128 <= n:
        mg, seq, blk, ep, ops, tot, flags = struct.unpack_from("<7Q", data, off)
        if mg == MAGIC and tot >= 4096 and tot % 4096 == 0:
            recs[seq] = (blk, ops, flags)
            off += tot
        else:
            off += 4096
    data.close()
w = sum(1 for b, o, fl in recs.values() if fl & 1 and o > 0)
c = sum(1 for b, o, fl in recs.values() if fl & 1 and o == 0)
print("ndb wal: records %d, destroy-then-write %d, destroy-then-close %d" % (len(recs), w, c))
