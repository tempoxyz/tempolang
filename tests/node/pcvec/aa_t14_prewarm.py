# Writes tests/node/pcvec/aa_t14_prewarm.txt: Tempo (0x76) batches whose
# second call targets an account that T14 validation loads (and adds to the
# pre-warmed set): the fee payer, the access key, a configurable delegate
# (a configurable role account) and the granted key. From T14 such a target
# pays the warm access (100) in intrinsic gas; at T13 every later call pays
# 2,600 (configurable roles are invalid before T14). From T14 the key
# authorization's signer is always the sender (admin keys act as plain
# access keys, TIP-1137), so no case targets it apart. Each case is a signed
# envelope ("tx raw", oracle/evm-ref) over a pathUSD prestate that funds
# whoever pays the fee.
# usage: python3 tests/node/pcvec/aa_t14_prewarm.py > tests/node/pcvec/aa_t14_prewarm.txt
# Standard library only: keccak256, secp256k1 signing and RLP as in
# tests/node/kc_scope/gen.py.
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
def sign_rsv(h,sk):
    z=int.from_bytes(h,'big'); k=int.from_bytes(keccak(sk.to_bytes(32,'big')+h),'big')%N
    R=mul(G,k); r=R[0]%N; s=pow(k,-1,N)*(z+r*sk)%N; rec=R[1]&1
    if s>N//2: s=N-s; rec^=1
    return r, s, rec
def sign(h,sk):      # a primitive secp256k1 signature: r || s || 27 + parity
    r,s,rec=sign_rsv(h,sk)
    return r.to_bytes(32,'big')+s.to_bytes(32,'big')+bytes([27+rec])
