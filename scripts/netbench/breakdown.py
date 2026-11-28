#!/usr/bin/env python3
"""Per-phase breakdown of an AWS netbench run (scripts/netbench/aws.sh).

  python3 scripts/netbench/breakdown.py <run download dir> [...]

The dir is what gh run download <id> -R tempoxyz/tempo-multi-region-benchmark
leaves: tempo-bench-e2e-multi-region-results/{baseline-1,feature-1}/ and
cloud-artifacts/us-east-1/validator-N/tempo-node.log (both phases, one
systemd start each). For each phase it prints txgen's numbers, the block
interval against the previous block's size (interval[n] = a + b * txs[n-1]),
and from the validators' logs:
  tempolang: the proposer's P lines (build, its stages, the selection cap c),
    the time from the proposal's send to the next leader's build, split into
    delivery and pa_ms (parent arrival -> the next build), the "node: vx"
    verify lines when TL_VXLOG=1, and the mempool's gossip (rpcw, gskip).
  Rust tempo: the payload builder's "Built payload" and each validator's
    "Block added" (newPayload) times.
txgen's sender is a closed loop: --max-pending reserves a slot per send and
frees it when it sees the transaction in a block, so tx/s = max_pending /
(send -> observed inclusion): latency, not the offered rate, sets the result.
"""
import json, re, statistics as st, sys
from collections import Counter

U = {'ms': 1.0, 's': 1000.0, 'µs': 0.001, 'us': 0.001, 'ns': 1e-6}


def lin(x, y):
    n = len(x)
    if n < 3:
        return (0, 0, 0)
    mx, my = sum(x) / n, sum(y) / n
    sxx = sum((a - mx) ** 2 for a in x) or 1
    syy = sum((b - my) ** 2 for b in y) or 1
    sxy = sum((a - mx) * (b - my) for a, b in zip(x, y))
    b = sxy / sxx
    return (round(my - b * mx, 1), round(b * 1000, 2), round(sxy / (sxx * syy) ** .5, 3))


def m(xs):
    return round(st.mean(xs), 1) if xs else None


def logs(base, phase):
    """Each validator's lines of the phase-th node start (1-based)."""
    out = {}
    for v in range(64):
        try:
            f = open(f'{base}/validator-{v}/tempo-node.log', errors='replace')
        except FileNotFoundError:
            break
        ph, ls = 0, []
        for line in f:
            if 'Started tempo-node.service' in line:
                ph += 1
            elif ph == phase:
                i = line.find(']: ')
                ls.append(re.sub(r'\x1b\[[0-9;]*m', '', line[i + 3:] if i >= 0 else line))
        out[v] = ls
    return out


def txgen(d):
    r = d['run_stats']
    tc = [x['tx_count'] for x in d['blocks']]
    bt = [x['block_time_ms'] for x in d['blocks']]
    il = d['inclusion_latency']['overall']
    mp = int(d['metadata'].get('max_pending', 0) or 0)
    print(f"  included: {r['avg_tps']:,.0f} tx/s (blocks' transactions / {r['duration_ms'] / 1000:.0f} s); txgen sent {d['sent']:,}, "
          f"accepted {d['success']:,}, refused {d['failed']:,} ({d['tps']:,.0f} tx/s: txgen's tps is sends per second, "
          f"the included rate only under --max-pending)")
    print(f"  blocks {r['total_blocks']} ({r['avg_blocks_per_second']:.2f}/s), "
          f"txs/block mean {st.mean(tc):,.0f} [min {min(tc)} max {max(tc)}], interval p50 {r['block_time_p50_ms']} ms")
    print(f"  inclusion (send -> block) ms p50/p90/p99 {il['p50_ms']:.0f}/{il['p90_ms']:.0f}/{il['p99_ms']:.0f}, "
          f"mean {il['mean_ms']:.0f}; RPC p50/p99 {d['latency']['p50_ms']:.2f}/{d['latency']['p99_ms']:.0f} ms; "
          + (f"max_pending {mp:,} -> send-to-observed latency {mp / d['tps']:.2f} s" if mp else "no pending cap"))
    a, s, c = lin(tc[:-1], bt[1:])
    print(f"  interval[n] = {a} ms + {s} us x txs[n-1] (r={c}); asymptote {1e6 / s if s else 0:,.0f} tx/s")
    return r['start_block'], r['end_block']


