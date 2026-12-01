#!/usr/bin/env python3
# mk.py results.json: markdown tables (per run, per-arm medians) for the NRUN A/B
import json, sys, statistics as st
R = json.load(open(sys.argv[1]))
def arm(r): return r['run'].split('-n')[1]
def f(x, d=1):
    return '-' if x is None else (f'{x:,.0f}' if d == 0 else f'{x:.{d}f}')
def row(r):
    io = r['io']; m = r['mstat']
    def g(ph, k): return m.get(ph, {}).get(k)
    return {
     'tps_c': r['cold_tps'], 'tps_w': r['warm_tps'], 'p99_w': float(r['warm_p99'] or 'nan'),
     'merges': r['x_merges'], 'longest_s': r['x_merge_dur_max_ms'] / 1000,
     'wr_c': io['cold']['writer']['wr_kb_tx'], 'wr_w': io['warm']['writer']['wr_kb_tx'],
     'rd_c': io['cold']['all']['rd_kb_tx'], 'rd_w': io['warm']['all']['rd_kb_tx'],
     'cpu_c': io['cold']['all']['cpu_us_tx'], 'cpu_w': io['warm']['all']['cpu_us_tx'],
     'ncpu_c': float(r['cold_cpu_us_tx']), 'ncpu_w': float(r['warm_cpu_us_tx']),
     'peak': r['cg_peak_gb'], 'asp': r['mem']['anon_shmem_peak_gib'], 'asp_pct': r['mem']['anon_shmem_pct'], 'fpk': r['mem']['file_peak_gib'], 'sf_w': int(r['send_failed'][1] or 0),
     **{f'{k}_{p[0]}': g(p, k) for p in ('cold', 'warm') for k in ('nonce_share_pw', 'nonce_share_pr', 'nonce_share_ns', 'nonce_pw_per_merge', 'nonce_pr_per_merge', 'all_pw_per_merge', 'all_pr_per_merge', 'nonce_ns_ms_per_merge', 'nr_fb', 'nr_srca', 'nr_fill_pm_med', 'nr_whole', 'nr_keep', 'nr_inval', 'n')},
    }
rows = [(r['run'], arm(r), row(r)) for r in R]
H1 = '| run | NRUN | tx/s cold / warm | warm p99 ms | merges, longest s | merge writer dev write KB/tx c / w | merge-child dev read KB/tx c / w | merge CPU us/tx c / w | node cg CPU us/tx c / w | cg peak GB | warm send_failed |'
def l1(name, a, x):
    return f"| {name} | {a} | {f(x['tps_c'],0)} / {f(x['tps_w'],0)} | {f(x['p99_w'],0)} | {f(x['merges'],0)}, {f(x['longest_s'])} | {f(x['wr_c'],2)} / {f(x['wr_w'],2)} | {f(x['rd_c'],2)} / {f(x['rd_w'],2)} | {f(x['cpu_c'])} / {f(x['cpu_w'])} | {f(x['ncpu_c'])} / {f(x['ncpu_w'])} | {f(x['peak'],2)} | {f(x['sf_w'],0)} |"
H2 = '| run | NRUN | phase | merges | Nonce share of FS pw / preads / ns | Nonce pw / merge | Nonce preads / merge | all pw / merge | all preads / merge | Nonce FS ms / merge | nr_srca | nr_fb | nr_whole | fill_pm med |'
def l2(name, a, x):
    o = []
    for p in ('c', 'w'):
        def s(k, d=1):
            v = x.get(f'{k}_{p}'); return f(v, d)
        pct = lambda k: '-' if x.get(f'{k}_{p}') is None else f"{100*x[f'{k}_{p}']:.1f}%"
        o.append(f"| {name} | {a} | {'cold' if p=='c' else 'warm'} | {s('n',0)} | {pct('nonce_share_pw')} / {pct('nonce_share_pr')} / {pct('nonce_share_ns')} | {s('nonce_pw_per_merge',0)} | {s('nonce_pr_per_merge',0)} | {s('all_pw_per_merge',0)} | {s('all_pr_per_merge',0)} | {s('nonce_ns_ms_per_merge',0)} | {s('nr_srca',0)} | {s('nr_fb',0)} | {s('nr_whole',0)} | {s('nr_fill_pm_med',0)} |")
    return o
def med(xs, k):
    v = [x[k] for x in xs if x.get(k) is not None]
    return st.median(v) if v else None
out = ['## Per run', H1, '|' + '---|' * 11] + [l1(n, a, x) for n, a, x in rows]
arms = sorted(set(a for _, a, _ in rows))
out += ['', '## Per-arm medians', H1.replace('| run |', '| arm (N) |'), '|' + '---|' * 11]
M = {}
for a in arms:
    xs = [x for _, b, x in rows if b == a]
    M[a] = {k: med(xs, k) for k in xs[0]}
    out.append(l1(f'NRUN={a} (N={len(xs)})', a, M[a]))
    out.append(f"| range | | {f(min(x['tps_c'] for x in xs),0)}-{f(max(x['tps_c'] for x in xs),0)} / {f(min(x['tps_w'] for x in xs),0)}-{f(max(x['tps_w'] for x in xs),0)} | {f(min(x['p99_w'] for x in xs),0)}-{f(max(x['p99_w'] for x in xs),0)} | | | | | | | |")
out += ['', '## X mstat per phase (summed over the phase\'s adopted merges; per merge = sum / merges)', H2, '|' + '---|' * 14]
for n, a, x in rows: out += l2(n, a, x)
out += ['', '## X mstat per-arm medians', H2.replace('| run |', '| arm |'), '|' + '---|' * 14]
for a in arms: out += l2('median', a, M[a])
H3 = '| run | NRUN | anon+shmem peak GiB (% of max) | file peak GiB | memory.events high / max / oom / oom_kill | refault_file | pgmajfault | verdict (rule de911927) | xe_box rescore |'
out += ['', '## Memory (node cgroup, MEM_CAP=24G)', H3, '|' + '---|' * 9]
for r in R:
    mm = r['mem']
    out.append(f"| {r['run']} | {arm(r)} | {f(mm['anon_shmem_peak_gib'],2)} ({f(mm['anon_shmem_pct'])}%) | {f(mm['file_peak_gib'],2)} | {mm['ev_high']} / {mm['ev_max']} / {mm['ev_oom']} / {mm['ev_oom_kill']} | {mm['refault_file']} | {mm['pgmajfault']} | {mm['verdict']} | {(mm['rescore'] or '-').split(' (was')[0].split('rescore: ')[-1]} |")
print('\n'.join(out))
json.dump(M, open(sys.argv[1] + '.medians.json', 'w'), indent=1)
