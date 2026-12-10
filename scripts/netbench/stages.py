#!/usr/bin/env python3
"""Per-validator stage accounting of a multi-validator run: where each
validator's time goes per included transaction, how full its links are, and
which stage is saturated.

  python3 scripts/netbench/stages.py [--link-gbit G] [--blocks LO:HI] [--json OUT] RUN...

RUN is either an AWS run download (scripts/netbench/aws.sh's per-run dir:
gh run download of the bench-e2e-multi-region workflow; both phases, the
window txgen's first to last block) or a directory of validator logs from a
local or bench-box network (v<i>.log or v<i>-<client>.log as scripts/bench-box/ab.sh leaves them, tests/xe/multi.sh's o<slot> and
e<slot> files, or validator-<i>/tempo-node.log; the window every block with
transactions, or --blocks LO:HI).

What it reads (the more knobs were on, the more columns are filled; a missing
source prints "-"):
  P lines      the leader's build: wait_us (the whole build), s= select, x=
               execute, merge_us, root_us, seal_us, send_us; per block it led
  node: vx     (U 1: --tl.vxlog 1, scripts/harness/tempo) a peer block's
               verify on this validator: us (vt_at's decode, checks,
               execution and roots), arr_ms (its bytes' arrival to the
               verdict), dl_us (the seal of the block before, after its
               vote); with TL_STAGES=1 st= import stages (node/import.tl ST_*;
               ST_IO, the time between imports, is left out)
  XVB          (TL_XE_VERIFY=2) xe verify's phases of a peer block
  F lines      fin_us: the finalization's commit (persist)
  stat line    (sx_validator: conn, every 10 s, at_ms) loop ms: the
               consensus thread's poll and handling per channel (0 votes,
               1 certificates, 2 resolver, 3 blocks, 4 fetch, 5 dkg, 6
               gossip), wait (polls with no message), intake, idle work,
               rest, all; with TL_NETPROF=1 bytes_in / bytes_out per
               channel. Differenced over the stat lines around the window.
  node: mpool  cpu self/fw: the mempool process's and the RPC front
               workers' CPU ms (differenced by its blk field)
  node: tip    cpu self/fw: the consensus process's CPU ms

Per validator, over the window: us per included transaction (the network's
included transactions, so each column is that validator's cost of the whole
chain's throughput) for intake (mempool process CPU), propose (the builds of
the blocks it led, select / execute / merge split out), propagate (send_us
and the consensus thread's block channel handling), verify (vx us on peer
blocks), roots (leader roots, plus verify's receipts and state roots when
TL_STAGES gives them), vote (votes and certificates handled on the consensus
thread, less the verify that runs inside them), seal (leader seal plus the
verified blocks' deferred seals, dl_us), persist (fin_us) and RPC (front
workers' CPU); the busy share of the consensus thread (1 - its waiting polls
over wall time), the mempool process (cores) and the link: payload Mbit/s
in and out (the TL_NETPROF message bytes; TCP and TLS framing not counted)
over --link-gbit (default 12.5: a c6id.8xlarge's NIC).

Then the chain's critical path per height, from the leaders' P lines and the
next leader's vx line for the same block: interval (build start to the next
build start) = build + send + propagate (the next leader's arrival of the
block less its send time) + queued before verify + verify (on the next
leader) + the rest (vote and certificate rounds, the cadence's wait), means
in ms.

Verdict: the saturated resources (a consensus thread or mempool process at
>= 0.90, a link at >= 0.70 of --link-gbit) and the critical path's largest
term. network_bound is yes only when a link is saturated or propagate is the
largest term.
"""
import json, os, re, statistics as st, sys
sys.dont_write_bytecode = True  # no __pycache__ in the checkout
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from breakdown import logs  # noqa: E402

CH = ['votes', 'certs', 'resolver', 'blocks', 'fetch', 'dkg', 'gossip', 'other']
ST = ['io', 'dec', 'hdr', 'body', 'snd', 'pre', 'exec', 'end', 'rroot', 'sroot', 'commit', 'snap']
LOOP = 'loop ms poll ch0-7/handle ch0-7/wait/intake/idle/rest/all'
# TL_BP_V=2's counters on the stat line (node/val_glue.tl vg_bp2_stats)
BP2 = 'bp2 ids/full/miss/amb/built/ldbad/unused/c3skip/hello/stx'
BP2K = BP2.split()[1].split('/')


