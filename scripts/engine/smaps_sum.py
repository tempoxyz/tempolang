#!/usr/bin/env python3
"""smaps_sum.py: break a node's anon+shmem down by mapping (lib.sh
SB_SMAPS_KEEP's smaps.peak, load.sh LOAD_SMAPS).

  python3 scripts/engine/smaps_sum.py DIR/smaps.peak [TOP]

Each mapping counts the pages memory.stat charges as anon or shmem, split
by proportional share (Pss) so a page a forked child shares with its parent
counts once: a private mapping its Anonymous pages times Pss/Rss, a shared
anonymous, memfd or SysV mapping (shmem) its Pss; other file mappings are
page cache and count nothing. The anonymous mapping right after the
executable's last mapping is its BSS. Prints the TOP (40) mappings by bytes
(process, start, size, label, MiB), then the total by label and by process
against the dump's anon+shmem (its A line)."""
import collections, re, sys

def main():
    path = sys.argv[1]
    top = int(sys.argv[2]) if len(sys.argv) > 2 else 40
    want = None
    rows = []
    pid = comm = None
    cur = None
    prev_path = ''
    exe = {}
    def flush():
        if cur is None:
            return
        rss, pss, anon = cur['Rss'], cur['Pss'], cur['Anonymous']
        p = cur['path']
        shm = p.startswith('/dev/zero') or p.startswith('/memfd:') or p.startswith('/SYSV') or p.startswith('/dev/shm/')
        if shm:
            b = pss
            kind = 'shmem'
        elif anon:
            b = anon * pss / rss if rss else 0
            kind = 'anon'
        else:
            return
        lab = p or ('bss' if cur['bss'] else 'anon %s MiB' % size_lab(cur['size']))
        rows.append((comm, pid, cur['start'], cur['size'], lab, kind, b * 1024))
    with open(path) as f:
        for line in f:
            if line.startswith('A '):
                want = int(line.split()[2])
                continue
            if line.startswith('P '):
                flush(); cur = None
                parts = line.split()
                pid = parts[1]; comm = parts[2] if len(parts) > 2 else '?'
                prev_path = ''
                continue
            m = re.match(r'^([0-9a-f]+)-([0-9a-f]+) (\S+) \S+ \S+ \S+\s*(.*)$', line)
            if m:
                flush()
                a, b = int(m.group(1), 16), int(m.group(2), 16)
                p = m.group(4).strip()
                bss = (not p) and prev_path and not prev_path.startswith('[') and not prev_path.startswith('/dev') and not prev_path.startswith('/memfd') and prev_end == a
                cur = {'start': a, 'size': b - a, 'path': p, 'bss': bool(bss), 'Rss': 0, 'Pss': 0, 'Anonymous': 0}
                prev_path = p; prev_end = b
                continue
            k, _, v = line.partition(':')
            if cur is not None and k in cur:
                cur[k] = int(v.split()[0])
    flush()
    rows.sort(key=lambda r: -r[6])
    tot = sum(r[6] for r in rows)
    print('%-12s %8s %14s %12s %-8s %10s  %s' % ('process', 'pid', 'start', 'size_MiB', 'kind', 'MiB', 'label'))
    for c, p, s, z, lab, kind, b in rows[:top]:
        print('%-12s %8s %14x %12.1f %-8s %10.1f  %s' % (c, p, s, z / 2**20, kind, b / 2**20, lab))
    by = collections.Counter(); byp = collections.Counter()
    for c, p, s, z, lab, kind, b in rows:
        by[(kind, lab if not lab.startswith('anon ') else 'anon (unnamed) ' + lab[5:])] += b
        byp[c] += b
    print('\nby label:')
    for (kind, lab), b in by.most_common(top):
        print('  %10.1f MiB  %-6s %s' % (b / 2**20, kind, lab))
    print('\nby process:')
    for c, b in byp.most_common():
        print('  %10.1f MiB  %s' % (b / 2**20, c))
    print('\ntotal %.1f MiB (%.2f GiB) over %d mappings' % (tot / 2**20, tot / 2**30, len(rows)))
    if want:
        print('memory.stat anon+shmem at the dump %.1f MiB (%.2f GiB): %.1f%% attributed' % (want / 2**20, want / 2**30, 100 * tot / want))

def size_lab(z):
    return '%.0f' % (z / 2**20) if z >= 2**20 else '%.2f' % (z / 2**20)

if __name__ == '__main__':
    main()
