#!/usr/bin/env python3
# pc_jit.tl's run-time x86-64 (blake2f rounds, sha256 compression scalar and
# with the SHA extensions, the cpuid probe) against
# GNU binutils: an independent model of both generators writes AT&T
# assembly, GNU as assembles it, and objdump's disassembly of that must
# equal objdump's disassembly of the bytes pc_jit.tl generates (dumped by
# src-tl/exec/drivers/pcjitdump.tl), instruction by instruction, with jump
# targets as instruction indices (as may pick other encodings, e.g. disp8;
# pc_jit always writes disp32, which objdump shows as 0x0(base) for 0).
# Usage: tests/evm/pc_jit_check.py <pcjitdump binary>
import os, re, subprocess, sys, tempfile

R64 = ['rax','rcx','rdx','rbx','rsp','rbp','rsi','rdi'] + ['r%d' % i for i in range(8, 16)]
R32 = ['eax','ecx','edx','ebx','esp','ebp','esi','edi'] + ['r%dd' % i for i in range(8, 16)]
SIGMA = ['0123456789abcdef','ea489fd61c02b753','b8c052fdae367194','7931dcbe265a40f8','905724afe1bc683d',
         '2c6a0b834d75fe19','c51fed4a0763928b','db7ec13950f4862a','6fe9b308c2d714a5','a2847615fb9e3cd0']
GW = ['01230123', '45675674', '89abab89', 'cdeffcde']

def blake():
    entry = [None if c == 'm' else int(c, 16) for c in '01235689abcdmmef']
    loc = entry[:]
    out = ['push %rbx', 'push %rbp', 'push %r12', 'push %r13', 'push %r14', 'push %r15', 'mov %rsi,256(%rdi)']
    out += ['mov %d(%%rdi),%%%s' % (8 * v, R64[r]) for v, r in enumerate(entry) if r is not None]
    out.append('top:')
    w = lambda g, j: int(GW[j][g % 8], 16)
    uses = lambda g, v: any(w(g, j) == v for j in range(4))
    for rnd in range(10):
        for g in range(8):
            for j in range(4):
                x = w(g, j)
                if loc[x] is None:
                    best, bestd = None, 0
                    for u in range(16):
                        if loc[u] is not None and not uses(g, u):
                            d = 1
                            while not uses(g + d, u) and d < 8: d += 1
                            if d > bestd: best, bestd = u, d
                    r = loc[best]
                    out += ['mov %%%s,%d(%%rdi)' % (R64[r], 8 * best), 'mov %d(%%rdi),%%%s' % (8 * x, R64[r])]
                    loc[best], loc[x] = None, r
            a, b, c, d = [R64[loc[w(g, j)]] for j in range(4)]
            mx, my = int(SIGMA[rnd][2 * g], 16), int(SIGMA[rnd][2 * g + 1], 16)
            for m, r1, r2 in ((mx, 32, 24), (my, 16, 63)):
                out += ['add %%%s,%%%s' % (b, a), 'add %d(%%rdi),%%%s' % (128 + 8 * m, a),
                        'xor %%%s,%%%s' % (a, d), 'ror $%d,%%%s' % (r1, d), 'add %%%s,%%%s' % (d, c),
                        'xor %%%s,%%%s' % (c, b), 'ror $%d,%%%s' % (r2, b)]
    for v in range(16):
        if loc[v] is not None and loc[v] != entry[v]: out.append('mov %%%s,%d(%%rdi)' % (R64[loc[v]], 8 * v))
    for v in range(16):
        if entry[v] is not None and loc[v] != entry[v]: out.append('mov %d(%%rdi),%%%s' % (8 * v, R64[entry[v]]))
    out += ['decq 256(%rdi)', 'jne top']
    out += ['mov %%%s,%d(%%rdi)' % (R64[r], 8 * v) for v, r in enumerate(entry) if r is not None]
    out += ['pop %r15', 'pop %r14', 'pop %r13', 'pop %r12', 'pop %rbp', 'pop %rbx', 'ret']
    return out