def grp(s, lab):
    g = re.search(re.escape(lab) + r' ([\d/]+)', s)
    return [int(x) for x in g.group(1).split('/')] if g else None


def kv(s):
    return dict(re.findall(r'(\w+)=([\d.?]+)', s))


def num(x, d=0):
    try:
        return int(x)
    except (TypeError, ValueError):
        try:
            return float(x)
        except (TypeError, ValueError):
            return d


def strip(line):
    i = line.find(']: ')
    return re.sub(r'\x1b\[[0-9;]*m', '', line[i + 3:] if i >= 0 else line).rstrip('\n')


def local_logs(d):
    """Validator logs of a local or box run dir: {index: lines}."""
    out = {}
    for f in sorted(os.listdir(d)):
        p = os.path.join(d, f)
        m = re.fullmatch(r'v(\d+)(?:-\w+)?\.log|o(\d+)|validator-(\d+)', f)
        if not m:
            continue
        if os.path.isdir(p):
            p = os.path.join(p, 'tempo-node.log')
            if not os.path.exists(p):
                continue
        k = next(g for g in m.groups() if g is not None)
        with open(p, errors='replace') as fh:
            ls = [strip(x) for x in fh]
        e = os.path.join(d, f'e{k}')  # tests/xe/multi.sh's stderr
        if f.startswith('o') and os.path.exists(e):
            with open(e, errors='replace') as fh:
                ls += [strip(x) for x in fh]
        out[int(k)] = ls
    return out


class V:
    """One validator's lines, parsed."""

    def __init__(self, ls):
        self.P, self.vx, self.F, self.stat, self.mp, self.tip, self.xvb = {}, {}, {}, [], [], [], {}
        self.bp2 = []
        for s in ls:
            if s.startswith('P ') and ' t=' in s:
                p = s.split()
                if len(p) > 2 and p[2].isdigit():
                    self.P[int(p[2])] = kv(s)
            elif s.startswith('node: vx ') and ' us=' in s:
                g = re.match(r'node: vx (\d+) ', s)
                if g:
                    d = kv(s)
                    stm = re.search(r' st=([\d/]+)', s)
                    if stm:
                        d['st'] = [int(x) for x in stm.group(1).split('/')]
                    self.vx[int(g.group(1))] = d
            elif s.startswith('F ') and ' n=' in s:
                d = kv(s)
                if 'n' in d:
                    self.F[int(d['n'])] = d
            elif s.startswith('XVB '):
                p = s.split()
                if len(p) > 1 and p[1].isdigit():
                    self.xvb[int(p[1])] = kv(s)
            elif s.startswith('sx_validator: conn ') and ' loop ms ' in s:
                lp = grp(s, LOOP)
                self.stat.append(dict(at=(grp(s, 'at_ms') or [0])[0], loop=lp if lp and len(lp) == 21 else None,
                                      bi=grp(s, 'bytes_in ch0-7'), bo=grp(s, 'bytes_out ch0-7'),
                                      sync=grp(s, 'store syncs')))
            elif s.startswith('node: mpool '):
                b, c = grp(s, 'blk'), grp(s, 'cpu self/fw')
                if b and c:
                    self.mp.append((b[0], c))
            elif s.startswith('node: tip '):
                p = s.split()
                c = grp(s, 'cpu self/fw')
                if len(p) > 2 and p[2].isdigit() and c:
                    self.tip.append((int(p[2]), c))
                q = grp(s, BP2)
                if len(p) > 2 and p[2].isdigit() and q and len(q) == len(BP2K):
                    self.bp2.append((int(p[2]), q))


def span(xs, lo, hi, key):
    w = [x for x in xs if lo <= key(x) <= hi]
    return (w[0], w[-1]) if len(w) >= 2 else None


def sub(a, b):
    return [x - y for x, y in zip(a, b)] if a and b and len(a) == len(b) else None


