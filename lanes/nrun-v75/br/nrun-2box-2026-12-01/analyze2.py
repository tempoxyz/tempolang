#!/usr/bin/env python3
# analyze2.py RUNDIR...: analyze.py's per-run figures plus the X mstat lines
# (one per adopted merge) summed per phase. A line goes to the phase of the
# last preceding log line carrying w=<wall ms>: cold up to cold's last block,
# warm after that (the ~4 s gap between phases counts as warm), post after
# warm's last block.
import json, sys, os, re, statistics as st
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import importlib.util
spec = importlib.util.spec_from_file_location('an', os.path.join(os.path.dirname(os.path.abspath(__file__)), 'analyze.py'))
src = open(spec.origin).read().split('out = [one(d)')[0]
ns = {}; exec(compile(src, spec.origin, 'exec'), ns)
one, phase = ns['one'], ns['phase']
def mstat(d):
    ph = {p: phase(d, p) for p in ('cold', 'warm')}
    w = 0; rows = {'cold': [], 'warm': [], 'post': [], 'pre': []}
    for l in open(os.path.join(d, 'node.log'), errors='replace'):
        if l.startswith('X mstat '):
            kv = dict(x.split('=', 1) for x in l[8:].split() if '=' in x)
            kv = {k: int(v) for k, v in kv.items() if v.isdigit()}
            t = w / 1000
            p = 'pre' if t < ph['cold'][0] else 'cold' if t <= ph['cold'][1] else 'warm' if t <= ph['warm'][1] else 'post'
            rows[p].append(kv); continue
        m = re.search(r' w=(\d+)', l)
        if m: w = int(m.group(1))
    out = {}
    for p, rs in rows.items():
        if not rs: out[p] = {'n': 0}; continue
        keys = sorted(set(k for r in rs for k in r))
        s = {k: sum(r.get(k, 0) for r in rs) for k in keys if k not in ('g', 'k')}
        e = {'n': len(rs), 'n_inline_k0': sum(1 for r in rs if r.get('k', 0) == 0), 'sum': s}
        def sh(a, b): return round(s.get(a, 0) / s[b], 4) if s.get(b) else None
        e['nonce_share_pw'] = sh('nonce_pw', 'all_pw'); e['nonce_share_pr'] = sh('nonce_pr', 'all_pr'); e['nonce_share_ns'] = sh('nonce_ns', 'all_ns')
        e['nonce_share_wb'] = sh('nonce_wb', 'all_wb'); e['nonce_share_sl'] = sh('nonce_sl', 'all_sl')
        nm = len([r for r in rs if r.get('k', 0) > 0]) or len(rs)
        e['nonce_pw_per_merge'] = round(s.get('nonce_pw', 0) / nm, 1); e['nonce_pr_per_merge'] = round(s.get('nonce_pr', 0) / nm, 1)
        e['all_pw_per_merge'] = round(s.get('all_pw', 0) / nm, 1); e['all_pr_per_merge'] = round(s.get('all_pr', 0) / nm, 1)
        e['nonce_ns_ms_per_merge'] = round(s.get('nonce_ns', 0) / 1e6 / nm, 1); e['all_ns_ms_per_merge'] = round(s.get('all_ns', 0) / 1e6 / nm, 1)
        nr = [r for r in rs if 'nr_runs' in r]
        e['nr_lines'] = len(nr)
        if nr:
            fp = [r['nr_fill_pm'] for r in nr if r.get('nr_fill_pm')]
            e['nr_fill_pm_med'] = st.median(fp) if fp else None
            for k in ('nr_srca', 'nr_fb', 'nr_pw', 'nr_pr', 'nr_ph', 'nr_whole', 'nr_keep', 'nr_runs', 'nr_swaps', 'nr_carry', 'nr_inval', 'nr_inline', 'nr_bovf', 'nr_ver', 'nr_oldp', 'nr_recs'):
                e[k] = s.get(k, 0)
            e['nr_ms_sum'] = s.get('nr_ms', 0); e['fs_ms_sum'] = s.get('fs_ms', 0); e['merge_ms_sum'] = s.get('merge_ms', 0)
        out[p] = e
    return out
res = []
for d in sys.argv[1:]:
    r = one(d); r['mstat'] = mstat(d)
    try: r['node_env'] = [l.strip() for l in open(os.path.join(d, 'node-env.txt')) if 'NRUN' in l]
    except Exception: r['node_env'] = None
    res.append(r)
print(json.dumps(res, indent=1))
