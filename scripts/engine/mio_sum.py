#!/usr/bin/env python3
# mio_sum.py: the metrics of a scripts/engine/mio_ab.sh run, per arm and run, and each arm's medians.
#   python3 -I scripts/engine/mio_sum.py RESULTS RUNID [--json OUT]
# RESULTS is $SD/results; RUNID.runs (and RUNID.vruns, the verify runs) list the xe_box.sh d3run rows.
# Per run and phase (cold, warm), over the blocks load_sum.py counts (load.sh: the phase's blocks after
# the first 5, up to the last with a transaction; its window is the first to the last of those blocks'
# timestamps):
#   tps        included tx/s (load.sh's load_<phase> tps) and offered (load_offer.py)
#   seal       us/tx of the P lines' seal_us over the counted blocks' t= (XP lines' seal_us and n= on an
#              xe node), and the longest block's seal in ms: the stager's back-pressure on the block
#              path shows here (docs/engine/disk3.md section 11: seal 1.5 -> 7.5 us/tx behind slow merges)
#   stager     TL_D3X_LOG=1's "X n=" lines in the window: entries, the longest gap_us and fin_us (ms),
#              fin_us summed (ms), entries whose fin_us passed 100 ms and whose gap_us passed 1 s (a gap
#              holds the block interval, ~300 ms, so only a longer one is a stall), ad_us summed, the most
#              entries waiting (lag); and the "stx" counter line's ring waits (waits=: the validator's
#              1 ms waits for the stager to take an entry) over the phase, from the last stx line at or
#              before the window's first block to the last at or before its last (stx lines come every
#              64 blocks, so this delta is that coarse)
#   merges     "X merge" lines reaped in the window: count, dur_ms median and max, cpu_ms per merge and
#              summed per included tx (us/tx), wb (bytes the merge wrote) per tx; "X settle" count and ms
#   device     the data device's sectors read and written (mio_ab.sh's mio/TAG.disk samples,
#              interpolated at the window's ends) per included tx, and load.sh's read_b_per_tx (the whole
#              phase) beside it
#   mstat      every "X mstat" line in the window (by its w= unix ms, else its position after the last
#              P line): the count and each numeric field summed
#   L          the "state_disk3 L:" line's build_us and commit_us over the phase per tx (coarse as stx)
# Per run: the clock gate (gate_mhz, valid), the memory verdict (below), the node's exit, and the
# datadir's allocated bytes at the start (the import the run copied) and after its phases (mio/TAG.dd0,
# mio/TAG.dd1).
# Memory, the rule xe_box.sh's memv (show, rescore) applies, so the two cannot disagree (tests/harness/
# guards.sh memrule runs both on the same rows): INVALID(mem:REASON,...) when memory.events counted an
# oom or an oom_kill (or the load's oom), or the anon+shmem peak reached MEM_INVALID_PCT (90) % of
# memory.max; UNSCORED(mem) for a row without an anon+shmem peak (before the sampler: rerun); otherwise
# valid, and "cap-bound" when memory.events max > 0 (page cache met memory.max, both arms under the same
# cap). Each run and arm prints memory.events high, max, oom and oom_kill, the cgroup's peak and the
# anon+shmem peak in GiB and % of memory.max. Verify runs add Rust's replay (rust_import_ok,
# rust_blocks of verify_n, rust_wall_s), the chain check and the merges the run did (a replay of a chain
# with none checked nothing of the merge).
import json, os, statistics, sys

def kv(tokens):
    d = {}
    for t in tokens:
        if '=' in t:
            k, _, v = t.partition('=')
            try:
                d[k] = float(v)
            except ValueError:
                d[k] = v
    return d

def num(x):
    return x if isinstance(x, (int, float)) else None

def metrics_jsonl(path):
    m = {}
    try:
        for l in open(path, errors='replace'):
            try:
                o = json.loads(l)
            except ValueError:
                continue
            if 'metric' in o:
                m[(o.get('axis', ''), o['metric'])] = o.get('value')
    except OSError:
        pass
    return m

def read_blocks(path):
    try:
        return [json.loads(l) for l in open(path) if l.strip()]
    except (OSError, ValueError):
        return []