def r2(x, n=2):
    return None if x is None else round(x, n)


def analyse(Vs, lo, hi, txs_total=None, link_gbit=12.5):
    B = {}
    for v, x in Vs.items():
        for n, p in x.P.items():
            if lo <= n <= hi:
                B[n] = (num(p.get('t')), v, p)
    ws = [num(p['w']) for (_, _, p) in B.values() if 'w' in p]
    if len(ws) < 2:
        return None
    t0, t1 = min(ws), max(ws)
    wall_ms = (t1 - t0) or 1
    txs = txs_total or sum(t for t, _, _ in B.values())
    res = dict(lo=lo, hi=hi, blocks=len(B), txs=txs, wall_s=round(wall_ms / 1000, 2),
               tps=round(txs * 1000 / wall_ms), link_gbit=link_gbit, validators={})
    per = lambda us: r2(us / txs) if txs and us is not None else None  # noqa: E731
    for v, x in sorted(Vs.items()):
        r = {}
        led = [p for (_, vv, p) in B.values() if vv == v]
        led_tx = sum(num(p.get('t')) for p in led)
        bs = lambda k, f=1: sum(num(p.get(k)) * f for p in led)  # noqa: E731
        build, sel, exe = bs('wait_us'), bs('s', 1000), bs('x', 1000)
        roots_l, seal_l, merge, send = bs('root_us'), bs('seal_us'), bs('merge_us'), bs('send_us')
        r['led'] = dict(blocks=len(led), txs=led_tx, build_us_tx=r2(build / led_tx) if led_tx else None,
                        exec_us_tx=r2(exe / led_tx) if led_tx else None)
        vx = {n: d for n, d in x.vx.items() if n in B and B[n][1] != v}
        ver_us = sum(num(d.get('us')) for d in vx.values())
        ver_tx = sum(num(d.get('txs')) for d in vx.values())
        dl = sum(num(d.get('dl_us')) for d in vx.values())
        stt = [0] * len(ST)
        for d in vx.values():
            for i, y in enumerate(d.get('st', [])[:len(ST)]):
                stt[i] += y
        roots_v = stt[8] + stt[9]
        arr = [num(d['arr_ms']) for d in vx.values() if d.get('arr_ms', '?') != '?']
        r['verify'] = dict(blocks=len(vx), txs=ver_tx, us_tx=r2(ver_us / ver_tx) if ver_tx else None,
                           arr_ms_mean=r2(st.mean(arr), 1) if arr else None,
                           st_us_tx={ST[i]: r2(stt[i] / ver_tx) for i in range(1, len(ST)) if stt[i]} if any(stt) and ver_tx else None)
        xv = [d for n, d in x.xvb.items() if n in B and B[n][1] != v]
        xt = sum(num(d.get('txs')) for d in xv)
        if xv and xt:
            r['xvb_us_tx'] = {k[:-3]: r2(sum(num(d.get(k)) for d in xv) / xt)
                              for k in ('ld_us', 'prep_us', 'fill_us', 'ring_us', 'k_us', 'end_us')}
        fin = sum(num(d.get('fin_us')) for n, d in x.F.items() if lo <= n <= hi)
        cons = link = None
        scale = 1.0  # the stat lines' span over the window's
        sp = span([s for s in x.stat if s['at']], t0 - 10500, t1 + 10500, lambda s: s['at'])
        if sp:
            a, b = sp
            dt = (b['at'] - a['at']) or 1
            scale = wall_ms / dt
            d = sub(b['loop'], a['loop'])
            if d:
                hand, wait = d[8:16], d[16]
                cons = dict(busy=r2((d[20] - wait) / dt, 3), span_s=r2(dt / 1000, 1),
                            handle_ms={CH[i]: hand[i] for i in range(8)}, poll_ms=sum(d[0:8]), wait_ms=wait,
                            intake_ms=d[17], idle_ms=d[18], rest_ms=d[19])
            bi, bo = sub(b['bi'], a['bi']), sub(b['bo'], a['bo'])
            if bi and bo:
                mi, mo = sum(bi) * 8 / dt / 1000, sum(bo) * 8 / dt / 1000
                link = dict(in_mbit=r2(mi, 1), out_mbit=r2(mo, 1), util=r2(max(mi, mo) / (link_gbit * 1000), 4),
                            out_by_ch={CH[i]: r2(bo[i] * 8 / dt / 1000, 1) for i in range(8) if bo[i]},
                            bytes_out_tx=r2(sum(bo) * scale / txs, 1) if txs else None,
                            bytes_in_tx=r2(sum(bi) * scale / txs, 1) if txs else None,
                            bytes_in_tx_by_ch={CH[i]: r2(bi[i] * scale / txs, 1) for i in range(8) if bi[i]} if txs else None,
                            bytes_out_tx_by_ch={CH[i]: r2(bo[i] * scale / txs, 1) for i in range(8) if bo[i]} if txs else None)
        # TL_BP_V=2's counters (on the tip line) over the window's heights
        s3 = span(x.bp2, lo, hi, lambda e: e[0])
        if s3:
            q = sub(s3[1][1], s3[0][1])
            r['bp2'] = dict(zip(BP2K, q))
            # ids no mempool entry resolved (a miss, or two entries sharing it)
            r['bp2']['unresolved'] = r2((q[2] + q[3]) / q[0], 5) if q[0] else None
        # store sync time from the stat lines (none when no stat line spans the window)
        if sp:
            sa, sb = sp[0].get('sync'), sp[1].get('sync')
            if sa and sb and len(sa) > 1:
                r['store_sync_us'] = sb[1] - sa[1]
        r['consensus'], r['link'] = cons, link

        def cpu(series):
            s2 = span(series, lo, hi, lambda e: e[0])
            if not s2:
                return None
            (n0, c0), (n1, c1) = s2
            f = max(1, hi - lo) / max(1, n1 - n0)
            return [(y - z) * f for y, z in zip(c1, c0)]
        mp, tp = cpu(x.mp), cpu(x.tip)
        r['mempool_cores'] = r2(mp[0] / wall_ms, 3) if mp else None
        r['rpc_cores'] = r2(mp[1] / wall_ms, 3) if mp and len(mp) > 1 else None
        r['consensus_process_cores'] = r2(tp[0] / wall_ms, 3) if tp else None
        vote_us = blk_us = None
        if cons:
            vote_us = max(0.0, (cons['handle_ms']['votes'] + cons['handle_ms']['certs']) * 1000 * scale - ver_us)
            blk_us = cons['handle_ms']['blocks'] * 1000 * scale
        r['us_tx'] = dict(intake=per(mp[0] * 1000) if mp else None, propose=per(build), select=per(sel),
                          execute=per(exe), merge=per(merge), propagate=per(send + (blk_us or 0)),
                          verify=per(ver_us), roots=per(roots_l + roots_v), vote=per(vote_us),
                          seal=per(seal_l + dl), persist=per(fin),
                          rpc=per(mp[1] * 1000) if mp and len(mp) > 1 else None)
        busy = {}
        if cons:
            busy['consensus_thread'] = cons['busy']
        if r['mempool_cores'] is not None:
            busy['mempool_cores'] = r['mempool_cores']
        if link:
            busy['link'] = link['util']
        r['busy'] = busy
        th = dict(consensus_thread=0.90, mempool_cores=0.90, link=0.70)
        r['saturated'] = [k for k, y in busy.items() if y >= th[k]]
        res['validators'][v] = r
    res['critical'] = critical(Vs, B)
    res['verdict'] = verdict(res)
    return res


