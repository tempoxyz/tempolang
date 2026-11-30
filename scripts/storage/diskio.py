#!/usr/bin/env python3
# diskio.py: what a load phase asks of the data device, per second, and how
# much of the device's measured ceiling that is (scripts/storage/load.sh;
# docs/engine/disk_budget.md).
#   diskio.py sample OUT DEV CG DIR [DROP_S]
#     every second until killed, one line of OUT.jsonl: the device's
#     /proc/diskstats counters (DEV, or the sum of its member disks when DEV is
#     an md array: the IOs the NVMe drives actually served), the node cgroup's
#     io.stat for DEV (CG: its directory, empty for none) and each of its
#     processes' /proc/PID/io (read_bytes, write_bytes: what that process
#     made the block layer read and write; syscr, syscw; rchar). DROP_S > 0
#     (load.sh's LOAD_DROP): every DROP_S s, POSIX_FADV_DONTNEED on every
#     regular file under DIR (the node's datadir), so its clean page cache
#     goes and a store read that the cache used to absorb reaches the device.
#     Dirty and mapped pages stay (the kernel's rule); the record table is
#     anonymous memory, untouched.
#   diskio.py sum JSONL WIN TXS CEIL PROCS
#     "metric value" lines over the window WIN names ("t0_ms t1_ms": the kept
#     blocks' first and last timestamps, load_sum.py), each counter
#     interpolated between the samples around each end: device read and write
#     IOPS, MB/s, per-transaction ops and bytes, the busiest second's IOPS,
#     and against CEIL ("riops=N,wiops=N,rmbs=N,wmbs=N": the device's fio
#     ceilings) the percentage used of each and dev_util_pct = riops/ceil +
#     wiops/ceil + the same for bandwidth's larger side (the fraction of the
#     device's time the mix would take if reads and writes did not overlap:
#     100 is each side at its own ceiling; a mixed load saturates near 75,
#     docs/engine/disk_budget.md). node_*: the same for the node cgroup's own IO.
#     PROCS: one row per process (pid, comm, read and write MB/s, % of the
#     ceiling bandwidth, syscalls/s), busiest first.
import json, os, sys, time

def rd(p):
    try:
        with open(p) as f:
            return f.read()
    except OSError:
        return None

def members(dev):
    s = '/sys/block/%s/slaves' % dev
    try:
        m = sorted(os.listdir(s))
    except OSError:
        m = []
    return m or [dev]

def diskstats(devs):
    r = dict(rio=0, rsec=0, wio=0, wsec=0, ticks=0)
    for l in (rd('/proc/diskstats') or '').splitlines():
        f = l.split()
        if len(f) > 13 and f[2] in devs:
            r['rio'] += int(f[3]); r['rsec'] += int(f[5]); r['wio'] += int(f[7]); r['wsec'] += int(f[9]); r['ticks'] += int(f[12])
    return r

def majmin(dev):
    s = rd('/sys/class/block/%s/dev' % dev)
    return s.strip() if s else None

def cg_io(cg, mm):
    r = dict(rbytes=0, wbytes=0, rios=0, wios=0)
    for l in (rd(os.path.join(cg, 'io.stat')) or '').splitlines():
        f = l.split()
        if f and f[0] == mm:
            for kv in f[1:]:
                k, _, v = kv.partition('=')
                if k in r: r[k] = int(v)
    return r

def cg_pids(cg):
    p = []
    for root, dirs, files in os.walk(cg):
        for x in (rd(os.path.join(root, 'cgroup.procs')) or '').split():
            p.append(int(x))
    return p

def pio(pid):
    s = rd('/proc/%d/io' % pid)
    if not s: return None
    r = {}
    for l in s.splitlines():
        k, _, v = l.partition(':')
        if k in ('read_bytes', 'write_bytes', 'cancelled_write_bytes', 'syscr', 'syscw', 'rchar'): r[k] = int(v)
    c = rd('/proc/%d/comm' % pid)
    r['comm'] = c.strip() if c else '?'
    s = rd('/proc/%d/stat' % pid)
    if s:
        f = s[s.rfind(')') + 2:].split()
        r['ppid'] = int(f[1]); r['nthr'] = int(f[17])
    return r

