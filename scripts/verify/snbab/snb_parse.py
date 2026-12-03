#!/usr/bin/env python3
# snbab metrics from each run's node log and xe_box.sh show line: python3 -I snb_parse.py RESULTS_DIR TAG...
import sys, re, json, os, subprocess
d = sys.argv[1]
def kv(line):
    return {m.group(1): m.group(2) for m in re.finditer(r'(\w+)=(\S+)', line)}
def num(x):
    try: return float(x)
    except Exception: return None
out = []
for tag in sys.argv[2:]:
    p = os.path.join(d, tag + '.nodelog')
    r = {'tag': tag}
    if not os.path.exists(p): r['missing'] = True; out.append(r); continue
    seal_max = 0; seal_over = 0; seal_over100 = 0; nblk = 0; nonempty = 0; stop4 = 0; sealw_sum = 0; sealw_max = 0; bp0 = 0
    bpcap_n = 0; fin_max = 0; fin_over = 0; ring_max = 0; stx = None; stx2 = None; lw = 0; keepno = 0; refused40 = 0; ndb_on = None
    Pw = {}; Xn = {}
    for line in open(p, errors='replace'):
        if line.startswith('P '):
            f = line.split()
            if len(f) > 3 and f[1].isdigit():
                k = kv(line); Pw[int(f[1])] = int(k.get('w', 0))
        if line.startswith('XP '):
            k = kv(line); nblk += 1
            f = line.split(); Xn[int(f[1])] = int(num(k.get('n', '0')) or 0)
            s_ = num(k.get('seal_us', '0')) or 0
            seal_max = max(seal_max, s_); seal_over += s_ > 1e6; seal_over100 += s_ > 1e5
            if (num(k.get('n', '0')) or 0) > 0: nonempty += 1
            if k.get('stop') == '4': stop4 += 1
            w = num(k.get('sealw_us', '0')) or 0; sealw_sum += w; sealw_max = max(sealw_max, w)
            bp0 = max(bp0, num(k.get('bp0', '0')) or 0)
            if k.get('bpcap', '-') not in ('-', ''): bpcap_n += 1
            ring_max = max(ring_max, num(k.get('ring_mib', '0')) or 0)
        elif line.startswith('F '):
            k = kv(line); f = num(k.get('fin_us', '0')) or 0
            fin_max = max(fin_max, f); fin_over += f > 1e6
        elif line.startswith('state_disk3 stx '): stx = kv(line)
        elif line.startswith('stx2 ') or ' stx2 ' in line[:20]: stx2 = kv(line)
        if 'L waited' in line: lw += 1
        if 'the seal keeps no entry' in line: keepno += 1
        if 'ndb refused at open: 40' in line: refused40 += 1
    r.update(blocks=nblk, nonempty=nonempty, seal_max_ms=round(seal_max / 1000, 1), seals_over_1s=seal_over, seals_over_100ms=seal_over100,
             stop4=stop4, xp_sealw_sum_us=int(sealw_sum), xp_sealw_max_us=int(sealw_max), bp0=int(bp0), bpcap_blocks=bpcap_n,
             ring_mib_max=ring_max, fin_max_ms=round(fin_max / 1000, 1), fin_over_1s=fin_over, l_waited_lines=lw, keep_refused_lines=keepno, ndb_refused40=refused40)
    bl = sorted(n for n in Xn if n in Pw)
    ne = [n for n in bl if Xn[n] > 0]
    if len(ne) > 1:
        k = [n for n in bl if ne[0] <= n <= ne[-1]]
        span = (Pw[k[-1]] - Pw[k[0]]) / 1000
        tx = sum(Xn[n] for n in k[1:])
        bt = sorted(Pw[b] - Pw[a] for a, b in zip(k, k[1:]))
        q = lambda x: bt[min(len(bt) - 1, int(len(bt) * x))]
        cum = 0; t99 = None; tot = sum(Xn[n] for n in k)
        for n in k:
            cum += Xn[n]
            if cum >= 0.99 * tot: t99 = (Pw[n] - Pw[k[0]]) / 1000; break
        r['active_s99'] = round(t99, 1) if t99 else None
        r['active_tps99'] = round(0.99 * tot / t99, 1) if t99 else None
        r.update(nl_txs=tx, nl_span_s=round(span, 1), nl_tps=round(tx / span, 1) if span else None, nl_block_p50_ms=q(.5), nl_block_p99_ms=q(.99), nl_block_max_ms=bt[-1])
    if stx:
        for f in ('waits', 'lwait_us', 'lwaits', 'sealw_us', 'snbref', 'bpn', 'bpmin1', 'bpon', 'merges', 'mergemax'): r['stx_' + f] = stx.get(f)
    if stx2:
        for f in ('stalls', 'stall_ms', 'stall_max_ms', 'st_lay', 'st_byt', 'st_wal'): r['stx2_' + f] = stx2.get(f)
    sh = os.path.join(d, tag + '.show')
    if os.path.exists(sh):
        k = kv(open(sh).read())
        r['tps'] = k.get('tps'); r['block_p50_ms'] = k.get('block_p50_ms'); r['block_p99_ms'] = k.get('block_p99_ms'); r['gate_mhz'] = k.get('gate_mhz')
        r['oom'] = k.get('oom'); r['cpu_us_tx'] = k.get('cpu_us_tx'); r['anon_shmem_pct'] = k.get('anon_shmem_pct')
        m = re.search(r'mem_events_high/max/oom/oom_kill=(\\S+)', open(sh).read()); r['mem_events'] = m.group(1) if m else None
    out.append(r)
for r in out: print(json.dumps(r))
