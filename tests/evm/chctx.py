#!/usr/bin/env python3
"""Adds "tx chctx <hash>" before each "run" of a tl-exec line-protocol file.

The fee build (tests/evm/diff_fee_build.sh) links the node's handler.tl, whose
TIP20ChannelReserve open reads channel_open_context_hash:
keccak256(encode_for_signing || sender) (tempo handler/config.rs
resolve_fee_context). The node derives it from the pooled tx; the exec build has
no pooled tx, so this computes it from the case's tx lines.
tl-evm-ref ignores the line (revm derives it). Needs pycryptodome.
usage: chctx.py < in.proto > out.proto
"""
import sys
from Crypto.Hash import keccak

def k256(b):
    h = keccak.new(digest_bits=256); h.update(b); return h.digest()

def ib(v):
    if v == 0: return b''
    return v.to_bytes((v.bit_length() + 7) // 8, 'big')

def rlp(x):
    if isinstance(x, list):
        p = b''.join(rlp(i) for i in x)
        return (bytes([0xc0 + len(p)]) if len(p) < 56 else bytes([0xf7 + len(ib(len(p)))]) + ib(len(p))) + p
    if len(x) == 1 and x[0] < 0x80: return x
    return (bytes([0x80 + len(x)]) if len(x) < 56 else bytes([0xb7 + len(ib(len(x)))]) + ib(len(x))) + x

def num(s): return int(s, 16) if s.startswith('0x') else int(s)
def hb(s):
    s = s[2:] if s.startswith('0x') else s
    return bytes.fromhex(s) if s not in ('', '-') else b''
def a20(s): return num(s).to_bytes(20, 'big')

def sighash(t):
    ty = t.get('type', 0)
    to = b'' if t.get('to') in (None, '-') else a20(t['to'])
    data = t.get('data', b'')
    al = [[a, [k.to_bytes(32, 'big') for k in ks]] for a, ks in t['access']]
    n, g, v = ib(t.get('nonce', 0)), ib(t.get('gas', 0)), ib(t.get('value', 0))
    if ty == 0:
        f = [n, ib(t.get('gasprice', 0)), g, to, v, data]
        if 'chain' in t: f += [ib(t['chain']), b'', b'']
        return rlp(f)
    ch = ib(t.get('chain', 1))
    if ty == 1:
        return b'\x01' + rlp([ch, n, ib(t.get('gasprice', 0)), g, to, v, data, al])
    f = [ch, n, ib(t.get('maxprio', 0)), ib(t.get('maxfee', 0)), g, to, v, data, al]
    if ty == 2: return b'\x02' + rlp(f)
    if ty == 4:
        return b'\x04' + rlp(f + [[[ib(c), a, ib(nn), ib(y), ib(r), ib(s)] for c, a, nn, y, r, s in t['auths']]])
    return None

def fresh(): return {'access': [], 'auths': []}

t = fresh()
out = sys.stdout
for line in sys.stdin:
    w = line.split()
    if w and w[0] == 'case': t = fresh()
    elif len(w) >= 3 and w[0] == 'tx':
        k, s = w[1], w[2]
        if k == 'chctx': continue
        if k in ('type', 'nonce', 'gas', 'value', 'gasprice', 'maxfee', 'maxprio'): t[k] = num(s)
        elif k == 'chainid': t['chain'] = num(s)
        elif k == 'to': t['to'] = s
        elif k == 'from': t['from'] = a20(s)
        elif k == 'data': t['data'] = hb(s)
        elif k == 'access': t['access'].append([a20(s), []])
        elif k == 'key': t['access'][-1][1].append(num(s))
        elif k == 'auth': t['auths'].append((num(w[2]), a20(w[3]), num(w[4]), num(w[5]), num(w[6]), num(w[7])))
    elif w and w[0] == 'run':
        try:
            e = sighash(t)
            if e is not None and 'from' in t:
                out.write('tx chctx 0x' + k256(e + t['from']).hex() + '\n')
        except (OverflowError, ValueError, IndexError):
            pass
    out.write(line)
