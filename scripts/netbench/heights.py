#!/usr/bin/env python3
"""Per-height timeline of a networked run: where the time between two
consecutive blocks goes, on the validator that builds the next one.

usage: python3 scripts/netbench/heights.py <gh run download dir> [phase ...]

For each height n whose child n + 1 was proposed (P lines with t=, the
proposer's log), on the child's proposer:
  verify  arrival of n -> its verdict (the "node: vx" line's arr_ms; TL_VXLOG=1
          or --tl.vxlog 1, else missing)
  post    verdict -> the block proposed, less pace and build: the wait for n's
          notarization and the speculative child's build of n + 1, which
          forks at the verdict (TL_TRACE=1's TB lines split the two: k - w is
          the notarization)
  pace    the cadence's wait in node_propose (P pace_ms)
  build   node_propose's wait for the block on the thread (P wait_us)
  deliver the child's proposal -> its arrival at the next builder
          (interval - pa_ms of the grandchild)
and the interval between the two proposals' build starts. idle is pace: the
time the next block's builder had the parent notarized and waited for the
cadence alone. Only full blocks (t >= MIN_T, default 1000) count.
"""
import glob
import os
import re
import statistics as st
import sys

MIN_T = int(os.environ.get('MIN_T', '1000'))


def logs(base, phase):
    out = {}
    for f in sorted(glob.glob(f'{base}/**/validator-*/tempo-node.log', recursive=True)):
        v = int(re.search(r'validator-(\d+)/', f).group(1))
        ph, ls = 0, []
        for line in open(f, errors='replace'):
            if 'Started tempo-node.service' in line:
                ph += 1
            elif ph == phase:
                i = line.find(']: ')
                ls.append(line[i + 3:] if i >= 0 else line)
        out[v] = ls
    return out


def parse(L):
    P, V = {}, {}
    for v, ls in L.items():
        for s in ls:
            if s.startswith('P ') and ' t=' in s:
                p = s.split()
                kv = {}
                for x in p[4:]:
                    if '=' in x:
                        k, y = x.split('=', 1)
                        if y.isdigit():
                            kv[k] = int(y)
                kv['v'] = v
                P[int(p[2])] = kv
            elif s.startswith('node: vx '):
                g = re.match(r'node: vx (\d+) txs=(\d+) us=(\d+) view=\d+ arr_ms=(\d+)', s)
                if g:
                    V[(v, int(g.group(1)))] = (int(g.group(2)), int(g.group(3)), int(g.group(4)))
    return P, V


def q(xs):
    xs = sorted(xs)
    if not xs:
        return '-'
    return f'{st.mean(xs):.0f} / {xs[len(xs) // 2]:.0f} / {xs[min(len(xs) - 1, int(len(xs) * 0.9))]:.0f}'


def phase(base, ph):
    P, V = parse(logs(base, ph))
    rows = []
    for n in sorted(P):
        c = P.get(n + 1)
        p = P[n]
        if c is None or p.get('t', 0) < MIN_T or 'w' not in p or 'w' not in c:
            continue
        b0 = p['w'] - p.get('wait_us', 0) // 1000
        b1 = c['w'] - c.get('wait_us', 0) // 1000
        iv = b1 - b0
        if not 0 < iv < 5000:
            continue
        r = dict(n=n, t=p['t'], iv=iv, pace=c.get('pace_ms', 0), build=c.get('wait_us', 0) / 1000,
                 pa=c.get('pa_ms'), same=c['v'] == p['v'])
        vx = V.get((c['v'], n))
        if vx and r['pa'] is not None:
            r['verify'] = vx[2]
            r['vx_ms'] = vx[1] / 1000
            r['post'] = r['pa'] - r['build'] - r['pace'] - vx[2]
        if r['pa'] is not None:
            r['deliver'] = iv - r['pa'] - r['build']
        rows.append(r)
    if not rows:
        print(f'  phase {ph}: no full blocks')
        return
    T = [r['t'] for r in rows]
    span = sum(r['iv'] for r in rows)
    print(f'  phase {ph}: {len(rows)} heights, txs/block mean {st.mean(T):,.0f}, '
          f'{sum(T) * 1000 / span:,.0f} tx/s over them; ms mean / p50 / p90')
    print(f'    interval {q([r["iv"] for r in rows])}')
    for k in ('deliver', 'verify', 'post', 'pace', 'build'):
        xs = [r[k] for r in rows if k in r]
        extra = ''
        if k == 'verify':
            ex = [r['vx_ms'] for r in rows if 'vx_ms' in r]
            extra = f'  (of it execution, vx us: {q(ex)})' if ex else '  (no vx lines: TL_VXLOG off)'
        print(f'    {k:8s} {q(xs)}{extra}')
    pace = sum(r['pace'] for r in rows)
    print(f'    idle (pace) {100 * pace / span:.1f}% of the heights\' time; next block by the same leader '
          f'{sum(1 for r in rows if r["same"])} of {len(rows)}')


def main():
    base = sys.argv[1]
    phs = [int(x) for x in sys.argv[2:]] or [1, 2]
    for ph in phs:
        phase(base, ph)


if __name__ == '__main__':
    main()
