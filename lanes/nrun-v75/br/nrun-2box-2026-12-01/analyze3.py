#!/usr/bin/env python3
# analyze3.py RUNDIR...: per phase, /proc/PID/io read_bytes and write_bytes per tx by process role
# (iosamp): L (the validator root), the stager (L's long-lived child with the most short-lived
# children), merges (the stager's short-lived children), other (every other sx_validator_full);
# beside the device's dev_r_b_tx / dev_w_b_tx (load.sh diskio.py) and the 11.7 KB/tx write budget.
import json, sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'analyze.py')).read().split('out = [one(d)')[0]
ns = {}; exec(compile(src, 'analyze.py', 'exec'), ns)
phase, one = ns['phase'], ns['one']
def roles(d):
    P = [json.loads(l) for l in open(os.path.join(d, 'io.pids.jsonl'))]
    pids = {p['pid'] for p in P}
    roots = [p for p in P if p['ppid'] not in pids]
    L = max(roots, key=lambda p: p['t1'] - p['t0'])
    kids = {}
    for p in P:
        if p['t1'] - p['t0'] < 60: kids.setdefault(p['ppid'], []).append(p)
    longk = [p for p in P if p['ppid'] == L['pid'] and p['t1'] - p['t0'] >= 60]
    st = max(longk, key=lambda p: len(kids.get(p['pid'], []))) if longk else None
    R = {'L': [L], 'stager': [st] if st else [], 'merges': kids.get(st['pid'], []) if st else []}
    used = {id(x) for v in R.values() for x in v}
    R['other'] = [p for p in P if id(p) not in used]
    return R
def pro(ps, key, a, b):
    t = 0.0
    for p in ps:
        t0, t1 = p['t0'], p['t1'] + 0.05
        v = p['last'][key] - (p['first'][key] if p['t1'] - p['t0'] >= 60 else 0)
        ov = max(0.0, min(b, t1) - max(a, t0))
        t += v * ov / (t1 - t0) if t1 > t0 else (v if a <= t0 <= b else 0)
    return t
out = []
for d in sys.argv[1:]:
    r = one(d); m = r['m']; R = roles(d); e = {'run': r['run'], 'cold_tps': r['cold_tps'], 'warm_tps': r['warm_tps'], 'mem': r['mem'], 'phases': {}}
    for ph in ('cold', 'warm'):
        a, b, tx = phase(d, ph)
        x = {'tx': tx, 'window_s': round(b - a, 1)}
        for k, ps in R.items():
            x[k] = {'n': len(ps), 'rd_kb_tx': round(pro(ps, 'rb', a, b) / 1000 / tx, 2), 'wr_kb_tx': round(pro(ps, 'wb', a, b) / 1000 / tx, 2), 'cpu_us_tx': round(pro(ps, 'cpu_ms', a, b) * 1000 / tx, 1)}
        x['stager+merges'] = {k: round(x['stager'][k] + x['merges'][k], 2) for k in ('rd_kb_tx', 'wr_kb_tx', 'cpu_us_tx')}
        x['dev'] = {k: m.get('load_%s.%s' % (ph, k)) for k in ('dev_r_b_tx', 'dev_w_b_tx', 'dev_r_ops_tx', 'dev_w_ops_tx', 'dev_r_iops', 'dev_w_iops', 'dev_r_mbs', 'dev_w_mbs', 'dev_util_pct')}
        e['phases'][ph] = x
    e['m'] = m
    out.append(e)
print(json.dumps(out, indent=1))
