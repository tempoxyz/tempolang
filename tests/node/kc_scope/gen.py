# Writes the key-authorization call-scope vectors for tests/node/kc_scope:
# one node vector per case and fork, each a block of one root-signed 0x76
# transaction whose key authorization carries the case's allowed_calls,
# signed with a fixed test key, over a pre-state that funds its sender.
# usage: python3 gen.py <template vector .txt.gz> <out dir>
# The template supplies the block (its header fields are replaced and its
# consensus context dropped). Standard library only: keccak256, secp256k1
# signing and RLP are below.
import sys, gzip, os
# keccak256, secp256k1 sign/recover and RLP, standard library only.
RC=[0x0000000000000001,0x0000000000008082,0x800000000000808A,0x8000000080008000,0x000000000000808B,0x0000000080000001,0x8000000080008081,0x8000000000008009,0x000000000000008A,0x0000000000000088,0x0000000080008009,0x000000008000000A,0x000000008000808B,0x800000000000008B,0x8000000000008089,0x8000000000008003,0x8000000000008002,0x8000000000000080,0x000000000000800A,0x800000008000000A,0x8000000080008081,0x8000000000008080,0x0000000080000001,0x8000000080008008]
ROT=[[0,36,3,41,18],[1,44,10,45,2],[62,6,43,15,61],[28,55,25,21,56],[27,20,39,8,14]]
M=(1<<64)-1
def rol(x,n): return ((x<<n)|(x>>(64-n)))&M if n else x
def kf(A):
    for rc in RC:
        C=[A[x][0]^A[x][1]^A[x][2]^A[x][3]^A[x][4] for x in range(5)]
        D=[C[(x-1)%5]^rol(C[(x+1)%5],1) for x in range(5)]
        A=[[A[x][y]^D[x] for y in range(5)] for x in range(5)]
        B=[[0]*5 for _ in range(5)]
        for x in range(5):
            for y in range(5): B[y][(2*x+3*y)%5]=rol(A[x][y],ROT[x][y])
        A=[[B[x][y]^((~B[(x+1)%5][y])&B[(x+2)%5][y]) for y in range(5)] for x in range(5)]
        A[0][0]^=rc
    return A