def window(bl, trim_idle=False):
    k = bl
    if trim_idle:
        k = bl[next((i for i, b in enumerate(bl) if b['txs']), len(bl)):]
    k = k[5:]
    while k and k[-1]['txs'] == 0:
        k.pop()
    if len(k) < 2:
        return None
    return {'n0': k[0]['number'], 'n1': k[-1]['number'], 't0': k[0]['timestamp_ms'], 't1': k[-1]['timestamp_ms'],
            'txs': sum(b['txs'] for b in k[1:]), 'span_s': (k[-1]['timestamp_ms'] - k[0]['timestamp_ms']) / 1000}

def parse_log(path):
    L = {'P': {}, 'XP': {}, 'X': [], 'XM': [], 'XS': [], 'MS': [], 'STX': [], 'LL': []}
    cur = 0
    try:
        fh = open(path, errors='replace')
    except OSError:
        return L
    for l in fh:
        tk = l.split()
        if len(tk) < 2:
            continue
        h = tk[0]
        if h == 'P' and len(tk) > 3 and tk[2].isdigit():
            cur = int(tk[2]); L['P'][cur] = kv(tk[4:])
        elif h == 'XP' and len(tk) > 2 and tk[2].isdigit():
            cur = int(tk[2]); L['XP'][cur] = kv(tk[3:])
        elif h == 'X':
            if tk[1] == 'merge':
                d = kv(tk[2:]); d['_b'] = cur; L['XM'].append(d)
            elif tk[1] == 'settle':
                d = kv(tk[2:]); d['_b'] = cur; L['XS'].append(d)
            elif tk[1] == 'mstat':
                d = kv(tk[2:]); d['_b'] = cur; L['MS'].append(d)
            elif tk[1].startswith('n='):
                d = kv(tk[1:]); d['_b'] = cur; L['X'].append(d)
        else:
            if h == 'state_disk3':
                tk = tk[1:]
                if not tk:
                    continue
            if tk[0] == 'stx' and len(tk) > 1 and tk[1].startswith('built='):
                d = kv(tk[1:]); d['_b'] = cur; L['STX'].append(d)
            elif tk[0] == 'L:' and len(tk) > 1 and tk[1].startswith('commits='):
                d = kv(tk[1:]); d['_b'] = cur; L['LL'].append(d)
    return L

def in_win(d, w):
    t = num(d.get('w'))
    if t is not None:
        return w['t0'] <= t <= w['t1']
    return w['n0'] < d['_b'] <= w['n1']

def cum_delta(lines, w, keys):
    # the last counter line at or before each end of the window (by the block it follows)
    a = b = None
    for d in lines:
        if d['_b'] <= w['n0']:
            a = d
        if d['_b'] <= w['n1']:
            b = d
    if b is None:
        return None
    a = a or {}
    out = {'b0': a.get('_b', 0), 'b1': b['_b']}
    for k in keys:
        if num(b.get(k)) is not None:
            out[k] = b[k] - (num(a.get(k)) or 0)
    return out

def disk_at(samples, t):
    for (t0, r0, w0), (t1, r1, w1) in zip(samples, samples[1:]):
        if t0 <= t <= t1:
            f = (t - t0) / (t1 - t0) if t1 > t0 else 0
            return r0 + (r1 - r0) * f, w0 + (w1 - w0) * f
    return None

def read_disk(path):
    s = []
    try:
        for l in open(path):
            p = l.split()
            if len(p) == 3 and p[0].isdigit():
                s.append((int(p[0]), int(p[1]), int(p[2])))
    except OSError:
        pass
    return s

def read_dd(path):
    try:
        d = kv([x[0] + '=' + x[1] for x in zip(*[iter(open(path).read().split())] * 2)])
        return num(d.get('alloc')), num(d.get('apparent'))
    except (OSError, IndexError):
        return None, None

def read_ra(path):
    # mio_ab.sh's TAG.ra: the data devices' readahead (512-byte sectors) during the run, "DEV=S,..."
    try:
        w = open(path).read().split()
    except OSError:
        return None
    if 'during' not in w:
        return None
    i = w.index('during') + 1
    out = []
    while i < len(w) and '=' in w[i]:
        out.append(w[i])
        i += 1
    return ','.join(out) or None

