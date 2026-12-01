#!/usr/bin/env python3
# sum.py SD TAG...: one JSON line per load of scripts/engine/gascost/run.sh
# (docs/engine/gascost.md). The window is the node log's busy blocks (P lines
# with at least MIN_TX, 100, transactions), first to last by their w= wall
# clock; over it: tx (included), dev_r / dev_w (device bytes per included
# transaction, samp.py's diskstats), cpu (the node cgroup's us per
# transaction), anon / shmem growth (MB at the window's end less its start),
# the stager's merges reaped in it (X merge lines: count, layers, bytes
# written and CPU per transaction), the merge read-ahead pages per
# transaction (state_disk3's cumulative line), r3's MiB at the end, and the
# serial thread's stage times per transaction (P: x, root_us, seal_us,
# merge_us; F: fin_us). Plus the load's own tps, cpu_us_tx, mgas_s, block
# p50 / p99, gate_mhz, and gas per transaction (mgas_s over tps).
import json, os, re, sys
sd = sys.argv[1]; MIN_TX = int(os.environ.get('MIN_TX', '100'))
kv = lambda s: dict(m.groups() for m in re.finditer(r'(\w+)=(-?\d+)', s))
for tag in sys.argv[2:]:
    o = {'tag': tag}
    try:
        for l in open('%s/results/%s.jsonl' % (sd, tag)):
            r = json.loads(l)
            if r.get('metric') in ('tps', 'cpu_us_tx', 'mgas_s', 'block_p50_ms', 'block_p99_ms', 'gate_mhz', 'gate_why', 'valid', 'read_b_per_tx', 'cgroup_peak_bytes', 'oom'):
                o[r['metric']] = r['value']
        log = open('%s/results/%s.logname' % (sd, tag)).read().strip()
    except OSError as e:
        o['error'] = str(e); print(json.dumps(o)); continue
    if o.get('tps') and o.get('mgas_s'): o['gas_tx'] = round(o['mgas_s'] * 1e6 / o['tps'])
    P = []; F = []; M = []; RA = []; r3 = None; R3 = []; rs = 0
    for l in open(log, errors='replace'):
        if l.startswith('P '): d = kv(l); d['w'] = int(d.get('w', 0)); P.append(d)
        elif l.startswith('F '): F.append(kv(l))
        elif l.startswith('X merge'): M.append(kv(l))
        elif l.startswith('state_disk3: merge read-ahead pages'):
            f = l.split(); RA.append(int(f[4]))
        elif l.startswith('state_disk3 mem: r3 MiB'):
            r3 = int(l.split()[4]); R3.append((P[-1]['w'] if P else 0, r3))
        elif l.startswith('state_disk3: r3 restart'):
            rs += 1
    busy = [p for p in P if int(p.get('t', 0)) >= MIN_TX]
    if len(busy) < 3: o['error'] = 'no busy blocks'; print(json.dumps(o)); continue
    w0, w1 = busy[0]['w'] / 1000, busy[-1]['w'] / 1000
    tx = sum(int(p['t']) for p in busy[1:]); o['tx'] = tx; o['span_s'] = round(w1 - w0, 1); o['blk_tx'] = round(tx / (len(busy) - 1))
    for k in ('x', 'root_us', 'seal_us', 'merge_us', 'cls_us'):
        v = sum(int(p.get(k, 0)) for p in busy[1:])
        o['P_' + k + '_tx'] = round(v * (1000 if k == 'x' else 1) / tx, 2)
    bn = set(p.get('n') for p in busy[1:]) if busy and 'n' in busy[0] else None
    S = []
    try:
        S = [json.loads(l) for l in open('%s/gc/%s.samp.jsonl' % (sd, tag))]
    except OSError:
        try: S = [json.loads(l) for l in open('%s/results/%s.samp.jsonl' % (sd, tag))]
        except OSError: pass
    win = [s for s in S if w0 <= s['t'] <= w1 and 'cg' in s]
    if len(win) >= 2:
        a, b = win[0], win[-1]; ft = tx * (b['t'] - a['t']) / (w1 - w0)
        o['dev_r_tx'] = round((b['d'][1] - a['d'][1]) * 512 / ft); o['dev_w_tx'] = round((b['d'][3] - a['d'][3]) * 512 / ft)
        o['dev_riops_tx'] = round((b['d'][0] - a['d'][0]) / ft, 3)
        o['cpu_tx'] = round((b['cg'].get('cpu_us', 0) - a['cg'].get('cpu_us', 0)) / ft, 1)
        for k in ('anon', 'shmem', 'file'):
            o[k + '_mb0'] = round(a['cg'].get(k, 0) / 1e6); o[k + '_mb1'] = round(b['cg'].get(k, 0) / 1e6)
        o['anon_b_tx'] = round((b['cg'].get('anon', 0) - a['cg'].get('anon', 0)) / ft, 1)
        o['shmem_b_tx'] = round((b['cg'].get('shmem', 0) - a['cg'].get('shmem', 0)) / ft, 1)
        o['peak_anon_mb'] = round(max(s['cg'].get('anon', 0) for s in S if 'cg' in s) / 1e6)
        o['peak_shmem_mb'] = round(max(s['cg'].get('shmem', 0) for s in S if 'cg' in s) / 1e6)
        # the four largest anon processes at the window's end (r3's workers among them)
        o['top_anon_mb'] = sorted((round(p[3] / 1e6) for p in b['p']), reverse=True)[:6]
        # per process over the window: [pid, ppid, anon MB at its end, anon growth B/tx, CPU us/tx],
        # the ten busiest (processes alive at both ends; short-lived merge children are in cpu_tx only)
        pa = {p[0]: p for p in a['p']}; hz = os.sysconf('SC_CLK_TCK'); pr = []
        for p in b['p']:
            q = pa.get(p[0])
            if q and q[2] == p[2]:
                pr.append([p[0], p[1], round(p[3] / 1e6), round((p[3] - q[3]) / ft, 1), round((p[8] - q[8]) * 1e6 / hz / ft, 1)])
        o['procs'] = sorted(pr, key=lambda x: -x[4])[:10]
    mw = [m for m in M if w0 * 1000 <= int(m.get('w', 0)) <= w1 * 1000]
    if mw:
        o['merges'] = len(mw); o['merge_k'] = round(sum(int(m['k']) for m in mw) / len(mw), 1)
        o['merge_wb_tx'] = round(sum(int(m['wb']) for m in mw) / tx); o['merge_cpu_us_tx'] = round(sum(int(m['cpu_ms']) for m in mw) * 1000 / tx, 1)
        o['merge_ms_avg'] = round(sum(int(m['dur_ms']) for m in mw) / len(mw)); o['merge_wb_avg_mb'] = round(sum(int(m['wb']) for m in mw) / len(mw) / 1e6)
    if RA: o['ra_pages_total'] = max(RA)
    o['r3_mib'] = r3; o['r3_restarts'] = rs
    # r3's growth: the positive steps between its memory lines in the window
    # (a restart drops it), MiB, over the transactions between the first and last line
    rw = [x for x in R3 if w0 * 1000 <= x[0] <= w1 * 1000]
    if len(rw) >= 2:
        g = sum(max(0, b[1] - a[1]) for a, b in zip(rw, rw[1:]))
        tw = sum(int(p['t']) for p in busy if rw[0][0] < p['w'] <= rw[-1][0])
        if tw: o['r3_grow_b_tx'] = round(g * 1048576 / tw)
    # every process's CPU over its own life inside the window (first to last sample), and r3's
    # workers: sets of exactly four siblings forked at one tick that reach 1 GB of anon
    if len(win) >= 2:
        life = {}
        for s in win:
            for p in s['p']:
                k = (p[0], p[2]); l = life.setdefault(k, [p, p, p[3]]); l[1] = p; l[2] = max(l[2], p[3])
        hz = os.sysconf('SC_CLK_TCK'); grp = {}
        for k, (f0, f1, mx) in life.items(): grp.setdefault((f0[1], f0[2]), []).append((f1[8] - f0[8], mx, f0[3], f1[3]))
        r3c = 0; r3g = 0
        for g in grp.values():
            if len(g) == 4 and max(x[1] for x in g) >= 1e9:
                r3c += sum(x[0] for x in g); r3g += sum(max(0, x[3] - x[2]) for x in g)
        o['cpu_r3_tx'] = round(r3c * 1e6 / hz / tx, 1)
        o['cpu_life_tx'] = round(sum(f1[8] - f0[8] for f0, f1, mx in life.values()) * 1e6 / hz / tx, 1)
        o['merge_children'] = sum(1 for g in grp.values() for x in g) - len(life)  # 0: sanity
    # CPU of processes alive across the whole window (the rest: merge and apply children, restarted r3 workers)
    if 'procs' in o and len(win) >= 2:
        o['cpu_long_tx'] = round(sum(x[4] for x in pr), 1)
    fin = [int(f.get('fin_us', 0)) for f in F]
    if fin: o['F_fin_us_blk'] = round(sum(fin) / len(fin))
    print(json.dumps(o))
