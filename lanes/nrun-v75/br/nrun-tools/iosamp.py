#!/usr/bin/env python3
# iosamp.py OUT [IV_S]: every IV_S (0.1) s, every process whose exe is
# sx_validator_full: ppid, start, utime+stime (ticks), and /proc/<pid>/io
# (read_bytes, write_bytes, rchar, wchar). Per pid keeps its first and last
# sample; writes OUT.pids.jsonl (one line per pid, when it vanishes or at
# exit) and OUT.tot.jsonl (every 1 s: per pid cumulative counters).
import os, sys, time, json, signal
out = sys.argv[1]; iv = float(sys.argv[2]) if len(sys.argv) > 2 else 0.1
CLK = os.sysconf('SC_CLK_TCK')
def rd(p):
    try:
        with open(p, 'rb') as f: return f.read().decode('latin1')
    except Exception: return None
def sample(pid):
    s = rd('/proc/%d/stat' % pid); io = rd('/proc/%d/io' % pid)
    if not s or not io: return None
    i = s.rfind(')'); f = s[i + 2:].split()
    d = {k: int(v) for k, v in (l.split(': ') for l in io.strip().split('\n'))}
    return {'ppid': int(f[1]), 'start': int(f[19]), 'st': f[0],
            'cpu_ms': (int(f[11]) + int(f[12])) * 1000 // CLK,
            'rb': d.get('read_bytes', 0), 'wb': d.get('write_bytes', 0), 'rc': d.get('rchar', 0), 'wc': d.get('wchar', 0),
            'cwb': d.get('cancelled_write_bytes', 0)}
live = {}
pf = open(out + '.pids.jsonl', 'w'); tf = open(out + '.tot.jsonl', 'w')
def flush_pid(pid):
    r = live.pop(pid); pf.write(json.dumps(r) + '\n'); pf.flush()
stop = [False]
signal.signal(signal.SIGTERM, lambda *a: stop.__setitem__(0, True))
signal.signal(signal.SIGINT, lambda *a: stop.__setitem__(0, True))
nt = 0
while not stop[0]:
    now = time.time(); seen = set()
    for d in os.listdir('/proc'):
        if not d.isdigit(): continue
        pid = int(d)
        try: e = os.readlink('/proc/%d/exe' % pid)
        except Exception: continue
        if 'sx_validator_full' not in e: continue
        x = sample(pid)
        if x is None: continue
        seen.add(pid)
        if pid in live and live[pid]['start'] != x['start']: flush_pid(pid)
        if pid not in live:
            live[pid] = {'pid': pid, 'ppid': x['ppid'], 'start': x['start'], 't0': round(now, 3), 'first': x}
        live[pid]['t1'] = round(now, 3); live[pid]['last'] = x
    for pid in [p for p in live if p not in seen]: flush_pid(pid)
    if now >= nt:
        nt = now + 1.0
        tf.write(json.dumps({'t': round(now, 3), 'p': {p: [r['last']['cpu_ms'], r['last']['rb'], r['last']['wb']] for p, r in live.items()}}) + '\n'); tf.flush()
    time.sleep(iv)
for pid in list(live): flush_pid(pid)
pf.close(); tf.close()