def read_procs(path):
    # load.sh's <log>.d/disk-<phase>.procs (diskio.py: pid comm/ppid/threads r_mbs w_mbs r_bw_pct
    # w_bw_pct syscalls_s seen_s): each process's device-read MB over its seen time, grouped as
    # docs/engine/disk_budget.md does: L (the root, the one whose parent is not listed), the stager
    # (the root's child with the most children), its children (the merges and their helpers), the rest
    try:
        rows = [l.split() for l in open(path).read().splitlines()[1:]]
    except OSError:
        return None
    ps = {}
    for f in rows:
        if len(f) < 8:
            continue
        c = f[1].split('/')
        try:
            rm, life = float(f[2]), float(f[7])
        except ValueError:
            continue
        ps[f[0]] = (c[1] if len(c) > 1 else '?', rm * life, c[0])
    if not ps:
        return None
    roots = [p for p, v in ps.items() if v[0] not in ps]
    if not roots:
        return None
    L = max(roots, key=lambda p: ps[p][1])
    kids = {}
    for p, v in ps.items():
        kids.setdefault(v[0], []).append(p)
    rk = kids.get(L, [])
    stx = max(rk, key=lambda p: len(kids.get(p, []))) if rk else None
    g = {'L': 0.0, 'stager': 0.0, 'merges': 0.0, 'other': 0.0}
    for p, v in ps.items():
        k = 'L' if p == L else 'stager' if p == stx else 'merges' if stx and v[0] == stx else 'other'
        g[k] += v[1]
    tot = sum(g.values()) or 1.0
    return {k: (round(b, 1), round(100 * b / tot, 1)) for k, b in g.items()}

def med(xs):
    xs = [x for x in xs if x is not None]
    return statistics.median(xs) if xs else None

def phase_metrics(L, w, lo, phase, disk):
    ax = 'load_' + phase
    r = {'tps': lo.get((ax, 'tps')), 'offered_tps': lo.get((ax, 'offered_tps')), 'txs': w['txs'], 'span_s': w['span_s'],
         'blocks': w['n1'] - w['n0'], 'block_p99_ms': lo.get((ax, 'block_p99_ms')), 'cpu_us_tx': lo.get((ax, 'cpu_us_tx')),
         'load_read_b_tx': lo.get((ax, 'read_b_per_tx')), 'node_exited': lo.get((ax, 'node_exited'))}
    tx = w['txs'] or None
    xe = bool(L['XP'])
    src, tk = (L['XP'], 'n') if xe else (L['P'], 't')
    rows = [src[n] for n in range(w['n0'] + 1, w['n1'] + 1) if n in src]
    st = sum(num(d.get(tk)) or 0 for d in rows)
    ss = [num(d.get('seal_us')) or 0 for d in rows]
    r['seal_us_tx'] = round(sum(ss) / st, 2) if st else None
    r['seal_max_ms'] = round(max(ss) / 1000, 1) if ss else None
    X = [d for d in L['X'] if in_win(d, w)]
    r['x_entries'] = len(X)
    if X:
        g = [num(d.get('gap_us')) or 0 for d in X]; f = [num(d.get('fin_us')) or 0 for d in X]
        r['gap_max_ms'] = round(max(g) / 1000, 1); r['fin_max_ms'] = round(max(f) / 1000, 1)
        r['fin_sum_ms'] = round(sum(f) / 1000); r['ad_sum_ms'] = round(sum(num(d.get('ad_us')) or 0 for d in X) / 1000)
        r['fin_over100'] = sum(1 for x in f if x > 100000); r['gap_over1s'] = sum(1 for x in g if x > 1000000)
        r['lag_max'] = max(num(d.get('lag')) or 0 for d in X)
    XM = [d for d in L['XM'] if in_win(d, w)]
    r['merges'] = len(XM)
    if XM:
        du = [num(d.get('dur_ms')) or 0 for d in XM]; cp = [num(d.get('cpu_ms')) or 0 for d in XM]
        r['merge_dur_med_ms'] = med(du); r['merge_dur_max_ms'] = max(du)
        r['merge_cpu_ms'] = round(sum(cp) / len(cp), 1)
        r['merge_cpu_us_tx'] = round(sum(cp) * 1000 / tx, 3) if tx else None
        r['merge_wb_tx'] = round(sum(num(d.get('wb')) or 0 for d in XM) / tx, 1) if tx else None
    XS = [d for d in L['XS'] if in_win(d, w)]
    if XS:
        r['settles'] = len(XS)
        r['settle_ms'] = sum((num(d.get('wait_ms')) or 0) + (num(d.get('merge_ms')) or 0) for d in XS)
    sx = cum_delta(L['STX'], w, ('waits', 'adopts', 'adms', 'merges', 'mergems'))
    if sx:
        r['ring_waits'] = sx.get('waits'); r['stx_blocks'] = '%d..%d' % (sx['b0'], sx['b1'])
    ll = cum_delta(L['LL'], w, ('build_us', 'commit_us', 'commits'))
    if ll:
        lt = sum(num(L['P'].get(n, {}).get('t')) or 0 for n in range(ll['b0'] + 1, ll['b1'] + 1))
        if lt:
            r['L_build_us_tx'] = round(ll.get('build_us', 0) / lt, 2); r['L_commit_us_tx'] = round(ll.get('commit_us', 0) / lt, 2)
    MS = [d for d in L['MS'] if in_win(d, w)]
    if MS:
        agg = {}
        for d in MS:
            for k, v in d.items():
                if k not in ('_b', 'w', 'g', 'k') and num(v) is not None:
                    agg[k] = agg.get(k, 0) + v
        r['mstat_n'] = len(MS); r['mstat'] = agg
    if disk:
        a, b = disk_at(disk, w['t0']), disk_at(disk, w['t1'])
        if a and b and tx:
            r['dev_read_b_tx'] = round((b[0] - a[0]) * 512 / tx, 1); r['dev_write_b_tx'] = round((b[1] - a[1]) * 512 / tx, 1)
    return r

