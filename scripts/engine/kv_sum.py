#!/usr/bin/env python3
# kv_sum.py SD TAG [SYMS]: one WORKLOAD=kv row (docs/engine/kv2.md): included tx/s, node CPU
# per transaction (load.sh), xe leader per transaction (XP lines) or disk3 stages (P/F lines), memory by
# component (the "state_disk3 mem" line and the cgroup memory.stat samples in SD/side/TAG.memstat), the
# stager merge counters, device bytes per transaction, and per-process CPU from psamp.py (SD/side/TAG).
import sys, json, re, bisect, collections, os
sd, tag = sys.argv[1], sys.argv[2]
syms = sys.argv[3] if len(sys.argv) > 3 else None
R = sd + '/results/' + tag
HZ = 100
out = {'tag': tag}
# load.sh's metrics: the last value of each axis.metric
met = {}
for f in [R + '.jsonl'] + [os.path.join(sd, 'results', x) for x in os.listdir(sd + '/results') if x.startswith(tag + '.load.') and x.endswith('.out')]:
    try:
        for l in open(f, errors='replace'):
            l = l.strip()
            if not l.startswith('{'): continue
            try: j = json.loads(l)
            except Exception: continue
            if 'metric' in j: met[(j.get('axis', ''), j['metric'])] = j.get('value')
    except OSError: pass
def m(axis, k):
    return met.get((axis, k))
for k in ('tps', 'txs', 'span_s', 'cpu_us_tx', 'cpu_cores', 'block_p50_ms', 'block_p99_ms', 'blocks', 'offered_tps', 'sent_tps', 'gate_mhz', 'gate_why', 'valid'):
    v = m('load_cold', k)
    if v is None: v = m('', k)
    if v is not None: out[k] = v
dev = {k[1]: v for k, v in met.items() if k[0] == 'load_cold' and ('B' in k[1] or 'byte' in k[1] or 'read' in k[1] or 'write' in k[1])}
out['dev'] = dev
for k in ('cgroup_peak_bytes', 'cgroup_max_events', 'cgroup_oom_events', 'oom', 'node_exit'):
    v = m('load', k)
    if v is not None: out[k] = v
# node log
try: log = open(R + '.logname').read().strip()
except OSError: log = None
XP = []; P = []; F = []; MEM = []; LL = []
if log and os.path.exists(log):
    for l in open(log, errors='replace'):
        if l.startswith('XP '):
            kv = dict(re.findall(r'(\w+)=(\d+)', l)); XP.append({k: int(v) for k, v in kv.items()})
        elif l.startswith('P ') and ' b=' in l:
            kv = dict(re.findall(r'(\w+)=(\d+)', l)); P.append({k: int(v) for k, v in kv.items()})
        elif l.startswith('F ') and 'fin_us=' in l:
            kv = dict(re.findall(r'(\w+)=(\d+)', l)); F.append({k: int(v) for k, v in kv.items()})
        elif 'state_disk3 mem:' in l:
            g = re.search(r'r3 MiB (\d+) max (\d+)(?: resident max (\d+))? table MiB (\d+) budget MiB (\d+) ring MiB (\d+) freed MiB (\d+)', l)
            if g: MEM.append([int(x) if x else 0 for x in g.groups()])
