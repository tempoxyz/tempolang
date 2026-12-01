#!/usr/bin/env python3
"""ab_sum.py: an AWS A/B's arms side by side (scripts/netbench/aws.sh AB=1).

  python3 scripts/netbench/ab_sum.py [--json OUT] AB_OUT

AB_OUT holds r<n>-ab/ (each round's download, both phases) and r<n>-ab.arms
("baseline-1 a" / "feature-1 b"). For every phase scripts/netbench/stages.py's
analysis over txgen's window, then per arm the median over its rounds (and
the rounds' values) of: included tx/s, bytes a transaction in on channel 3
(blocks) and channel 6 (gossip and block parts), the busiest link's share of
12.5 Gbit/s, the critical path's interval / build / propagate / verify ms,
the TL_BP_V=2 counters' unresolved short-id share, the mempool process's
cores and us per included transaction, and the consensus thread's channel 3
handling in us per included transaction. Each value is the mean over the four
validators where it is per validator.
"""
import json, os, statistics as st, sys
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from breakdown import logs  # noqa: E402
import stages  # noqa: E402


def mean(xs):
    xs = [x for x in xs if x is not None]
    return st.mean(xs) if xs else None


def phase(R, base, ph, name):
    d = json.load(open(f'{R}/{name}/txgen-report.json'))
    lo, hi = d['run_stats']['start_block'], d['run_stats']['end_block']
    Vs = {v: stages.V(ls) for v, ls in logs(base, ph).items()}
    r = stages.analyse(Vs, lo, hi, sum(b['tx_count'] for b in d['blocks']))
    if not r:
        return None
    vs = r['validators'].values()
    c = r['critical'] or {}
    lk = [x['link'] for x in vs if x.get('link')]
    bp = [x['bp2'] for x in vs if x.get('bp2')]
    out = dict(tps=r['tps'], txs_block=c.get('txs_mean'),
               ch3_in_b_tx=mean([(l.get('bytes_in_tx_by_ch') or {}).get('blocks', 0) for l in lk]),
               ch6_in_b_tx=mean([(l.get('bytes_in_tx_by_ch') or {}).get('gossip', 0) for l in lk]),
               link_util=max([l['util'] for l in lk]) if lk else None,
               interval_ms=c.get('interval_ms'), build_ms=c.get('build_ms'), propagate_ms=c.get('propagate_ms'),
               verify_ms=c.get('verify_ms'), unresolved=mean([q['unresolved'] for q in bp]) if bp else None,
               mempool_cores=mean([x['mempool_cores'] for x in vs]), intake_us_tx=mean([x['us_tx']['intake'] for x in vs]),
               ch3_handle_us_tx=mean([x['consensus']['handle_ms']['blocks'] * 1000 / r['txs'] for x in vs if x.get('consensus')]))
    return out


def main():
    a = sys.argv[1:]
    jout = None
    if a and a[0] == '--json':
        jout = a[1]
        a = a[2:]
    top = a[0]
    rows = {'a': [], 'b': []}
    for f in sorted(os.listdir(top)):
        if not (f.startswith('r') and f.endswith('-ab.arms')):
            continue
        rd = os.path.join(top, f[:-5])
        R = os.path.join(rd, 'tempo-bench-e2e-multi-region-results')
        if not os.path.isdir(R):
            R = rd
        ca = os.path.join(R, 'cloud-artifacts')
        if not os.path.isdir(ca):
            print(f'{rd}: no download')
            continue
        base = next((os.path.join(ca, z) for z in sorted(os.listdir(ca)) if os.path.isdir(os.path.join(ca, z))), None)
        if not base:
            print(f'{rd}: no validator logs (the run failed before its phases)')
            continue
        arms = dict(l.split() for l in open(os.path.join(top, f)) if l.strip())
        for ph, name in ((1, 'baseline-1'), (2, 'feature-1')):
            try:
                x = phase(R, base, ph, name)
            except FileNotFoundError:
                x = None
            if x:
                x['round'] = f[:-8]
                rows[arms[name]].append(x)
    keys = ['tps', 'txs_block', 'ch3_in_b_tx', 'ch6_in_b_tx', 'link_util', 'interval_ms', 'build_ms', 'propagate_ms',
            'verify_ms', 'unresolved', 'mempool_cores', 'intake_us_tx', 'ch3_handle_us_tx']
    print(f"{'median (rounds)':<18}" + ''.join(f'{k:>40}' for k in ('a', 'b')))
    summ = {}
    for k in keys:
        cells = []
        for arm in 'ab':
            vals = [r[k] for r in rows[arm] if r.get(k) is not None]
            m = st.median(vals) if vals else None
            summ.setdefault(arm, {})[k] = dict(median=m, runs=vals)
            fm = (lambda y: f'{y:,.4f}' if isinstance(y, float) and abs(y) < 1 else (f'{y:,.1f}' if isinstance(y, float) else f'{y:,}'))
            cells.append('-' if m is None else f"{fm(m)} [{', '.join(fm(v) for v in vals)}]")
        print(f'{k:<18}' + ''.join(f'{c:>40}' for c in cells))
    if jout:
        json.dump(dict(rows=rows, summary=summ), open(jout, 'w'), indent=1)


if __name__ == '__main__':
    main()