MEM_INVALID_PCT = float(os.environ.get('MEM_INVALID_PCT') or 90)

def mem_verdict(rs, tag):
    # xe_box.sh memv over the same inputs, read the same way: the load rows' "storage load.METRIC impl
    # ds VALUE unit group cold mem_cap" lines (TAG.load.*.out, beside the JSON rows; the last of each),
    # then the memory.stat samples load.sh keeps (TAG.memstat: "S ms anon shmem file refault
    # pgmajfault", "E" memory.events pairs, "C" memory.max) for a field the rows lack
    tv, mc = {}, None
    for f in sorted(os.listdir(rs)):
        if f.startswith(tag + '.load.') and f.endswith('.out'):
            try:
                for l in open(os.path.join(rs, f), errors='replace'):
                    w = l.split()
                    if len(w) >= 5 and w[1].startswith('load.'):
                        tv[w[1][5:]] = w[4]
                        if len(w) >= 9 and w[8].isdigit() and int(w[8]) > 0:
                            mc = int(w[8])
            except OSError:
                pass
    def g(k):
        return int(tv[k]) if tv.get(k, '').isdigit() else None
    ns, spa, spf, ev, scap = 0, 0, 0, {}, None
    try:
        for l in open(os.path.join(rs, tag + '.memstat')):
            f = l.split()
            if f and f[0] == 'S' and len(f) >= 7:
                ns += 1; spa = max(spa, int(f[2]) + int(f[3])); spf = max(spf, int(f[4]))
            elif f and f[0] == 'E':
                ev.update({f[i]: f[i + 1] for i in range(1, len(f) - 1, 2)})
            elif f and f[0] == 'C' and len(f) > 1 and f[1].isdigit():
                scap = int(f[1])
    except (OSError, ValueError):
        pass
    def evn(k):
        return int(ev[k]) if str(ev.get(k, '')).isdigit() else None
    def first(*xs):
        return next((x for x in xs if x is not None), None)
    cap = first(g('cgroup_mem_max_bytes'), scap, mc)
    m = {'cap': cap, 'cg_peak': g('cgroup_peak_bytes'), 'peak_rss': g('peak_rss_bytes'),
         'anon_shmem_peak': first(g('cgroup_anon_shmem_peak_bytes'), spa if ns else None),
         'file_peak': first(g('cgroup_file_peak_bytes'), spf if ns else None),
         'high': first(g('cgroup_high_events'), evn('high')), 'max': first(g('cgroup_max_events'), evn('max')),
         'oom': first(g('cgroup_oom_events'), evn('oom')), 'oom_kill': first(g('cgroup_oom_kill_events'), evn('oom_kill'))}
    m['anon_shmem_pct'] = float('%.1f' % (100 * m['anon_shmem_peak'] / cap)) if m['anon_shmem_peak'] is not None and cap else None
    why = []
    if (m['oom'] or 0) > 0:
        why.append('oom=%d' % m['oom'])
    lo_oom = tv.get('oom')
    if (m['oom_kill'] or 0) > 0:
        why.append('oom_kill=%d' % m['oom_kill'])
    elif lo_oom not in (None, '', '0', 'false'):
        why.append('oom_kill')
    if m['anon_shmem_pct'] is not None and m['anon_shmem_pct'] >= MEM_INVALID_PCT:
        why.append('anon+shmem=%.1f%%' % m['anon_shmem_pct'])
    if why:
        m['verdict'] = 'INVALID(mem:%s)' % ','.join(why)
    elif m['anon_shmem_peak'] is None and cap:
        m['verdict'] = 'UNSCORED(mem:no anon+shmem samples, rerun)'
    elif (m['max'] or 0) > 0:
        m['verdict'] = 'cap-bound'
    else:
        m['verdict'] = 'valid'
    return m