def critical(Vs, B):
    rows = []
    ns = sorted(B)
    for n, m in zip(ns, ns[1:]):
        if m != n + 1:
            continue
        t, v, p = B[n]
        _, v2, q = B[m]
        if 'w' not in p or 'w' not in q:
            continue
        b0 = num(p['w']) - num(p.get('wait_us')) / 1000
        b1 = num(q['w']) - num(q.get('wait_us')) / 1000
        iv = b1 - b0
        if not 0 < iv < 10000:
            continue
        r = dict(txs=t, interval=iv, build=num(p.get('wait_us')) / 1000, send=num(p.get('send_us')) / 1000)
        d = Vs[v2].vx.get(n) if v2 != v else None
        if d and 'w' in d and d.get('arr_ms', '?') != '?':
            at = num(d['w'])
            r['propagate'] = max(0.0, at - num(d['arr_ms']) - num(p['w']))
            r['verify'] = num(d.get('us')) / 1000
            r['queued'] = max(0.0, num(d['arr_ms']) - r['verify'])
            r['rest'] = b1 - at
        rows.append(r)
    if not rows:
        return None
    full = [r for r in rows if 'propagate' in r]
    out = dict(heights=len(rows), with_vx=len(full), txs_mean=round(st.mean(r['txs'] for r in rows)),
               interval_ms=r2(st.mean(r['interval'] for r in rows), 1), build_ms=r2(st.mean(r['build'] for r in rows), 1),
               send_ms=r2(st.mean(r['send'] for r in rows), 2))
    for k in ('propagate', 'queued', 'verify', 'rest'):
        if full:
            out[k + '_ms'] = r2(st.mean(r[k] for r in full), 1)
    return out


