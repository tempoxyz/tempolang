#!/usr/bin/env python3
# Extracts the RFC 9380 test vectors for BLS12381G1_XMD:SHA-256_SSWU_RO_
# (appendix J.9.1) and expand_message_xmd(SHA-256) (appendix K.1) from
# rfc9380.txt into driver lines (tests/crypto/bls/rfc9380_g1.txt):
#   50 #msg #dst len #uniform_bytes        expand_message_xmd
#   51 #msg #dst u0 u1                     hash_to_field
#   53 u Qx Qy                             map_to_curve (iso mapped)
#   52 #msg #dst Px Py                     hash_to_G1
# Usage: extract_rfc9380.py rfc9380.txt > rfc9380_g1.txt
import sys, re
L = open(sys.argv[1]).read().split('\n')
def section(start, end):
    i = next(k for k, l in enumerate(L) if l.startswith(start))
    j = next(k for k in range(i + 1, len(L)) if L[k].startswith(end))
    return L[i:j]
def fields(lines):
    head = {}
    blocks, cur, key = [head], None, None
    for l in lines:
        m = re.match(r'^   (\S+)\s+=\s?(.*)$', l)
        if m:
            key, val = m.group(1), m.group(2).strip()
            if key == 'msg':
                cur = {}; blocks.append(cur)
            (cur if cur is not None else head)[key] = val
        elif key and l.startswith('             ') and cur is not None:
            cur[key] += l.strip()
        elif not l.strip():
            key = None
    return blocks
def hx(b): return '#' + b.hex()
out = []
s = fields(section('J.9.1.', 'J.9.2.'))
dst = s[0]['dst'].encode()
for b in s[1:]:
    msg = b['msg'].encode()
    out.append('52 %s %s %s %s' % (hx(msg), hx(dst), b['P.x'], b['P.y']))
    out.append('51 %s %s %s %s' % (hx(msg), hx(dst), b['u[0]'], b['u[1]']))
    out.append('53 %s %s %s' % (b['u[0]'], b['Q0.x'], b['Q0.y']))
    out.append('53 %s %s %s' % (b['u[1]'], b['Q1.x'], b['Q1.y']))
s = fields(section('K.1.', 'K.2.'))
dst = s[0]['DST'].encode()
for b in s[1:]:
    msg = b['msg'].encode()
    n = int(b['len_in_bytes'], 16)
    out.append('50 %s %s %x #%s' % (hx(msg), hx(dst), n, b['uniform_bytes']))
print('\n'.join(out))