def gib(x):
    return '%.2f' % (x / 2**30) if isinstance(x, (int, float)) else '?'

def mem_line(m):
    c = lambda k: '-' if m.get(k) is None else str(m[k])
    return 'mem: events high/max/oom/oom_kill=%s/%s/%s/%s cgroup_peak=%s GiB anon+shmem_peak=%s GiB (%s%% of %s GiB) %s' % (
        c('high'), c('max'), c('oom'), c('oom_kill'), gib(m.get('cg_peak')), gib(m.get('anon_shmem_peak')),
        '?' if m.get('anon_shmem_pct') is None else '%.1f' % m['anon_shmem_pct'], gib(m.get('cap')), m['verdict'])

def run_metrics(rs, tag):
    jm = metrics_jsonl(os.path.join(rs, tag + '.jsonl'))
    lo = {}
    for f in sorted(os.listdir(rs)):
        if f.startswith(tag + '.load.') and f.endswith('.out'):
            lo.update(metrics_jsonl(os.path.join(rs, f)))
    r = {'tag': tag, 'gate_mhz': jm.get(('', 'gate_mhz')), 'valid': jm.get(('', 'valid')),
         'env': jm.get(('', 'env')), 'oom': lo.get(('load', 'oom')), 'node_exit': lo.get(('load', 'node_exit')),
         'cg_peak_gib': round(lo[('load', 'cgroup_peak_bytes')] / 2**30, 2) if num(lo.get(('load', 'cgroup_peak_bytes'))) else None,
         'mem_max_ev': lo.get(('load', 'cgroup_max_events')), 'mem_oom_ev': lo.get(('load', 'cgroup_oom_events')),
         'rust_import_ok': jm.get(('', 'rust_import_ok')), 'rust_blocks': jm.get(('', 'rust_blocks')),
         'verify_n': jm.get(('', 'verify_n')), 'rust_first_bad': jm.get(('', 'rust_first_bad')),
         'rust_wall_s': jm.get(('', 'rust_wall_s')), 'chain_ok': jm.get(('', 'import_chain_ok'))}
    r['dd0_alloc'], r['dd0_apparent'] = read_dd(os.path.join(rs, 'mio', tag + '.dd0'))
    r['dd1_alloc'], r['dd1_apparent'] = read_dd(os.path.join(rs, 'mio', tag + '.dd1'))
    r['ra'] = read_ra(os.path.join(rs, 'mio', tag + '.ra'))
    r['mem'] = mem_verdict(rs, tag)
    r['mem_verdict'] = r['mem']['verdict']
    inv = []
    if r['valid'] == 0:
        inv.append('clock')
    if r['mem_verdict'].startswith(('INVALID', 'UNSCORED')):
        inv.append('mem')
    r['invalid'] = ','.join(inv)
    try:
        log = open(os.path.join(rs, tag + '.logname')).read().strip()
    except OSError:
        log = ''
    r['log'] = log
    L = parse_log(log) if log else parse_log('')
    disk = read_disk(os.path.join(rs, 'mio', tag + '.disk'))
    r['phases'] = {}
    r['procs'] = read_procs(log + '.d/disk-cold.procs') if log else None
    for ph in ('cold', 'warm'):
        w = window(read_blocks(log + '.d/blocks-%s.jsonl' % ph)) if log else None
        if w:
            r['phases'][ph] = phase_metrics(L, w, lo, ph, disk)
    r['merges_run'] = len(L['XM'])
    return r