def verdict(res):
    sat = [f'v{v} {s}' for v, r in res['validators'].items() for s in r['saturated']]
    c = res['critical'] or {}
    terms = {k: c[k + '_ms'] for k in ('build', 'send', 'propagate', 'queued', 'verify', 'rest') if c.get(k + '_ms') is not None}
    big = max(terms, key=terms.get) if terms else None
    links = [r['link']['util'] for r in res['validators'].values() if r.get('link')]
    return dict(saturated=sat, largest_term=big,
                largest_term_share=r2(terms[big] / c['interval_ms'], 3) if big and c.get('interval_ms') else None,
                max_link_util=max(links) if links else None,
                network_bound=any(s.endswith(' link') for s in sat) or big == 'propagate')


COLS = ['intake', 'propose', 'propagate', 'verify', 'roots', 'vote', 'seal', 'persist', 'rpc']


def show(name, r):
    if not r:
        print(f'== {name}: no P lines in the window')
        return
    print(f"== {name}: blocks {r['lo']}..{r['hi']}, {r['txs']:,} txs over {r['wall_s']} s ({r['tps']:,} tx/s); link {r['link_gbit']} Gbit/s")
    print('  us/tx (of all included)  ' + ' '.join(f'{c:>9}' for c in COLS) + '  | busy: consensus thread, mempool cores, link')
    f = lambda x: '        -' if x is None else f'{x:9.2f}'  # noqa: E731
    for v, x in r['validators'].items():
        b = x['busy']
        print(f"  v{v:<2} led {x['led']['blocks']:>3} verified {x['verify']['blocks']:>3} " + ' '.join(f(x['us_tx'][c]) for c in COLS)
              + f"  | {b.get('consensus_thread', '-')}, {b.get('mempool_cores', '-')}, {b.get('link', '-')}")
    for v, x in r['validators'].items():
        u, l, c = x['us_tx'], x['link'], x['consensus']
        p = [f"v{v}: build select {u['select']} execute {u['execute']} merge {u['merge']} us/tx"]
        if x['led']['build_us_tx'] is not None:
            p.append(f"per tx it led: build {x['led']['build_us_tx']} execute {x['led']['exec_us_tx']}")
        if x['verify']['us_tx'] is not None:
            p.append(f"verify per verified tx {x['verify']['us_tx']}, arrival to verdict {x['verify']['arr_ms_mean']} ms")
        if x['verify'].get('st_us_tx'):
            p.append('verify stages ' + ' '.join(f'{k} {y}' for k, y in x['verify']['st_us_tx'].items()))
        if x.get('xvb_us_tx'):
            p.append('xe verify ' + ' '.join(f'{k} {y}' for k, y in x['xvb_us_tx'].items()))
        if l:
            p.append(f"link in/out {l['in_mbit']}/{l['out_mbit']} Mbit/s ({100 * l['util']:.2f}%), out by channel {l['out_by_ch']}, "
                     f"bytes a tx in/out {l['bytes_in_tx']}/{l['bytes_out_tx']}")
            bt = l.get('bytes_in_tx_by_ch') or {}
            if bt:
                p.append(f"bytes a tx in: ch3 blocks {bt.get('blocks', 0)}, ch6 gossip and parts {bt.get('gossip', 0)}")
        if x.get('bp2'):
            q = x['bp2']
            p.append(f"bp2 ids {q['ids']} unresolved {q['unresolved']} (miss {q['miss']}, amb {q['amb']}), blocks built {q['built']} unused {q['unused']}, ch3 skipped {q['c3skip']}")
        if c:
            p.append(f"consensus thread ms over {c['span_s']} s: handle {c['handle_ms']} wait {c['wait_ms']} intake {c['intake_ms']} idle {c['idle_ms']} rest {c['rest_ms']}")
        if x['rpc_cores'] is not None:
            p.append(f"cores: RPC workers {x['rpc_cores']}, consensus process {x['consensus_process_cores']}")
        print('    ' + '; '.join(p))
    c = r['critical']
    if c:
        s = (f"  critical path, mean ms over {c['heights']} heights ({c['txs_mean']:,} txs a block): interval {c['interval_ms']} = "
             f"build {c['build_ms']} + send {c['send_ms']}")
        if 'propagate_ms' in c:
            s += (f" + propagate {c['propagate_ms']} + queued {c['queued_ms']} + verify {c['verify_ms']}"
                  f" + rest (vote, certificate, cadence) {c['rest_ms']} ({c['with_vx']} heights with the next leader's vx)")
        else:
            s += ' + rest (no vx lines: --tl.vxlog 1 splits it)'
        print(s)
    d = r['verdict']
    print(f"  verdict: saturated {', '.join(d['saturated']) or 'none'}; largest term {d['largest_term']} ({d['largest_term_share']} of the interval); "
          f"max link util {d['max_link_util']}; network-bound: {'yes' if d['network_bound'] else 'no'}")


