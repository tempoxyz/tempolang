#!/usr/bin/env python3
# biohist.py BIO DEV TXS: "metric value" lines from biohist.sh's output BIO
# over the phase (load.sh LOAD_BIOHIST=1), for the data device DEV (an md
# array counts at its member disks, as diskio.py) and the phase's TXS
# included transactions:
#   bio_r_ios, bio_r_ops_tx, bio_r_b_tx  device read requests, per transaction
#   bio_r_mean_b, bio_r_p50_b, bio_r_p90_b  bytes per device read
#   bio_r_le4k_pct ... bio_r_gt128k_pct  the read-size histogram, % of reads
#                                        in each bucket (<=4K, <=8K, <=16K,
#                                        <=32K, <=64K, <=128K, larger)
#   bio_r_ra_pct, bio_r_ra_b_pct  readahead's share of the reads and bytes
#   bio_w_ios, bio_w_mean_b, bio_w_b_tx  the same for writes
#   pc_hit_pct  page-cache hit rate, system-wide: (accessed - dirtied) over
#               that plus (added - dirtied) (bcc cachestat's estimate)
# The window is the whole phase with its drain, not load_sum.py's kept
# blocks, so per-transaction figures read slightly high.
import os, re, sys
bio, dev, txs = sys.argv[1], sys.argv[2], int(sys.argv[3] or 0)
def members(d):
    try:
        m = sorted(os.listdir('/sys/block/%s/slaves' % d))
    except OSError:
        m = []
    return m or [d]
want = set()
for m in members(dev):
    try:
        ma, mi = open('/sys/class/block/%s/dev' % m).read().split(':')
        want.add((int(ma) << 20) | int(mi))
    except OSError:
        pass
rq = {}; sc = {}
for l in open(bio, errors='replace'):
    m = re.match(r'@rq\[(\d+), ([A-Z]*), (\d+)\]: (\d+)', l)
    if m:
        if int(m.group(1)) in want:
            k = (m.group(2), int(m.group(3))); rq[k] = rq.get(k, 0) + int(m.group(4))
        continue
    m = re.match(r'@(acc|add|dirty): (\d+)', l)
    if m:
        sc[m.group(1)] = int(m.group(2))
def side(c):
    xs = sorted((b, n) for (w, b), n in rq.items() if w[:1] == c)
    ra = [(b, n) for (w, b), n in rq.items() if w[:1] == c and 'A' in w[1:]]
    return xs, ra
def q(xs, tot, p):
    a = 0
    for b, n in xs:
        a += n
        if a >= p * tot:
            return b
    return ''
r, ra = side('R')
nr = sum(n for _, n in r); br = sum(b * n for b, n in r)
pr = lambda k, v: print(k, '' if v is None else v)
pr('bio_r_ios', nr)
pr('bio_r_ops_tx', round(nr / txs, 3) if txs else None)
pr('bio_r_b_tx', round(br / txs) if txs else None)
pr('bio_r_mean_b', round(br / nr) if nr else None)
pr('bio_r_p50_b', q(r, nr, 0.5) if nr else None)
pr('bio_r_p90_b', q(r, nr, 0.9) if nr else None)
lo = 0
for name, hi in (('le4k', 4096), ('le8k', 8192), ('le16k', 16384), ('le32k', 32768), ('le64k', 65536), ('le128k', 131072), ('gt128k', 1 << 62)):
    pr('bio_r_%s_pct' % name, round(100 * sum(n for b, n in r if lo < b <= hi) / nr, 2) if nr else None)
    lo = hi
pr('bio_r_ra_pct', round(100 * sum(n for _, n in ra) / nr, 2) if nr else None)
pr('bio_r_ra_b_pct', round(100 * sum(b * n for b, n in ra) / br, 2) if br else None)
w, _ = side('W')
nw = sum(n for _, n in w); bw = sum(b * n for b, n in w)
pr('bio_w_ios', nw)
pr('bio_w_mean_b', round(bw / nw) if nw else None)
pr('bio_w_b_tx', round(bw / txs) if txs else None)
if 'acc' in sc and 'add' in sc:
    d = sc.get('dirty', 0); hit = max(0, sc['acc'] - d); miss = max(0, sc['add'] - d)
    pr('pc_hit_pct', round(100 * hit / (hit + miss), 2) if hit + miss else None)
else:
    pr('pc_hit_pct', None)