K = [0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2]

def sha():
    out = ['push %rbx', 'push %r12', 'push %r13', 'push %r14', 'push %r15', 'top:']
    out += ['mov %d(%%rdi),%%%s' % (4 * k, R32[8 + k]) for k in range(8)]
    rr = lambda op, d, s: '%s %%%s,%%%s' % (op, R32[s], R32[d])
    def sig(dst, tmp, v, r1, r2, r3, shr):
        return [rr('mov', dst, v), 'ror $%d,%%%s' % (r1, R32[dst]), rr('mov', tmp, v), 'ror $%d,%%%s' % (r2, R32[tmp]),
                rr('xor', dst, tmp), rr('mov', tmp, v), '%s $%d,%%%s' % ('shr' if shr else 'ror', r3, R32[tmp]), rr('xor', dst, tmp)]
    for i in range(64):
        ra, rb, rc, rd, re_, rf, rg, rh = [8 + ((64 + j - i) % 8) for j in range(8)]
        if i < 16:
            out += ['mov %d(%%rsi),%%eax' % (4 * i), 'bswap %eax']
        else:
            out += ['mov %d(%%rdi),%%ebx' % (32 + 4 * (i - 2))] + sig(0, 2, 3, 17, 19, 10, 1)
            out += ['add %d(%%rdi),%%eax' % (32 + 4 * (i - 7)), 'add %d(%%rdi),%%eax' % (32 + 4 * (i - 16)),
                    'mov %d(%%rdi),%%ebx' % (32 + 4 * (i - 15))] + sig(1, 2, 3, 7, 18, 3, 1) + [rr('add', 0, 1)]
        out.append('mov %%eax,%d(%%rdi)' % (32 + 4 * i))
        out += [rr('add', 0, rh), 'add $0x%x,%%eax' % K[i]] + sig(1, 2, re_, 6, 11, 25, 0)
        out += [rr('add', 0, 1), rr('mov', 1, rf), rr('xor', 1, rg), rr('and', 1, re_), rr('xor', 1, rg), rr('add', 0, 1), rr('add', rd, 0)]
        out += sig(1, 2, ra, 2, 13, 22, 0)
        out += [rr('add', 0, 1), rr('mov', 1, ra), rr('or', 1, rb), rr('and', 1, rc), rr('mov', 2, ra), rr('and', 2, rb),
                rr('or', 1, 2), rr('add', 0, 1), rr('mov', rh, 0)]
    out += ['add %%%s,%d(%%rdi)' % (R32[8 + k], 4 * k) for k in range(8)]
    out += ['add $0x40,%rsi', 'decl 288(%rdi)', 'jne top', 'pop %r15', 'pop %r14', 'pop %r13', 'pop %r12', 'pop %rbx', 'ret']
    return out