def main():
    a = sys.argv[1:]
    gbit, blk, jout, runs, out = 12.5, None, None, [], {}
    while a:
        x = a.pop(0)
        if x == '--link-gbit':
            gbit = float(a.pop(0))
        elif x == '--blocks':
            lo, hi = a.pop(0).split(':')
            blk = (int(lo), int(hi))
        elif x == '--json':
            jout = a.pop(0)
        else:
            runs.append(x)
    for run in runs:
        R = f'{run}/tempo-bench-e2e-multi-region-results'
        if os.path.isdir(R):
            ca = f'{R}/cloud-artifacts'
            base = next((os.path.join(ca, z) for z in sorted(os.listdir(ca)) if os.path.isdir(os.path.join(ca, z))), None) if os.path.isdir(ca) else None
            # the phases in the order they ran (run-order.txt, run-pairs > 1:
            # baseline-1 feature-1 baseline-2 ...): the ph-th node start
            try:
                order = open(f'{R}/run-order.txt').read().split()
            except FileNotFoundError:
                order = ['baseline-1', 'feature-1']
            for ph, name in enumerate(order, 1):
                try:
                    d = json.load(open(f'{R}/{name}/txgen-report.json'))
                except FileNotFoundError:
                    continue
                lo, hi = blk or (d['run_stats']['start_block'], d['run_stats']['end_block'])
                Vs = {v: V(ls) for v, ls in logs(base, ph).items()}
                txs = None if blk else sum(b['tx_count'] for b in d['blocks'])
                r = analyse(Vs, lo, hi, txs, gbit)
                show(f'{run} {name}', r)
                out[f'{run} {name}'] = r
        else:
            Vs = {v: V(ls) for v, ls in local_logs(run).items()}
            if blk:
                lo, hi = blk
            else:
                ns = [n for x in Vs.values() for n, p in x.P.items() if num(p.get('t')) > 0]
                lo, hi = (min(ns), max(ns)) if ns else (0, 0)
            r = analyse(Vs, lo, hi, None, gbit)
            show(run, r)
            out[run] = r
    if jout:
        with open(jout, 'w') as f:
            json.dump(out, f, indent=1)


if __name__ == '__main__':
    main()
