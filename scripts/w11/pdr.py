
import struct,sys,collections,bisect
f=open(sys.argv[1],'rb').read()
assert f[:8]==b'PERFILE2'
hsz,attr_size=struct.unpack_from('<QQ',f,8)
attrs_off,attrs_sz,data_off,data_sz=struct.unpack_from('<QQQQ',f,24)
# first attr
st=struct.unpack_from('<IIQQQ',f,attrs_off)  # type,size,config,period,sample_type
sample_type=st[4]
ip=[]; o=data_off; end=data_off+data_sz
while o<end:
  t,misc,sz=struct.unpack_from('<IHH',f,o)
  if sz==0: break
  if t==9:
    p=o+8
    if sample_type & (1<<16): p+=8
    if sample_type & 1: ip.append(struct.unpack_from('<Q',f,p)[0])
  o+=sz
S=[l.split() for l in open(sys.argv[2]) if len(l.split())==2]
A=[int(a,16) for a,_ in S]; N=[n for _,n in S]
fn=sys.argv[3]
lo=A[N.index(fn)]; hi=A[N.index(fn)+1]
c=collections.Counter(x for x in ip if lo<=x<hi)
print('samples',len(ip),'in',fn,sum(c.values()), hex(lo),hex(hi))
for a,v in sorted(c.items()): print(hex(a),v)