def shani():
    X = lambda i: '%%xmm%d' % i
    out = ['movdqu (%rdi),%xmm1', 'movdqu 16(%rdi),%xmm2', 'pshufd $0xb1,%xmm1,%xmm1', 'pshufd $0x1b,%xmm2,%xmm2',
           'movdqa %xmm1,%xmm7', 'palignr $8,%xmm2,%xmm1', 'pblendw $0xf0,%xmm7,%xmm2', 'movdqu 304(%rdi),%xmm8',
           'top:', 'movdqa %xmm1,%xmm9', 'movdqa %xmm2,%xmm10']
    def r4(i, m0, m1, m2, m3):
        o = []
        if i < 16: o += ['movdqu %d(%%rsi),%s' % (4 * i, X(m0)), 'pshufb %%xmm8,%s' % X(m0)]
        o += ['movdqu %d(%%rdi),%%xmm0' % (32 + 4 * i), 'paddd %s,%%xmm0' % X(m0), 'sha256rnds2 %xmm1,%xmm2']
        if 12 <= i < 60: o += ['movdqa %s,%%xmm7' % X(m0), 'palignr $4,%s,%%xmm7' % X(m3), 'paddd %%xmm7,%s' % X(m1), 'sha256msg2 %s,%s' % (X(m0), X(m1))]
        o += ['punpckhqdq %xmm0,%xmm0', 'sha256rnds2 %xmm2,%xmm1']
        if 4 <= i < 52: o.append('sha256msg1 %s,%s' % (X(m0), X(m3)))
        return o
    for i in range(0, 64, 16):
        out += r4(i, 3, 4, 5, 6) + r4(i + 4, 4, 5, 6, 3) + r4(i + 8, 5, 6, 3, 4) + r4(i + 12, 6, 3, 4, 5)
    out += ['paddd %xmm9,%xmm1', 'paddd %xmm10,%xmm2', 'add $0x40,%rsi', 'decl 288(%rdi)', 'jne top',
            'pshufd $0x1b,%xmm1,%xmm1', 'pshufd $0xb1,%xmm2,%xmm2', 'movdqa %xmm1,%xmm7', 'pblendw $0xf0,%xmm2,%xmm1',
            'palignr $8,%xmm7,%xmm2', 'movdqu %xmm1,(%rdi)', 'movdqu %xmm2,16(%rdi)', 'ret']
    return out

def cpuid():
    return ['push %rbx', 'mov %edi,%eax', 'mov %esi,%ecx', 'cpuid', 'shl $32,%rbx', 'mov %eax,%eax', 'or %rbx,%rax', 'pop %rbx', 'ret']


def disasm(objfile, raw):
    cmd = ['objdump', '-d', '-w', '--no-show-raw-insn']
    if raw: cmd = ['objdump', '-D', '-w', '--no-show-raw-insn', '-b', 'binary', '-m', 'i386:x86-64']
    lines = []
    for l in subprocess.run(cmd + [objfile], capture_output=True, text=True, check=True).stdout.split('\n'):
        m = re.match(r'^\s*([0-9a-f]+):\s+(.*)$', l)
        if m: lines.append((int(m.group(1), 16), re.sub(r'\s+', ' ', m.group(2).split('#')[0]).strip()))
    idx = {a: i for i, (a, _) in enumerate(lines)}
    out = []
    for a, t in lines:
        m = re.match(r'^(j\w+) (?:0x)?([0-9a-f]+)\b', t)
        out.append('%s @%s' % (m.group(1), idx.get(int(m.group(2), 16), '?')) if m else t.replace(' 0x0(', ' (').replace(',0x0(', ',('))
    return out

dump = dict(l.split(' ', 1) for l in subprocess.run([sys.argv[1]], capture_output=True, text=True, check=True).stdout.split('\n') if ' ' in l)
bad = 0
with tempfile.TemporaryDirectory() as t:
    for key, name, gen in (('b', 'blake2f', blake), ('s', 'sha256', sha), ('n', 'sha256-ni', shani), ('c', 'cpuid', cpuid)):
        open(os.path.join(t, name + '.s'), 'w').write('.text\n' + '\n'.join(gen()) + '\n')
        subprocess.run(['as', '--64', '-o', os.path.join(t, name + '.o'), os.path.join(t, name + '.s')], check=True)
        open(os.path.join(t, name + '.bin'), 'wb').write(bytes.fromhex(dump[key].strip()))
        want, got = disasm(os.path.join(t, name + '.o'), False), disasm(os.path.join(t, name + '.bin'), True)
        diff = [(i, w, g) for i, (w, g) in enumerate(zip(want, got)) if w != g]
        if len(want) != len(got) or diff:
            bad += 1
            print('%s: MISMATCH (%d vs %d instructions)' % (name, len(want), len(got)), diff[:5])
        else:
            print('%s: %d instructions, %d bytes, match GNU as' % (name, len(got), len(dump[key].strip()) // 2))
sys.exit(1 if bad else 0)