def keccak(data):
    r=136; d=bytearray(data)+b'\x01'
    while len(d)%r: d+=b'\x00'
    d[-1]|=0x80
    A=[[0]*5 for _ in range(5)]
    for o in range(0,len(d),r):
        for i in range(r//8):
            A[i%5][i//5]^=int.from_bytes(d[o+8*i:o+8*i+8],'little')
        A=kf(A)
    return b''.join(A[i%5][i//5].to_bytes(8,'little') for i in range(4))
P=2**256-2**32-977; N=0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141
G=(0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798,0x483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8)
def add(p,q):
    if p is None: return q
    if q is None: return p
    if p[0]==q[0] and (p[1]+q[1])%P==0: return None
    if p==q: l=3*p[0]*p[0]*pow(2*p[1],-1,P)%P
    else: l=(q[1]-p[1])*pow(q[0]-p[0],-1,P)%P
    x=(l*l-p[0]-q[0])%P; return (x,(l*(p[0]-x)-p[1])%P)
def mul(p,k):
    r=None
    while k:
        if k&1: r=add(r,p)
        p=add(p,p); k>>=1
    return r
def addr(pub): return keccak(pub[0].to_bytes(32,'big')+pub[1].to_bytes(32,'big'))[12:]
def sign(h,sk):
    z=int.from_bytes(h,'big'); k=int.from_bytes(keccak(sk.to_bytes(32,'big')+h),'big')%N
    R=mul(G,k); r=R[0]%N; s=pow(k,-1,N)*(z+r*sk)%N; rec=R[1]&1
    if s>N//2: s=N-s; rec^=1
    return r.to_bytes(32,'big')+s.to_bytes(32,'big')+bytes([27+rec])
def recover(h,sig):
    r=int.from_bytes(sig[:32],'big'); s=int.from_bytes(sig[32:64],'big'); v=sig[64]; v=v-27 if v>=27 else v
    x=r; y2=(x**3+7)%P; y=pow(y2,(P+1)//4,P)
    if y&1!=v: y=P-y
    z=int.from_bytes(h,'big'); ri=pow(r,-1,N)
    Q=add(mul((x,y),s*ri%N),mul(G,(-z*ri)%N)); return addr(Q)
def item(b,i):
    p=b[i]
    if p<0x80: return ('s',i,i+1)
    if p<0xb8: l=p-0x80; return ('s',i+1,i+1+l)
    if p<0xc0: ll=p-0xb7; l=int.from_bytes(b[i+1:i+1+ll],'big'); return ('s',i+1+ll,i+1+ll+l)
    if p<0xf8: l=p-0xc0; return ('l',i+1,i+1+l)
    ll=p-0xf7; l=int.from_bytes(b[i+1:i+1+ll],'big'); return ('l',i+1+ll,i+1+ll+l)
def dec(b,i=0):
    t,s,e=item(b,i)
    if t=='s': return b[s:e], e
    out=[]; j=s
    while j<e:
        v,j=dec(b,j); out.append(v)
    return out, e
def hdr(l,o):
    if l<56: return bytes([o+l])
    lb=l.to_bytes((l.bit_length()+7)//8,'big'); return bytes([o+55+len(lb)])+lb
def enc(x):
    if isinstance(x,bytes):
        if len(x)==1 and x[0]<0x80: return x
        return hdr(len(x),0x80)+x
    p=b''.join(enc(y) for y in x); return hdr(len(p),0xc0)+p
def be(n): return n.to_bytes((n.bit_length()+7)//8,'big') if n else b''
def tx_hash(f):   # 0x76 signing hash, no fee payer: fields 0..13 (11 = 0x80)
    g=list(f[:14]); g[11]=b''; return keccak(b'\x76'+enc(g))

SK = int.from_bytes(keccak(b'tests/node/kc_scope'), 'big') % N
SENDER = addr(mul(G, SK))
CHAIN = 42431
T = bytes.fromhex('20c0000000000000000000000000000000000000')   # pathUSD
NT = bytes.fromhex('1234000000000000000000000000000000000000')  # not a TIP-20
R1 = bytes.fromhex('11' * 20)
R2 = bytes.fromhex('22' * 20)
Z = bytes(20)
XFER, APPR, MEMO = bytes.fromhex('a9059cbb'), bytes.fromhex('095ea7b3'), bytes.fromhex('95777d59')
BURN, ZSEL = bytes.fromhex('42966c68'), bytes(4)
# name, allowed_calls [(target, [(selector, [recipients])])], 1 = tempo accepts
CASES = [
    ('ok_transfer_recipient', [(T, [(XFER, [R1])])], 1),
    ('ok_memo_two', [(T, [(MEMO, [R1, R2])])], 1),
    ('ok_any_recipient', [(T, [(ZSEL, [])])], 1),
    ('ok_no_rules', [(T, [])], 1),
    ('ok_two_targets', [(T, [(APPR, [R2])]), (NT, [(BURN, [])])], 1),
    ('ok_non_tip20_unconstrained', [(NT, [(XFER, [])])], 1),
    ('bad_recipient_rule_selector', [(T, [(ZSEL, [Z])])], 0),
    ('bad_burn_with_recipient', [(T, [(BURN, [R1])])], 0),
    ('bad_zero_target', [(Z, [])], 0),
    ('bad_dup_target', [(T, []), (NT, []), (T, [])], 0),
    ('bad_dup_selector', [(T, [(XFER, []), (APPR, []), (XFER, [])])], 0),
    ('bad_zero_recipient', [(T, [(XFER, [R1, Z])])], 0),
    ('bad_dup_recipient', [(T, [(APPR, [R1, R2, R1])])], 0),
    ('bad_non_tip20_recipient', [(NT, [(XFER, [R1])])], 0),
    ('bad_second_scope', [(T, [(XFER, [R1])]), (NT, [(MEMO, [R2])])], 0),
]
FORKS = [('T4', 1778767200), ('T11', 1788962400), ('T13', 1793286000)]

def tx_hash(f):   # 0x76 signing hash with no fee payer
    g = list(f[:14]); g[11] = b''; return keccak(b'\x76' + enc(g))

def mktx(calls):
    ka = [be(CHAIN), b'', bytes.fromhex('050964a9cbb491230abbbde99f05a7f02db600cc'), be(0x6b05a68e),
          [[T, be(10000), be(60)]],
          [[t, [[s, list(rs)] for s, rs in rules]] for t, rules in calls]]
    f = [be(CHAIN), b'', be(1), be(10000000),
         [[T, b'', bytes.fromhex('42966c68') + (100).to_bytes(32, 'big')]],
         [], be(1), b'', b'', b'', b'', b'', [], [ka, sign(keccak(enc(ka)), SK)]]
    f.append(sign(tx_hash(f), SK))
    return b'\x76' + enc(f)

def main():
    tmpl = gzip.open(sys.argv[1], 'rt').read().split('\n')
    raw = bytes.fromhex([l for l in tmpl if l.startswith('R ')][0][2:].strip()[2:])
    out = sys.argv[2]
    bal = keccak(bytes(12) + SENDER + (9).to_bytes(32, 'big'))   # TIP-20 balances (slot 9)
    for name, calls, _ in CASES:
        tx = mktx(calls)
        for fk, ts in FORKS:
            blk, _ = dec(raw)
            h = blk[0]; del h[4:]
            inner = h[3]
            inner[2] = Z; inner[8] = be(1); inner[9] = be(30000000); inner[11] = be(ts); inner[15] = b''
            h[0] = be(30000000); h[2] = b''
            blk[1] = [tx]
            with open(os.path.join(out, '%s.%s.txt' % (name, fk)), 'w') as o:
                o.write('C %d\nB 1 0x%s 1\n' % (CHAIN, '00' * 32))
                o.write('A 0x%s %064x 0 0xef\n' % (T.hex(), 0))
                o.write('S 0x%s %064x %064x\n' % (T.hex(), 4, int('555344' + '00' * 28 + '06', 16)))
                o.write('S 0x%s %s %064x\n' % (T.hex(), bal.hex(), 1000000))
                o.write('R 0x%s\n' % enc(blk).hex())
    with open(os.path.join(out, 'cases'), 'w') as o:
        for name, _, ok in CASES:
            for fk, _ in FORKS:
                o.write('%s.%s %d\n' % (name, fk, ok))

main()