def hdr(l,o):
    if l<56: return bytes([o+l])
    lb=l.to_bytes((l.bit_length()+7)//8,'big'); return bytes([o+55+len(lb)])+lb
class Raw(bytes): pass   # already encoded
def enc(x):
    if isinstance(x,Raw): return bytes(x)
    if isinstance(x,bytes):
        if len(x)==1 and x[0]<0x80: return x
        return hdr(len(x),0x80)+x
    p=b''.join(enc(y) for y in x); return hdr(len(p),0xc0)+p
def be(n): return n.to_bytes((n.bit_length()+7)//8,'big') if n else b''
def key(tag): return int.from_bytes(keccak(b'tests/node/pcvec/aa_t14_prewarm/'+tag),'big')%N

CHAIN=1
PATH_USD=bytes.fromhex('20c0000000000000000000000000000000000000')
KEYCHAIN=bytes.fromhex('aaaaaaaa00000000000000000000000000000000')
BASEFEE=0x2540be400
S_SK, F_SK, K1_SK, K2_SK = key(b'sender'), key(b'fee payer'), key(b'access key'), key(b'granted key')
S, F, K1, K2 = (addr(mul(G,k)) for k in (S_SK, F_SK, K1_SK, K2_SK))
A=bytes.fromhex('00000000000000000000000000000000000000a1')   # the first call's target
B=bytes.fromhex('00000000000000000000000000000000000000b1')   # a cold later target

def ka(key_id, account=None):
    # KeyAuthorization [chain_id, key_type (Secp256k1), key_id, expiry?,
    # limits?, allowed_calls?, witness?, is_admin?, account?]: trailing
    # absent fields omitted, inner ones 0x80
    f=[be(CHAIN), b'', key_id]
    if account is not None: f += [b'', b'', b'', b'', b'', account]
    return f
def signed_ka(f, sk): return [f, sign(keccak(enc(f)), sk)]

# A configurable account of one owner (weight 1, threshold 1), unregistered:
# its address derives from the initial configuration.
O_SK=key(b'owner')
O=addr(mul(G,O_SK))
SALT=keccak(b'tests/node/pcvec/aa_t14_prewarm/salt')
CFG=[SALT, b'', b'\x01', [[O, b'\x01']]]
D=keccak(b'tempo:configurable-account:account'+SALT+bytes([1,1])+O+b'\x01')[12:]
def ca_sig(inner_digest):
    # 0x05 || rlp([account, config, [owner approvals]]); owners approve
    # keccak(domain || inner digest || account || version)
    dg=keccak(b'tempo:configurable-account:signature'+inner_digest+D+(0).to_bytes(8,'big'))
    return b'\x05'+enc([D, CFG, [sign(dg, O_SK)]])

def mktx(targets, fee_payer_sk=None, kauth=None, keychain_sk=None, delegate=False):
    calls=[[t, b'', b''] for t in targets]
    def fields(fp_field, fee_token):
        f=[be(CHAIN), b'', be(BASEFEE), be(1000000), calls, [], b'', be(1), b'', b'', fee_token, fp_field, []]
        if kauth is not None: f.append(kauth)
        return f
    sponsored = fee_payer_sk is not None
    # the sender's hash: a placeholder byte for a fee payer, whose fee token it skips
    sig_hash=keccak(b'\x76'+enc(fields(Raw(b'\x00') if sponsored else b'', b'' if sponsored else PATH_USD)))
    fp=b''
    if sponsored:
        fp_hash=keccak(b'\x78'+enc(fields(S, PATH_USD)))
        r,s,rec=sign_rsv(fp_hash, fee_payer_sk)
        fp=[be(rec), be(r), be(s)]
    if delegate:     # keychain V2 signed by the configurable delegate D
        sig=b'\x04'+S+ca_sig(keccak(b'\x04'+sig_hash+S))
    elif keychain_sk is None:
        sig=sign(sig_hash, S_SK)
    else:   # keychain V2: the access key signs keccak(0x04 || sig_hash || user)
        sig=b'\x04'+S+sign(keccak(b'\x04'+sig_hash+S), keychain_sk)
    return b'\x76'+enc(fields(fp, PATH_USD)+[sig])

def slot_of(a, n): return keccak(bytes(12)+a+n.to_bytes(32,'big'))
def kc_slot(account, key_id): return keccak(bytes(12)+key_id+keccak(bytes(12)+account+bytes(32)))

def prestate(payer, keys=()):
    L=['acct 0x20c0000000000000000000000000000000000000 0x0 0x0 0xef',
       'acct 0xfeec000000000000000000000000000000000000 0x0 0x0 0xef',
       'acct 0x403c000000000000000000000000000000000000 0x0 0x0 0xef',
       'acct %s 0x0 0x0 0xef' % ('0x'+KEYCHAIN.hex()),
       'slot 0x20c0000000000000000000000000000000000000 0x2 0x506174685553440000000000000000000000000000000000000000000000000e',
       'slot 0x20c0000000000000000000000000000000000000 0x3 0x506174685553440000000000000000000000000000000000000000000000000e',
       'slot 0x20c0000000000000000000000000000000000000 0x4 0x5553440000000000000000000000000000000000000000000000000000000006',
       'slot 0x20c0000000000000000000000000000000000000 0x7 0x10000000000000000000000000000000000000000',
       'slot 0x20c0000000000000000000000000000000000000 0x8 0x3e7fffffffffffffc18',
       'slot 0x20c0000000000000000000000000000000000000 0xd 0xffffffffffffffffffffffffffffffff',
       'acct 0x%s 0x1 0x0 -' % S.hex(),
       'slot 0x20c0000000000000000000000000000000000000 0x%s 0xde0b6b3a7640000' % slot_of(payer, 9).hex()]
    for k, ty in keys:
        # AuthorizedKey: signature type ty, expiry u64::MAX (none), limits off, live
        v=((1<<64)-1)<<8 | ty
        L.append('slot 0x%s 0x%s %#x' % (KEYCHAIN.hex(), kc_slot(S, k).hex(), v))
    return L

ENV=['env coinbase 0x00000000000000000000000000000000000000c0', 'env number 0x1', 'env timestamp 0x3e8',
     'env gaslimit 0x1c9c380', 'env basefee %#x' % BASEFEE, 'env prevrandao 0x20000']

CASES=[
    # (label, targets, payer, keychain keys, tx options)
    ('fee payer target', [A, F], F, [], dict(fee_payer_sk=F_SK)),
    ('fee payer, cold target', [A, B], F, [], dict(fee_payer_sk=F_SK)),
    ('access key target', [A, K1], S, [(K1, 0)], dict(keychain_sk=K1_SK)),
    ('access key, cold target', [A, B], S, [(K1, 0)], dict(keychain_sk=K1_SK)),
    ('granted key target', [A, K2], S, [], dict(kauth=signed_ka(ka(K2), S_SK))),
    ('key authorization signer (sender) target', [A, S], S, [], dict(kauth=signed_ka(ka(K2), S_SK))),
    ('configurable delegate target', [A, D], S, [(D, 3)], dict(delegate=True)),
    ('configurable delegate, cold target', [A, B], S, [(D, 3)], dict(delegate=True)),
    ('repeated target after a validation one', [A, F, F], F, [], dict(fee_payer_sk=F_SK)),
]

out=[]
for fork in ('T13', 'T14'):
    for label, targets, payer, keys, opt in CASES:
        out.append('case %s aa batch %s' % (fork, label))
        out.append('fork %s' % fork)
        out += prestate(payer, keys)
        out += ENV
        out.append('tx raw 0x%s' % mktx(targets, **opt).hex())
        out.append('run')
print('\n'.join(out))
