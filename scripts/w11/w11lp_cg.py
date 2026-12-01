
import bisect,collections,re,subprocess,sys
S=[l.split() for l in open('/home/ubuntu/syms') if len(l.split())==2]
A=[int(a,16) for a,_ in S]; N=[n for _,n in S]
J=[]
try:
  for l in open('/home/ubuntu/jit.map'):
    f=l.split(None,2)
    if len(f)==3: J.append((int(f[0],16),int(f[1],16),f[2].strip()))
except: pass
def sym(ip):
  if ip>=0xffffffff00000000: return '[k]'
  for a,n,nm in J:
    if a<=ip<a+n: return '[jit]'+nm
  if A[0]<=ip<0x2000000: return N[bisect.bisect_right(A,ip)-1]
  return '[?]'
def samples(path,fields):
  out=subprocess.run(['perf','script','-i',path,'-F',fields],capture_output=True,text=True).stdout
  cur=None
  for l in out.splitlines()+['']:
    if not l.strip():
      if cur and cur['st']: yield cur
      cur=None; continue
    if cur is None: cur={'h':'','st':[]}
    if not l[:1].isspace(): cur['h']=l
    else:
      try: cur['st'].append(sym(int(l.split()[0],16)))
      except: pass
P=lambda c,t,n: [print('%5.2f%% %s'%(100*v/t,k)) for k,v in c.most_common(n)]
mode=sys.argv[1]
if mode=='cg':
  tot=0;k=0;self_=collections.Counter();incl=collections.Counter();kk=collections.Counter();jc=collections.Counter()
  for s in samples('/home/ubuntu/cg.data','ip'):
    st=s['st']; tot+=1; self_[st[0]]+=1
    for f in set(x for x in st if x!='[k]'): incl[f]+=1
    if st[0]=='[k]':
      k+=1; us=[x for x in st if x!='[k]']; kk[' < '.join(us[:5])]+=1
    if st[0].startswith('[jit]'): jc[' < '.join(st[:4])]+=1
  print('samples',tot,'kernel %.2f%%'%(100*k/tot))
  print('-- self'); P(self_,tot,30)
  print('-- kernel by user stack'); P(kk,tot,10)
  print('-- jit stacks'); P(jc,tot,10)
  print('-- inclusive'); P(incl,tot,45)
if mode=='callers':
  name=sys.argv[2]; tot=0; c=collections.Counter()
  for s in samples('/home/ubuntu/cg.data','ip'):
    st=s['st']; tot+=1
    if name in st: i=st.index(name); c[' < '.join(st[i:i+6])]+=1
  P(c,tot,12)
if mode=='sc':
  c=collections.Counter()
  for s in samples('/home/ubuntu/sc.data','event,ip'):
    m=re.search(r'(sys_enter_\w+)',s['h']); c[(m.group(1) if m else '?')+' | '+' < '.join(x for x in s['st'] if x!='[k]')[:200]]+=1
  for k,v in c.most_common(10): print(v,k)