def drop(d):
    n = 0
    for root, dirs, files in os.walk(d):
        for f in files:
            p = os.path.join(root, f)
            try:
                fd = os.open(p, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            except OSError:
                continue
            try:
                os.posix_fadvise(fd, 0, 0, os.POSIX_FADV_DONTNEED); n += 1
            except OSError:
                pass
            finally:
                os.close(fd)
    return n

def sample(out, dev, cg, d, drop_s):
    devs = set(members(dev)); mm = majmin(dev)
    nxt_drop = time.time() + drop_s if drop_s > 0 else None
    with open(out + '.jsonl', 'w') as f:
        f.write(json.dumps({'dev': dev, 'members': sorted(devs), 'majmin': mm, 'cg': cg, 'drop_s': drop_s}) + '\n')
        while True:
            t0 = time.time()
            rec = {'t': int(t0 * 1000), 'd': diskstats(devs)}
            if cg:
                rec['cg'] = cg_io(cg, mm) if mm else None
                ps = {}
                for p in cg_pids(cg):
                    x = pio(p)
                    if x: ps[str(p)] = x
                rec['p'] = ps
            if nxt_drop is not None and t0 >= nxt_drop:
                a = time.time(); n = drop(d)
                rec['drop'] = {'files': n, 'ms': round((time.time() - a) * 1000, 1)}
                nxt_drop = t0 + drop_s
            f.write(json.dumps(rec) + '\n'); f.flush()
            time.sleep(max(0.0, 1.0 - (time.time() - t0)))

def at(rows, t, get):
    for a, b in zip(rows, rows[1:]):
        if a['t'] <= t <= b['t']:
            va, vb = get(a), get(b)
            if va is None or vb is None: return None
            return va + (vb - va) * (t - a['t']) / (b['t'] - a['t']) if b['t'] > a['t'] else va
    return None

def summ(jl, win, txs, ceil, procs):
    rows = [json.loads(l) for l in open(jl)][1:]
    t0, t1 = (int(float(x)) for x in open(win).read().split()[:2])
    txs = int(txs); span = (t1 - t0) / 1000
    c = {}
    for kv in (ceil or '').split(','):
        k, _, v = kv.partition('=')
        if v: c[k] = float(v)
    def pct(v, k):
        return round(100 * v / c[k], 2) if k in c and c[k] and v is not None else ''
    def out(m, v, p=1):
        print(m, '' if v is None or v == '' else (int(round(v)) if p == 0 else round(v, p)))
    def side(pre, rio, wio, rb, wb):
        if span <= 0 or rio is None: return
        ri, wi, rm, wm = rio / span, wio / span, rb / span / 1e6, wb / span / 1e6
        out(pre + 'r_iops', ri, 0); out(pre + 'w_iops', wi, 0); out(pre + 'r_mbs', rm, 1); out(pre + 'w_mbs', wm, 1)
        if txs:
            out(pre + 'r_ops_tx', rio / txs, 3); out(pre + 'w_ops_tx', wio / txs, 3)
            out(pre + 'r_b_tx', rb / txs, 0); out(pre + 'w_b_tx', wb / txs, 0)
        print(pre + 'r_iops_pct', pct(ri, 'riops')); print(pre + 'w_iops_pct', pct(wi, 'wiops'))
        print(pre + 'r_bw_pct', pct(rm, 'rmbs')); print(pre + 'w_bw_pct', pct(wm, 'wmbs'))
        if all(k in c for k in ('riops', 'wiops', 'rmbs', 'wmbs')):
            u = max(ri / c['riops'] + wi / c['wiops'], rm / c['rmbs'] + wm / c['wmbs'])
            print(pre + 'util_pct', round(100 * u, 2))
    g = lambda k: (lambda r: r['d'][k])
    d = {k: (at(rows, t1, g(k)) or 0) - (at(rows, t0, g(k)) or 0) if at(rows, t0, g(k)) is not None else None for k in ('rio', 'wio', 'rsec', 'wsec')}
    side('dev_', d['rio'], d['wio'], (d['rsec'] or 0) * 512, (d['wsec'] or 0) * 512)
    # the busiest second inside the window
    inw = [r for r in rows if t0 <= r['t'] <= t1]
    pk = 0
    for a, b in zip(inw, inw[1:]):
        dt = (b['t'] - a['t']) / 1000
        if dt > 0: pk = max(pk, (b['d']['rio'] - a['d']['rio'] + b['d']['wio'] - a['d']['wio']) / dt)
    out('dev_peak_iops', pk, 0)
    if rows and rows[0].get('cg'):
        gc = lambda k: (lambda r: (r.get('cg') or {}).get(k))
        a = {k: at(rows, t0, gc(k)) for k in ('rios', 'wios', 'rbytes', 'wbytes')}
        b = {k: at(rows, t1, gc(k)) for k in ('rios', 'wios', 'rbytes', 'wbytes')}
        if None not in a.values() and None not in b.values():
            side('node_', b['rios'] - a['rios'], b['wios'] - a['wios'], b['rbytes'] - a['rbytes'], b['wbytes'] - a['wbytes'])
    drops = [r['drop'] for r in rows if 'drop' in r]
    if drops:
        out('drop_passes', len(drops), 0); out('drop_ms_mean', sum(x['ms'] for x in drops) / len(drops), 1)
    # per process: first and last sample inside the window each process has
    pr = {}
    for r in inw:
        for p, x in (r.get('p') or {}).items():
            e = pr.setdefault(p, {'comm': '%s/%s/%s' % (x['comm'], x.get('ppid', '?'), x.get('nthr', '?')), 'a': (r['t'], x), 'b': (r['t'], x)})
            e['b'] = (r['t'], x)
    # each process's bytes over the whole window (a short-lived worker's
    # bytes spread over the window, so the rows add up to the node's), its
    # writes less cancelled_write_bytes (dirtied pages truncated before
    # writeback). write_bytes counts pages as they are dirtied: a page
    # written again after writeback counts again, so a process can show more
    # than the device took
    tab = []; ws = span if span > 0 else 1
    for p, e in pr.items():
        (ta, xa), (tb, xb) = e['a'], e['b']
        life = (tb - ta) / 1000
        if life <= 0: continue
        rm = (xb.get('read_bytes', 0) - xa.get('read_bytes', 0)) / ws / 1e6
        wm = ((xb.get('write_bytes', 0) - xa.get('write_bytes', 0)) - (xb.get('cancelled_write_bytes', 0) - xa.get('cancelled_write_bytes', 0))) / ws / 1e6
        sc = (xb.get('syscr', 0) - xa.get('syscr', 0) + xb.get('syscw', 0) - xa.get('syscw', 0)) / ws
        tab.append((rm + wm, p, e['comm'], rm, wm, pct(rm, 'rmbs'), pct(wm, 'wmbs'), sc, life))
    tab.sort(reverse=True)
    with open(procs, 'w') as f:
        f.write('pid comm/ppid/threads r_mbs w_mbs r_bw_pct w_bw_pct syscalls_s seen_s\n')
        for _, p, cm, rm, wm, rp, wp, sc, life in tab:
            f.write('%s %s %.2f %.2f %s %s %.0f %.0f\n' % (p, cm, rm, wm, rp, wp, sc, life))
    if tab:
        out('proc_n', len(tab), 0)
        print('proc_top_bw_pct', tab[0][5] if tab[0][5] == '' else round((tab[0][5] or 0) + (tab[0][6] or 0), 2))

if __name__ == '__main__':
    a = sys.argv[1:]
    if a and a[0] == 'sample':
        sample(a[1], a[2], a[3], a[4], float(a[5]) if len(a) > 5 else 0)
    elif a and a[0] == 'sum':
        summ(*a[1:6])
    else:
        sys.exit('usage: diskio.py sample OUT DEV CG DIR [DROP_S] | sum JSONL WIN TXS CEIL PROCS')