def tempolang(L, lo, hi):
    P, V = {}, []
    for v, ls in L.items():
        for s in ls:
            if s.startswith('P ') and ' t=' in s:
                p = s.split()
                kv = dict(x.split('=', 1) for x in p[4:] if '=' in x)
                P[int(p[2])] = dict(v=v, **{k: int(x) for k, x in kv.items() if x.isdigit()})
            elif s.startswith('node: vx ') and ' us=' in s:
                g = re.match(r'node: vx (\d+) txs=(\d+) us=(\d+) view=\d+ arr_ms=(\d+|\?)', s)
                if g:
                    V.append((v, int(g.group(1)), int(g.group(2)), int(g.group(3)), g.group(4)))
    rows = []
    for n in range(lo, hi):
        if n not in P or n + 1 not in P:
            continue
        p, q = P[n], P[n + 1]
        b0, nb0 = p['w'] - p['wait_us'] // 1000, q['w'] - q['wait_us'] // 1000
        if not 0 < nb0 - b0 < 5000:
            continue
        rows.append(dict(t=p['t'], c=p['c'], build=p['wait_us'] / 1000, x=p.get('x', 0), sel=p.get('s', 0),
                         merge=p.get('merge_us', 0) / 1000, root=p.get('root_us', 0) / 1000, seal=p.get('seal_us', 0) / 1000,
                         post=nb0 - p['w'], pa=q.get('pa_ms', -1), iv=nb0 - b0))
    if not rows:
        print('  (no P lines)')
        return
    T = [r['t'] for r in rows]
    print(f"  proposer, mean ms: interval {m([r['iv'] for r in rows])} = build {m([r['build'] for r in rows])} "
          f"(select {m([r['sel'] for r in rows])}, execute {m([r['x'] for r in rows])}, merge {m([r['merge'] for r in rows])}, "
          f"roots {m([r['root'] for r in rows])}, seal {m([r['seal'] for r in rows])}) + send -> next build {m([r['post'] for r in rows])}")
    pr = [r for r in rows if r['pa'] >= 0]
    print(f"    next build after the parent's arrival (pa_ms) {m([r['pa'] for r in pr])}, so delivery ~{m([r['post'] - r['pa'] for r in pr])}; "
          f"(ms, us/tx, r) interval {lin(T, [r['iv'] for r in rows])}, build {lin(T, [r['build'] for r in rows])}, "
          f"pa {lin([r['t'] for r in pr], [r['pa'] for r in pr])}")
    under = sum(1 for r in rows if r['t'] < r['c'])
    print(f"    selection under its cap c: {under} of {len(rows)} blocks (mean t {m(T)}, mean c {m([r['c'] for r in rows])}); "
          f"leaders {sorted(Counter(P[n]['v'] for n in range(lo, hi) if n in P).items())}")
    V = [x for x in V if lo <= x[1] < hi and x[2] > 0]
    if V:
        ar = [int(x[4]) for x in V if x[4] != '?']
        print(f"  verify (node: vx, {len(V)} lines): {m([x[3] / 1000 for x in V])} ms mean, "
              f"{1000 * sum(x[3] / 1000 for x in V) / sum(x[2] for x in V):.1f} us/tx, (ms, us/tx, r) {lin([x[2] for x in V], [x[3] / 1000 for x in V])}; "
              f"arrival -> verdict {m(ar)} ms")
    # the mempool's counters over the window (each validator's first and last line in it)
    tot = Counter()
    for v, ls in L.items():
        mp = []
        for s in ls:
            g = re.match(r'node: mpool .*? blk (\d+) .*? rpcw \d+/(\d+)/\d+/\d+ gskip (\d+)', s)
            if g:
                mp.append(tuple(int(x) for x in g.groups()))
        w = [x for x in mp if lo <= x[0] <= hi]
        if len(w) >= 2:
            tot['rpcw'] += w[-1][1] - w[0][1]
            tot['gskip'] += w[-1][2] - w[0][2]
    if tot['rpcw']:
        print(f"  gossip: {tot['gskip']:,} of {tot['rpcw']:,} RPC transactions not gossiped "
              f"({100 * tot['gskip'] / tot['rpcw']:.0f}%, the TL_GOSSIP_DEEP backlog rule)")


def rust(L, lo, hi):
    B, A = [], []
    for v, ls in L.items():
        for s in ls:
            if 'Built payload' in s:
                g = re.search(r'number=(\d+).*total_transactions=(\d+) elapsed=([\d.]+)(ms|s|µs|ns)', s)
                if g and lo <= int(g.group(1)) < hi:
                    B.append((int(g.group(2)), float(g.group(3)) * U[g.group(4)]))
            elif 'Block added to canonical chain' in s:
                g = re.search(r'number=(\d+).*txs=(\d+).*elapsed=([\d.]+)(ms|s|µs|ns)', s)
                if g and lo <= int(g.group(1)) < hi and int(g.group(2)) > 0:
                    A.append((int(g.group(2)), float(g.group(3)) * U[g.group(4)]))
    if B:
        print(f"  builder: {m([b[1] for b in B])} ms mean for {m([b[0] for b in B])} txs "
              f"({1000 * sum(b[1] for b in B) / sum(b[0] for b in B):.1f} us/tx)")
    if A:
        print(f"  newPayload (every validator): {m([a[1] for a in A])} ms mean, "
              f"{1000 * sum(a[1] for a in A) / sum(a[0] for a in A):.1f} us/tx")


def main():
    for run in sys.argv[1:]:
        R = f'{run}/tempo-bench-e2e-multi-region-results'
        for ph, name in ((1, 'baseline-1'), (2, 'feature-1')):
            try:
                d = json.load(open(f'{R}/{name}/txgen-report.json'))
            except FileNotFoundError:
                continue
            print(f"== {run} {name}: {d['metadata'].get('git-ref', '')}")
            lo, hi = txgen(d)
            L = logs(f'{R}/cloud-artifacts/us-east-1', ph)
            if any(s.startswith('P ') for ls in L.values() for s in ls):
                tempolang(L, lo, hi + 1)
            else:
                rust(L, lo, hi + 1)


if __name__ == '__main__':
    main()
