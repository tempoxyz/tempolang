#!/usr/bin/env python3
# analyze.py RUNDIR...: per run, the load's tx/s, the stager's X lines and stx
# summary, and iosamp's merge children (the stager's forked children: the
# writer, which writes the pages, and the read-ahead child) per phase.
import json, sys, os, re, statistics as st
def load_metrics(d):
    m = {}
    for f in os.listdir(d):
        if f.endswith('.load.tempolang@disk3.out') or f.endswith('.load-diskload.tempolang@disk3.out'):
            for l in open(os.path.join(d, f)):
                if l.startswith('storage '):
                    p = l.split()
                    m[p[1]] = p[4]
    return m
def phase(d, ph):
    b = [json.loads(l) for l in open(os.path.join(d, 'load.d', 'blocks-%s.jsonl' % ph))]
    return min(x['timestamp_ms'] for x in b) / 1000, max(x['timestamp_ms'] for x in b) / 1000, sum(x['txs'] for x in b)
def one(d):
    r = {'run': os.path.basename(d.rstrip('/'))}
    m = load_metrics(d)
    # WORKLOAD=disk rows are on axes diskload, diskload_cold, diskload_warm
    if 'load_cold.tps' not in m and 'diskload_cold.tps' in m:
        m = {k.replace('diskload', 'load', 1) if k.startswith('diskload') else k: v for k, v in m.items()}
    r['m'] = {k: v for k, v in m.items() if k.startswith(('load.cgroup', 'load.oom', 'load.peak', 'load_cold.dev_', 'load_warm.dev_', 'load_cold.node_', 'load_warm.node_'))}
    def gi(k):
        try: return int(float(m.get(k)))
        except Exception: return None
    cap = gi('load.cgroup_mem_max_bytes'); asp = gi('load.cgroup_anon_shmem_peak_bytes')
    r['mem'] = {'cap_gib': cap and round(cap / 2**30, 2), 'anon_shmem_peak_gib': asp and round(asp / 2**30, 2),
                'anon_shmem_pct': round(100 * asp / cap, 1) if asp and cap else None,
                'file_peak_gib': gi('load.cgroup_file_peak_bytes') and round(gi('load.cgroup_file_peak_bytes') / 2**30, 2),
                'ev_high': gi('load.cgroup_high_events'), 'ev_max': gi('load.cgroup_max_events'), 'ev_oom': gi('load.cgroup_oom_events'),
                'ev_oom_kill': gi('load.cgroup_oom_kill_events'), 'refault_file': gi('load.cgroup_workingset_refault_file'),
                'pgmajfault': gi('load.cgroup_pgmajfault'), 'samples': gi('load.cgroup_memstat_samples')}
    try: r['mem']['rescore'] = open(os.path.join(d, 'rescore.txt')).read().strip()
    except Exception: r['mem']['rescore'] = None
    why = []
    if (r['mem']['ev_oom'] or 0) > 0: why.append('oom=%d' % r['mem']['ev_oom'])
    if (r['mem']['ev_oom_kill'] or 0) > 0: why.append('oom_kill=%d' % r['mem']['ev_oom_kill'])
    if r['mem']['anon_shmem_pct'] is not None and r['mem']['anon_shmem_pct'] >= 90: why.append('anon+shmem=%.1f%%' % r['mem']['anon_shmem_pct'])
    r['mem']['verdict'] = ('INVALID(mem:' + ','.join(why) + ')') if why else ('VALID' if asp else 'UNSCORED')
    r['cold_tps'] = float(m.get('load_cold.tps', 'nan')); r['warm_tps'] = float(m.get('load_warm.tps', 'nan'))
    r['cold_p99'] = m.get('load_cold.block_p99_ms'); r['warm_p99'] = m.get('load_warm.block_p99_ms')
    r['cg_peak_gb'] = round(int(m.get('load.cgroup_peak_bytes', 0)) / 1e9, 2); r['oom'] = m.get('load.cgroup_oom_events')
    r['cold_dev_rd_b_tx'] = m.get('load_cold.read_b_per_tx'); r['warm_dev_rd_b_tx'] = m.get('load_warm.read_b_per_tx')
    r['cold_cpu_us_tx'] = m.get('load_cold.cpu_us_tx'); r['warm_cpu_us_tx'] = m.get('load_warm.cpu_us_tx')
    r['send_failed'] = (m.get('load_cold.send_failed'), m.get('load_warm.send_failed'))
    log = open(os.path.join(d, 'node.log'), errors='replace').read().split('\n')
    stx = [l for l in log if l.startswith('state_disk3 stx ')]
    s = dict(kv.split('=') for kv in stx[-1].split()[2:]) if stx else {}
    xm = [dict(kv.split('=') for kv in l[8:].split()) for l in log if l.startswith('X merge ')]
    xn = [dict(kv.split('=') for kv in l[2:].split()) for l in log if l.startswith('X n=')]
    ad = sorted(int(x['ad_us']) / 1000 for x in xn if int(x['ad_us']) > 0)
    ph = {p: phase(d, p) for p in ('cold', 'warm')}
    txall = sum(v[2] for v in ph.values())
    r['txs'] = {p: v[2] for p, v in ph.items()}
    r['stx'] = {k: s.get(k) for k in ('merges', 'mergems', 'mergemax', 'mergemb', 'mergecpu', 'adopts', 'adms', 'admax', 'gapmax', 'settles')}
    r['x_merges'] = len(xm)
    r['x_merge_dur_max_ms'] = max((int(x['dur_ms']) for x in xm), default=0)
    r['x_merge_dur_p50_ms'] = st.median([int(x['dur_ms']) for x in xm]) if xm else 0
    r['x_k'] = sorted(set(int(x['k']) for x in xm))
    r['x_k_med'] = st.median([int(x['k']) for x in xm]) if xm else 0
    r['x_wb_sum_mb'] = round(sum(int(x['wb']) for x in xm) / 1e6, 1)
    r['x_exact'] = sum(int(x['exact']) for x in xm)
    r['merge_kb_tx_stx'] = round(int(s.get('mergemb', 0)) * 1048576 / 1000 / txall, 3) if s else None
    r['adopt_ms_p50'] = round(st.median(ad), 1) if ad else None; r['adopt_ms_max'] = round(max(ad), 1) if ad else None; r['adopts_x'] = len(ad)
    r['gap_max_ms_x'] = max((int(x['gap_us']) // 1000 for x in xn), default=0)
    # iosamp
    P = [json.loads(l) for l in open(os.path.join(d, 'io.pids.jsonl'))]
    kids = {}
    for p in P:
        if p['t1'] - p['t0'] < 60: kids.setdefault(p['ppid'], []).append(p)
    stager = max(kids, key=lambda k: len(kids[k])) if kids else None
    ch = kids.get(stager, [])
    wr = [p for p in ch if p['last']['wb'] > 0]; ra = [p for p in ch if p['last']['wb'] == 0]
    r['stager_pid'] = stager; r['children'] = {'writer': len(wr), 'readahead': len(ra)}
    def pro(ps, key, a, b):
        t = 0.0
        for p in ps:
            t0, t1 = p['t0'], p['t1'] + 0.05
            v = p['last'][key]
            ov = max(0.0, min(b, t1) - max(a, t0))
            t += v * ov / (t1 - t0) if t1 > t0 else (v if a <= t0 <= b else 0)
        return t
    io = {}
    for pn, (a, b, tx) in ph.items():
        e = {}
        for nm, ps in (('writer', wr), ('readahead', ra), ('all', ch)):
            e[nm] = {'rd_kb_tx': round(pro(ps, 'rb', a, b) / 1000 / tx, 3), 'wr_kb_tx': round(pro(ps, 'wb', a, b) / 1000 / tx, 3),
                     'cpu_us_tx': round(pro(ps, 'cpu_ms', a, b) * 1000 / tx, 2), 'rchar_kb_tx': round(pro(ps, 'rc', a, b) / 1000 / tx, 3)}
        e['n_started'] = sum(1 for p in wr if a <= p['t0'] <= b)
        e['window_s'] = round(b - a, 1)
        io[pn] = e
    r['io'] = io
    r['writer_wb_total_mb'] = round(sum(p['last']['wb'] for p in wr) / 1e6, 1)
    r['writer_kb_tx_iosamp'] = round(sum(p['last']['wb'] for p in wr) / 1000 / txall, 3)
    r['writer_dur_max_s'] = round(max((p['t1'] - p['t0'] for p in wr), default=0), 1)
    return r
out = [one(d) for d in sys.argv[1:]]
print(json.dumps(out, indent=1))
