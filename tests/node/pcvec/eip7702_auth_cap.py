# Writes tests/node/pcvec/eip7702_auth_cap.txt: EIP-7702 (type 0x04)
# transactions with more authorizations than their gas limit can pay. Tempo
# leaves a list longer than min(gas_limit, 30,000,000) / 12,500 (the T1+
# per-authorization intrinsic gas, which no fork undercuts) unrecovered, and
# the intrinsic-gas check rejects it before any authority is read, so a bad
# signature past that budget changes nothing. Beside them: the list at the
# budget (recovered, still short of intrinsic gas), and lists whose gas limit
# is exactly their intrinsic gas (accepted; a bad signature is skipped) or
# one short of it (invalid). Each at T0 (25,000 per authorization) and T15
# (12,500, plus 250,000 for an authorization of nonce 0). The authorities
# exist with nonce 1 and sign nonce 1, so T15 charges them 12,500 each.
# usage: python3 tests/node/pcvec/eip7702_auth_cap.py > tests/node/pcvec/eip7702_auth_cap.txt
# Standard library only: keccak256, secp256k1 signing and RLP as in
# tests/node/pcvec/aa_t14_prewarm.py.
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
def sign_rsv(h,sk):
    z=int.from_bytes(h,'big'); k=int.from_bytes(keccak(sk.to_bytes(32,'big')+h),'big')%N
    R=mul(G,k); r=R[0]%N; s=pow(k,-1,N)*(z+r*sk)%N; rec=R[1]&1
    if s>N//2: s=N-s; rec^=1
    return r, s, rec
def hdr(l,o):
    if l<56: return bytes([o+l])
    lb=l.to_bytes((l.bit_length()+7)//8,'big'); return bytes([o+55+len(lb)])+lb
def enc(x):
    if isinstance(x,bytes):
        if len(x)==1 and x[0]<0x80: return x
        return hdr(len(x),0x80)+x
    p=b''.join(enc(y) for y in x); return hdr(len(p),0xc0)+p
def addr(pub): return keccak(pub[0].to_bytes(32,'big')+pub[1].to_bytes(32,'big'))[12:]
def be(n): return n.to_bytes((n.bit_length()+7)//8,'big') if n else b''
def key(i): return int.from_bytes(keccak(b'tests/node/pcvec/eip7702_auth_cap/'+bytes([i])),'big')%N

DELEGATE=bytes.fromhex('0000000000000000000000000000000000001000')
def auth(i, nonce=1, bad=False):
    # chain 0 (any chain); bad: s = 0, which no authority recovers from
    r,s,y=sign_rsv(keccak(b'\x05'+enc([b'', DELEGATE, be(nonce)])), key(i))
    if bad: s=0
    return 'tx auth 0x0 0x%s %#x %#x %#x %#x' % (DELEGATE.hex(), nonce, y, r, s)
def authority(i): return addr(mul(G, key(i)))

PRESTATE=['acct 0x20c0000000000000000000000000000000000000 0x0 0x0 0xef',
    'acct 0xfeec000000000000000000000000000000000000 0x0 0x0 0xef',
    'acct 0x403c000000000000000000000000000000000000 0x0 0x0 0xef',
    'slot 0x20c0000000000000000000000000000000000000 0x2 0x506174685553440000000000000000000000000000000000000000000000000e',
    'slot 0x20c0000000000000000000000000000000000000 0x3 0x506174685553440000000000000000000000000000000000000000000000000e',
    'slot 0x20c0000000000000000000000000000000000000 0x4 0x5553440000000000000000000000000000000000000000000000000000000006',
    'slot 0x20c0000000000000000000000000000000000000 0x7 0x10000000000000000000000000000000000000000',
    'slot 0x20c0000000000000000000000000000000000000 0x8 0x3e7fffffffffffffc18',
    'slot 0x20c0000000000000000000000000000000000000 0xd 0xffffffffffffffffffffffffffffffff',
    'acct 0x00000000000000000000000000000000000000a0 0x1 0x0 -',
    'slot 0x20c0000000000000000000000000000000000000 0x68c48441bdb7b64317a541daa2e106727a0e09ed148b8aa3bc66e2f083bc0553 0xde0b6b3a7640000',
    'acct 0x0000000000000000000000000000000000001000 0x1 0x0 0x00',
    'env coinbase 0x00000000000000000000000000000000000000c0', 'env number 0x1', 'env timestamp 0x3e8',
    'env gaslimit 0x1c9c380', 'env basefee 0x2540be400', 'env prevrandao 0x20000']

PER_AUTH={'T0': 25000, 'T15': 12500}
def case(fork, label, gas, n, bad=(), nonce=1):
    out=['case %s 7702 auth cap %s' % (fork, label), 'fork %s' % fork] + PRESTATE
    if nonce:
        out += ['acct 0x%s 0x1 0x0 -' % authority(i).hex() for i in range(n)]
    out += ['tx type 0x4', 'tx from 0x00000000000000000000000000000000000000a0',
            'tx to 0x0000000000000000000000000000000000001000', 'tx nonce 0x1', 'tx value 0x0',
            'tx data -', 'tx gas %#x' % gas, 'tx maxfee 0x2540be400', 'tx maxprio 0x0']
    out += [auth(i, nonce, i in bad) for i in range(n)] + ['run']
    return out

GAS=100000          # budget: 100,000 / 12,500 = 8 authorizations
out=[]
for fork in ('T0', 'T15'):
    exact=21000+8*PER_AUTH[fork]
    budget=exact//12500
    out += case(fork, 'over budget 9 at gas 100000', GAS, 9)
    out += case(fork, 'over budget 9 at gas 100000 first signature bad', GAS, 9, bad=(0,))
    out += case(fork, 'over budget 9 at gas 100000 every signature bad', GAS, 9, bad=range(9))
    out += case(fork, 'at budget 8 at gas 100000', GAS, 8)
    out += case(fork, 'over budget %d at gas %d' % (budget+1, exact), exact, budget+1)
    out += case(fork, 'over budget %d at gas %d first signature bad' % (budget+1, exact), exact, budget+1, bad=(0,))
    out += case(fork, 'at budget %d at gas %d' % (budget, exact), exact, budget)
    out += case(fork, 'exact intrinsic 8 at gas %d' % exact, exact, 8)
    out += case(fork, 'exact intrinsic 8 at gas %d first signature bad' % exact, exact, 8, bad=(0,))
    out += case(fork, 'short intrinsic 8 at gas %d' % (exact-1), exact-1, 8)
# nonce-0 authorizations: T15 also charges each 250,000 (a new account)
out += case('T15', 'over budget 9 at gas 100000 nonce 0', GAS, 9, nonce=0)
out += case('T15', 'exact intrinsic 8 at gas 2121000 nonce 0', 2121000, 8, nonce=0)
out += case('T15', 'short intrinsic 8 at gas 2120999 nonce 0', 2120999, 8, nonce=0)
print('\n'.join(out))