full = [x for x in XP if x.get('n', 0) > 20]
if full:
    n = sum(x['n'] for x in full)
    out['xe_leader_us_tx'] = {k: round(sum(x.get(k, 0) for x in full) / n, 2) for k in ('sel_us', 'exe_us', 'seal_us', 'fin_us', 'x3_root_us')}
    L = out['xe_leader_us_tx']; L['xp_total'] = round(L['sel_us'] + L['exe_us'] + L['seal_us'] + L['fin_us'], 2); L['xp_less_root_wait'] = round(L['xp_total'] - L['x3_root_us'], 2)
    p2 = [x for x in full if 'p2_rt_us' in x]
    if p2:
        n2 = sum(x['n'] for x in p2)
        out['xe_p2_close_us_tx'] = {k: round(sum(x.get(k, 0) for x in p2) / n2, 2) for k in ('p2_wf_us', 'p2_end_us', 'p2_free_us', 'p2_xc_us', 'p2_cls_us', 'p2_rt_us')}
        out['xe_p2_wn_tx'] = round(sum(x.get('p2_wn', 0) for x in p2) / n2, 2)
        out['xe_p2_early_us_tx'] = round(sum(x.get('p2_st_us', 0) for x in p2) / n2, 2)
        out['xe_p2_early_n_tx'] = round(sum(x.get('p2_sn', 0) for x in p2) / n2, 2)
    out['xe_blocks'] = len(full); out['xe_tx_block'] = round(n / len(full))
busy = [p for p in P if p.get('t', 0) >= 100]
if busy:
    t = sum(p['t'] for p in busy)
    def s(k): return sum(p.get(k, 0) for p in busy)
    out['d3_stage_us_tx'] = {'selection': round(s('s') * 1000 / t, 2), 'execution_incl_root': round(s('x') * 1000 / t, 2), 'root': round(s('root_us') / t, 2),
                             'seal': round(s('seal_us') / t, 2), 'pace_wait': round(s('pace_ms') * 1000 / t, 2), 'build': round(s('b') * 1000 / t, 2)}
    out['d3_tx_block'] = round(t / len(busy))
if busy and F:
    # F's n= is the block's number, not its transactions: the busy blocks' F lines are the last len(busy)
    tf = sum(f['fin_us'] for f in F[-len(busy):])
    out['f_fin_us_tx'] = round(tf / sum(p['t'] for p in busy), 2)
if MEM:
    cols = ['r3_mib', 'r3_max_worker_mib', 'r3_resident_max', 'table_mib', 'table_budget_mib', 'stager_ring_mib', 'freed_mib']
    out['d3_mem_peak'] = {c: max(r[i] for r in MEM) for i, c in enumerate(cols)}
    out['d3_mem_last'] = dict(zip(cols, MEM[-1]))
# cgroup memory.stat samples
ms = []
try:
    for l in open(sd + '/side/' + tag + '.memstat'):
        kv = dict(re.findall(r'(\w+)=(\d+)', l))
        if kv: ms.append({k: int(v) for k, v in kv.items()})
except OSError: pass
if ms:
    G = 1e9
    out['cg_peak_gb'] = {k: round(max(x.get(k, 0) for x in ms) / G, 2) for k in ('anon', 'shmem', 'file', 'kernel', 'cur', 'file_dirty')}
    hard = [x.get('anon', 0) + x.get('shmem', 0) + x.get('kernel', 0) - x.get('slab_reclaimable', 0) for x in ms]
    out['cg_peak_gb']['hard'] = round(max(hard) / G, 2)
# per-process CPU over the steady window (psamp)
S = []
if syms and os.path.exists(syms):
    for l in open(syms):
        f = l.split()
        if len(f) >= 2 and all(c in '0123456789abcdef' for c in f[0]): S.append((int(f[0], 16), f[1]))
S.sort(); SA = [a for a, _ in S]
def fn(pc):
    i = bisect.bisect_right(SA, pc) - 1
    return S[i][1] if i >= 0 else '?'
