#!/usr/bin/env python3
"""n4_steady.py: the steady-state window of a scripts/netbench/n4.sh run, by
scripts/bench/steady.py's rule (single-node's docs/BENCH.md).

usage: python3 scripts/netbench/n4_steady.py <W> [offered]

The blocks are validator 0's finalized heights (its F lines' n= and hash),
each with its proposer's P line (any validator's log): txs from t= (none: empty), the
timestamp from w= (the proposal's wall clock, ms). They go to steady.py run
(WARM_S 10, DRAIN_S 5, FULL_TXS 32392: an 8 MiB block of n4's transfers), so
the window leaves out the signing ramp and the pool's drain. Also prints
included (every finalized transaction), offered (the second argument, the
transactions n4 fed) and lost = offered - included (expired in the pools or
refused), and full = the window's blocks at FULL_TXS.
"""
import glob, json, os, re, subprocess, sys

W = sys.argv[1]
offered = int(sys.argv[2]) if len(sys.argv) > 2 else 0
full_txs = int(os.environ.get('FULL_TXS', '32392'))
P = {}
for f in glob.glob(f'{W}/validator-*/tempo-node.log'):
    for s in open(f, errors='replace'):
        if s.startswith('P ') and ' w=' in s:
            p = s.split()
            t = re.search(r' t=(\d+)', s); w = re.search(r' w=(\d+)', s)
            P[p[3]] = (int(t.group(1)) if t else 0, int(w.group(1)))   # an empty block's P has no t=
fin = {}
for s in open(f'{W}/validator-0/tempo-node.log', errors='replace'):
    m = re.match(r'^F \d+ ([0-9a-f]{64}) (?:.* )?n=(\d+)', s)
    if m:
        fin[int(m.group(2))] = m.group(1)
bl = []
for n in sorted(fin):
    if fin[n] in P:
        t, w = P[fin[n]]
        bl.append({'number': n, 'timestamp_ms': w, 'txs': t})
inc = sum(b['txs'] for b in bl)
path = f'{W}/blocks-n4.jsonl'
with open(path, 'w') as o:
    for b in bl:
        o.write(json.dumps(b) + '\n')
env = dict(os.environ, FULL_TXS=str(full_txs))
r = subprocess.run([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), '../bench/steady.py'), 'run', path],
                   capture_output=True, text=True, env=env)
st = r.stdout.strip()
kv = dict(x.split('=', 1) for x in st.split() if '=' in x)
win = []
if 'blocks' in kv and 'error' not in kv:
    tx = [b for b in bl if b['txs'] > 0]
    t0 = tx[0]['timestamp_ms'] + float(os.environ.get('WARM_S', 10)) * 1000
    t1 = tx[-1]['timestamp_ms'] - float(os.environ.get('DRAIN_S', 5)) * 1000
    win = [b for b in bl if t0 <= b['timestamp_ms'] <= t1]
nfull = sum(1 for b in win if b['txs'] >= full_txs)
print(f'{st} full={nfull}/{len(win)} included={inc} offered={offered} lost={offered - inc if offered else "?"}')
