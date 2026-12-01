
import struct,sys,collections,bisect
f=open('/home/hand/w11prof/cg.data','rb').read()
attrs_off,attrs_sz,data_off,data_sz=struct.unpack_from('<QQQQ',f,24)
sample_type=struct.unpack_from('<IIQQQ',f,attrs_off)[4]
print('sample_type',hex(sample_type))
S=[l.split() for l in open('/home/hand/w11prof/syms') if len(l.split())==2]
A=[int(a,16) for a,_ in S]; N=[n for _,n in S]
J=[]
for l in open('/home/hand/w11prof/jit.map'):
  x=l.split(None,2)
  if len(x)==3: J.append((int(x[0],16),int(x[1],16),x[2].strip()))
def sym(ip):
  if ip>=0xffffffff00000000: return '[k]'
  for a,n,nm in J:
    if a<=ip<a+n: return '[jit]'+nm
  if A[0]<=ip<0x2000000: return N[bisect.bisect_right(A,ip)-1]
  return '[?]'
c=collections.Counter(); c2=collections.Counter(); o=data_off; end=data_off+data_sz; n=0
while o<end:
  t,misc,sz=struct.unpack_from('<IHH',f,o)
  if sz==0: break
  if t==9:
    p=o+8
    if sample_type & (1<<16): p+=8
    ip=struct.unpack_from('<Q',f,p)[0]; p+=8
    if sample_type & 2: p+=8
    if sample_type & 4: p+=8
    if sample_type & 8: p+=8
    if sample_type & 64: p+=8
    if sample_type & 512: p+=8
    if sample_type & 128: p+=8
    if sample_type & 256: p+=8
    if sample_type & 16: pass
    leaf=None
    if sample_type & 32:
      nr=struct.unpack_from('<Q',f,p)[0]; p+=8
      for i in range(nr):
        a=struct.unpack_from('<Q',f,p+8*i)[0]
        if a>=0xfffffffffffff000: continue
        leaf=a; break
    n+=1; c[sym(ip)]+=1
    if leaf is not None: c2[sym(leaf)]+=1
  o+=sz
print('n',n)
print('precise ip      | callchain leaf')
for (k,v),(k2,v2) in zip(c.most_common(30),c2.most_common(30)): print('%5.2f%% %-28s %5.2f%% %s'%(100*v/n,k[:28],100*v2/n,k2))

c3=collections.Counter(); o=data_off
while o<end:
  t,misc,sz=struct.unpack_from('<IHH',f,o)
  if sz==0: break
  if t==9:
    p=o+8
    ip=struct.unpack_from('<Q',f,p)[0]; p+=8+8+8   # ip tid time
    nr=struct.unpack_from('<Q',f,p)[0]; p+=8
    ch=[struct.unpack_from('<Q',f,p+8*i)[0] for i in range(nr)]
    ch=[sym(a) for a in ch if a<0xfffffffffffff000]
    s=sym(ip)
    if s in ('pf_w64','v3t_w','pf_page_ok','d3_scold','v3t_svis','pf_fs_ent'):
      up=[x for x in ch if x!=s and x!='[k]'][:3]
      c3[s+' < '+' < '.join(up)]+=1
  o+=sz
for k,v in c3.most_common(25): print('%5.2f%% %s'%(100*v/n,k))