try: snaps = [json.loads(l) for l in open(sd + '/side/' + tag + '.tree.jsonl')]
except OSError: snaps = []
def tot(sn): return sum(th[2] + th[3] for p in sn['p'] for th in p['th'])
if len(snaps) > 5 and out.get('tps'):
    # the busy span: snapshots where the node burns more than 2 cores; its middle 80%
    rate = [(snaps[i]['t'], (tot(snaps[i]) - tot(snaps[i - 1])) / HZ / max(1e-3, snaps[i]['t'] - snaps[i - 1]['t'])) for i in range(1, len(snaps))]
    hot = [t for t, r in rate if r > 2.0]
    if len(hot) > 4:
        t0, t1 = hot[0], hot[-1]; w = t1 - t0; t0 += 0.1 * w; t1 -= 0.1 * w
        ts = [x['t'] for x in snaps]
        a = snaps[bisect.bisect_left(ts, t0)]; b = snaps[min(len(snaps) - 1, bisect.bisect_left(ts, t1))]
        dt = b['t'] - a['t']; txs = float(out['tps']) * dt
        ca = {(p['pid'], th[0]): th[2] + th[3] for p in a['p'] for th in p['th']}
        lab = collections.defaultdict(collections.Counter); per = collections.defaultdict(float); info = {}
        for sn in snaps:
            if not (a['t'] <= sn['t'] <= b['t']): continue
            for p in sn['p']:
                for th in p['th']:
                    f = th[6].split()
                    if len(f) >= 9 and S: lab[p['pid']][fn(int(f[8], 16))] += 1
        for p in b['p']:
            info[p['pid']] = (p['ppid'], p['rss'])
            for th in p['th']: per[p['pid']] += (th[2] + th[3] - ca.get((p['pid'], th[0]), 0)) / HZ
        rows = sorted(({'pid': k, 'ppid': info[k][0], 'us_tx': round(v * 1e6 / txs, 2), 'cores': round(v / dt, 2), 'rss_mb': info[k][1] >> 20,
                        'main': k == b.get('main'), 'waits': [w for w, _ in lab[k].most_common(2)]} for k, v in per.items()), key=lambda r: -r['us_tx'])
        out['window_s'] = round(dt, 1)
        out['node_us_tx_window'] = round(sum(per.values()) * 1e6 / txs, 2); out['node_cores_window'] = round(sum(per.values()) / dt, 2)
        out['procs'] = [r for r in rows if r['us_tx'] >= 0.5]
        # the serial (main) thread
        SER = []
        try:
            for l in open(sd + '/side/' + tag + '.serial.txt'):
                if not l.startswith('#'): SER.append(l.split())
        except OSError: pass
        sel = [f for f in SER if t0 <= float(f[0]) <= t1]
        if len(sel) > 2:
            sc = (int(sel[-1][2]) + int(sel[-1][3]) - int(sel[0][2]) - int(sel[0][3])) / HZ
            el = float(sel[-1][0]) - float(sel[0][0])
            out['serial_cpu_us_tx'] = round(sc * 1e6 / (float(out['tps']) * el), 2); out['serial_busy'] = round(sc / el, 3)

# steady state: the second half of the busy blocks (P lines' w= is wall ms)
bz = [p for p in P if p.get('t', 0) >= 100 and 'w' in p]
if len(bz) > 8:
    h = bz[len(bz) // 2:]
    dt = (h[-1]['w'] - h[0]['w']) / 1000.0
    if dt > 0: out['steady_tps_2nd_half'] = round(sum(p['t'] for p in h[1:]) / dt); out['steady_span_s'] = round(dt, 1)
    out['max_tx_block'] = max(p['t'] for p in bz)
# the stager's counters (last "stx built=" line): merges, their ms, MB and CPU
stx = None
if log and os.path.exists(log):
    for l in open(log, errors='replace'):
        if 'stx built=' in l: stx = l
if stx:
    kv = {k: int(v) for k, v in re.findall(r'(\w+)=(\d+)', stx)}
    tx = sum(p.get('t', 0) for p in P) or 1
    out['merge'] = {'merges': kv.get('merges'), 'merge_ms': kv.get('mergems'), 'merge_max_ms': kv.get('mergemax'), 'merge_mb': kv.get('mergemb'),
                    'merge_cpu_ms': kv.get('mergecpu'), 'merge_cpu_us_tx': round(kv.get('mergecpu', 0) * 1000 / tx, 2),
                    'merge_B_tx': round(kv.get('mergemb', 0) * 1048576 / tx), 'stager_bytes_tx': round(kv.get('bytes', 0) / tx)}

print(json.dumps(out))