def fmt(v, p=0):
    if v is None or v == '':
        return '-'
    if isinstance(v, float):
        return ('%.' + str(p) + 'f') % v if p else '%d' % round(v)
    return str(v)

COLS = [('tps', 'tx/s', 0), ('seal_us_tx', 'seal/tx', 2), ('seal_max_ms', 'sealmax', 1), ('gap_max_ms', 'gapmax', 1),
        ('fin_max_ms', 'finmax', 1), ('fin_sum_ms', 'finsum', 0), ('fin_over100', 'fin>100', 0), ('gap_over1s', 'gap>1s', 0),
        ('ring_waits', 'rwaits', 0),
        ('merges', 'mrg', 0), ('merge_dur_med_ms', 'mdur50', 0), ('merge_dur_max_ms', 'mdurmax', 0), ('merge_cpu_ms', 'mcpu', 0),
        ('merge_cpu_us_tx', 'mcpu/tx', 2), ('merge_wb_tx', 'mwb/tx', 0), ('dev_read_b_tx', 'rd/tx', 0), ('dev_write_b_tx', 'wr/tx', 0)]

def main(argv):
    if len(argv) < 2:
        print('usage: mio_sum.py RESULTS RUNID [--json OUT]', file=sys.stderr)
        return 2
    rs, rid = argv[0], argv[1]
    jout = argv[argv.index('--json') + 1] if '--json' in argv else os.path.join(rs, rid + '.sum.json')
    runs, vruns = [], []
    for fn, lst in (('.runs', runs), ('.vruns', vruns)):
        try:
            for l in open(os.path.join(rs, rid + fn)):
                p = l.split()
                if len(p) >= 6:
                    ra = p[6][6:] if len(p) >= 7 and p[6].startswith('ra_kb=') else 'default'
                    lst.append({'tag': p[0], 'label': p[1], 'kind': p[2], 'sha': p[3], 'round': p[4], 'ds': p[5], 'ra_kb': ra})
        except OSError:
            pass
    if not runs and not vruns:
        print('mio_sum: no runs in %s/%s.runs or .vruns' % (rs, rid), file=sys.stderr)
        return 1
    for ext in ('.host', '.gate'):
        try:
            print(open(os.path.join(rs, rid + ext)).read().rstrip())
        except OSError:
            pass
    out = {'runid': rid, 'runs': [], 'vruns': [], 'arms': {}}
    for x in runs:
        m = run_metrics(rs, x['tag']); m.update(x); out['runs'].append(m)
    for x in vruns:
        m = run_metrics(rs, x['tag']); m.update(x); out['vruns'].append(m)
    if runs:
        print('per run (%s, %s): %s' % (rid, runs[0]['ds'], ' '.join(c[1] for c in COLS)))
        for m in out['runs']:
            print('%s %s r%s %s gate=%s MHz%s%s dd=%s->%s GB ra_kb=%s%s' % (m['label'], m['kind'], m['round'], m['sha'], fmt(m['gate_mhz']),
                  ' INVALID(clock)' if m['valid'] == 0 else '', '' if m['mem_verdict'] == 'valid' else ' ' + m['mem_verdict'],
                  fmt(m['dd0_alloc'] and m['dd0_alloc'] / 1e9, 2), fmt(m['dd1_alloc'] and m['dd1_alloc'] / 1e9, 2),
                  m.get('ra_kb', 'default'), (' (%s sectors)' % m['ra']) if m.get('ra') else ''))
            print('  ' + mem_line(m['mem']))
            for ph, p in m['phases'].items():
                print('  %-4s %s' % (ph, ' '.join('%s=%s' % (c[1], fmt(p.get(c[0]), c[2])) for c in COLS)))
                if p.get('mstat'):
                    print('       mstat n=%d %s' % (p['mstat_n'], ' '.join('%s=%s' % (k, fmt(v)) for k, v in sorted(p['mstat'].items()))))
            if m.get('procs'):
                print('  cold device reads by process (MB, share): ' + ' '.join('%s=%s:%s%%' % (k, v[0], v[1]) for k, v in m['procs'].items()))
            if not m['phases']:
                print('  no counted phase (no blocks-<phase>.jsonl: the load failed? %s)' % (m['log'] or 'no logname'))
        print('per arm, medians over runs (cold | warm):')
        labels = []
        for m in out['runs']:
            if m['label'] not in labels:
                labels.append(m['label'])
        for lb in labels:
            ms = [m for m in out['runs'] if m['label'] == lb]
            arm = {'n': len(ms), 'invalid': sum(1 for m in ms if m['invalid']),
                   'cap_bound': sum(1 for m in ms if m['mem_verdict'] == 'cap-bound'),
                   'mem_verdicts': [m['mem_verdict'] for m in ms],
                   'mem': {k: [m['mem'].get(k) for m in ms] for k in ('high', 'max', 'oom', 'oom_kill', 'cg_peak', 'anon_shmem_peak', 'anon_shmem_pct', 'cap')}}
            for ph in ('cold', 'warm'):
                arm[ph] = {c[0]: med([num(m['phases'].get(ph, {}).get(c[0])) for m in ms]) for c in COLS}
                arm[ph]['tps_runs'] = [m['phases'].get(ph, {}).get('tps') for m in ms]
            out['arms'][lb] = arm
            print('%s (N=%d%s%s): tx/s %s [%s] | %s [%s]' % (lb, arm['n'], ', %d invalid' % arm['invalid'] if arm['invalid'] else '',
                  ', %d cap-bound' % arm['cap_bound'] if arm['cap_bound'] else '',
                  fmt(arm['cold']['tps']), ', '.join(fmt(x) for x in arm['cold']['tps_runs']),
                  fmt(arm['warm']['tps']), ', '.join(fmt(x) for x in arm['warm']['tps_runs'])))
            am = arm['mem']; ls = lambda k, f=str: '[%s]' % ', '.join('-' if x is None else f(x) for x in am[k])
            print('  mem: events high %s max %s oom %s oom_kill %s; cgroup_peak %s GiB; anon+shmem_peak %s GiB = %s %% of %s GiB; %s' % (
                  ls('high'), ls('max'), ls('oom'), ls('oom_kill'), ls('cg_peak', gib), ls('anon_shmem_peak', gib),
                  ls('anon_shmem_pct', lambda x: '%.1f' % x), ls('cap', gib), ', '.join(arm['mem_verdicts'])))
            for ph in ('cold', 'warm'):
                print('  %-4s %s' % (ph, ' '.join('%s=%s' % (c[1], fmt(arm[ph][c[0]], c[2])) for c in COLS[1:])))
    if vruns:
        print('verify (Rust replay of one chain per arm, %s):' % vruns[0]['ds'])
        for m in out['vruns']:
            ok = m['rust_import_ok'] == 1 and num(m['verify_n']) and m['rust_blocks'] == m['verify_n']
            p = m['phases'].get('cold', {})
            print('%s %s %s: rust_import_ok=%s rust_blocks=%s/%s first_bad=%s chain_ok=%s rust_wall_s=%s merges=%s (cold window %s) tx/s=%s%s%s' % (
                m['label'], m['kind'], m['sha'], fmt(m['rust_import_ok']), fmt(m['rust_blocks']), fmt(m['verify_n']), fmt(m['rust_first_bad']),
                fmt(m['chain_ok']), fmt(m['rust_wall_s']), m['merges_run'], fmt(p.get('merges')), fmt(p.get('tps')),
                ' VERIFIED' if ok else ' NOT VERIFIED', '' if m['merges_run'] else ' (no merge ran: checks nothing of the merger)'))
            print('  ' + mem_line(m['mem']))
    with open(jout, 'w') as f:
        json.dump(out, f, indent=1, default=str)
    print('json: %s' % jout)
    return 0

if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
