#!/usr/bin/env python3
# pc_jit.tl's run-time x86-64 (sha256 compression with the SHA extensions,
# the cpuid probe; the blake2f and scalar sha256 code is crypto/x86_jit.tl's,
# checked by tests/crypto/x86) against
# GNU binutils: an independent model of both generators writes AT&T
# assembly, GNU as assembles it, and objdump's disassembly of that must
# equal objdump's disassembly of the bytes pc_jit.tl generates (dumped by
# src-tl/exec/drivers/pcjitdump.tl), instruction by instruction, with jump
# targets as instruction indices (as may pick other encodings, e.g. disp8;
# pc_jit always writes disp32, which objdump shows as 0x0(base) for 0).
# Usage: tests/evm/pc_jit_check.py <pcjitdump binary>
import os, re, subprocess, sys, tempfile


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
    for key, name, gen in (('n', 'sha256-ni', shani), ('c', 'cpuid', cpuid)):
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

