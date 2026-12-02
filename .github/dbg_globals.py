# Largest global arrays (var name: [T; N]) across src-tl, with N's constants resolved.
import os, re, sys
root = sys.argv[1]
consts, vars_ = {}, []
cre = re.compile(r'^\s*const\s+([A-Za-z0-9_]+)\s*(?::\s*[A-Za-z0-9_]+)?\s*=\s*([^;/]+)')
vre = re.compile(r'^\s*var\s+([A-Za-z0-9_]+)\s*:\s*\[\s*(u8|u16|u32|u64|i64)\s*;\s*([^\]]+)\]')
for d, _, fs in os.walk(root):
    for f in fs:
        if not f.endswith('.tl'):
            continue
        p = os.path.join(d, f)
        for line in open(p, errors='replace'):
            m = cre.match(line)
            if m:
                consts[m.group(1)] = m.group(2).strip()
            m = vre.match(line)
            if m:
                vars_.append((p, m.group(1), m.group(2), m.group(3).strip()))
def ev(s, depth=0):
    if depth > 20:
        raise ValueError(s)
    e = re.sub(r'[A-Za-z_][A-Za-z0-9_]*', lambda m: '(' + str(ev(consts[m.group(0)], depth + 1)) + ')' if m.group(0) in consts else m.group(0), s)
    return int(eval(e, {'__builtins__': {}}))
w = {'u8': 1, 'u16': 2, 'u32': 4, 'u64': 8, 'i64': 8}
out = []
for p, n, t, s in vars_:
    try:
        out.append((ev(s) * w[t], p, n, s))
    except Exception:
        pass
out.sort(reverse=True)
for b, p, n, s in out[:25]:
    print('%8.2f GiB  %s  %s  [%s]' % (b / 2**30, n, p, s))
