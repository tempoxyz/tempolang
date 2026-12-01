#!/usr/bin/env python3
# samp.py OUT DEV [DUR_S]: the gas cost model's per-second sampler
# (docs/engine/gascost.md). Every second, one JSON line to OUT:
#   t; d: the data device's /proc/diskstats (reads, sectors read, writes,
#   sectors written) summed over DEV (names such as md0, comma separated);
#   cg: the node cgroup's memory.current, memory.stat anon / shmem / file /
#   file_dirty and cpu.stat usage_usec (the cgroup of a sx_validator_full
#   process); p: every node process (exe sx_validator_full) as [pid, ppid,
#   start ticks, RssAnon, RssShmem, RssFile, io read_bytes, io write_bytes,
#   utime + stime ticks].
# Runs until DUR_S (7200) passes or the file OUT.stop exists.
import os, sys, time, json
out = sys.argv[1]; devs = sys.argv[2].split(','); dur = float(sys.argv[3]) if len(sys.argv) > 3 else 7200
def rd(p):
    try:
        with open(p, 'rb') as f: return f.read().decode('latin1')
    except Exception: return None
def disk():
    r = [0, 0, 0, 0]
    for ln in (rd('/proc/diskstats') or '').splitlines():
        f = ln.split()
        if len(f) > 10 and f[2] in devs:
            r = [r[0] + int(f[3]), r[1] + int(f[5]), r[2] + int(f[7]), r[3] + int(f[9])]
    return r
def node_pids():
    r = []
    for d in os.listdir('/proc'):
        if not d.isdigit(): continue
        try: e = os.readlink('/proc/%s/exe' % d)
        except Exception: continue
        if 'sx_validator_full' in e: r.append(int(d))
    return r
def status_b(s, k):
    for ln in s.splitlines():
        if ln.startswith(k + ':'): return int(ln.split()[1]) * 1024
    return 0
cgp = None
t_end = time.time() + dur
with open(out, 'w') as o:
    while time.time() < t_end and not os.path.exists(out + '.stop'):
        t0 = time.time()
        snap = {'t': round(t0, 3), 'd': disk(), 'p': []}
        for p in node_pids():
            s = rd('/proc/%d/stat' % p); st = rd('/proc/%d/status' % p); io = rd('/proc/%d/io' % p)
            if not s or not st: continue
            f = s[s.rfind(')') + 2:].split()
            rb = wb = 0
            for ln in (io or '').splitlines():
                if ln.startswith('read_bytes:'): rb = int(ln.split()[1])
                if ln.startswith('write_bytes:'): wb = int(ln.split()[1])
            snap['p'].append([p, int(f[1]), int(f[19]), status_b(st, 'RssAnon'), status_b(st, 'RssShmem'),
                              status_b(st, 'RssFile'), rb, wb, int(f[11]) + int(f[12])])
            if cgp is None:
                for ln in (rd('/proc/%d/cgroup' % p) or '').splitlines():
                    if ln.startswith('0::') and os.path.exists('/sys/fs/cgroup' + ln[3:] + '/memory.stat'):
                        cgp = '/sys/fs/cgroup' + ln[3:]
        if cgp:
            ms = {}
            for ln in (rd(cgp + '/memory.stat') or '').splitlines():
                k, _, v = ln.partition(' ')
                if k in ('anon', 'shmem', 'file', 'file_dirty'): ms[k] = int(v)
            for ln in (rd(cgp + '/cpu.stat') or '').splitlines():
                if ln.startswith('usage_usec'): ms['cpu_us'] = int(ln.split()[1])
            ms['cur'] = int((rd(cgp + '/memory.current') or '0').strip() or 0)
            snap['cg'] = ms
        o.write(json.dumps(snap, separators=(',', ':')) + '\n'); o.flush()
        time.sleep(max(0.0, 1.0 - (time.time() - t0)))
