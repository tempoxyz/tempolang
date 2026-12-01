import re,os,subprocess
os.chdir(os.path.expanduser('~/repos/tl-alloc'))
def span(s,name):
    m=re.search(r'^[^\n]*\bfn %s\(' % re.escape(name), s, re.M); i=m.start(); j=s.index('\n}\n',i)+3; return i,j
def sub_calls(s, old, new): return re.sub(r'(?<![\w.])%s\(' % re.escape(old), new + '(', s)
p='src-tl/store/v2_delta.tl'; s=open(p).read(); i,j=span(s,'v2l_punch_raw'); s=s[:i]+s[j:].lstrip('\n')
s=re.sub(r'(?<![\w.])v2l_punch_raw\(([^()]*)\)', r'os_madv(\1, 9)', s); open(p,'w').write(s)
p='src-tl/xe/xe_sys.tl'; s=open(p).read(); i,j=span(s,'xo_madv')
k=s.rfind('\n\n',0,i)+2; s=s[:k]+s[j:]
open(p,'w').write(s)
for f in subprocess.check_output(['grep','-rl','xo_madv(','src-tl']).decode().split():
    t=open(f).read(); open(f,'w').write(sub_calls(t,'xo_madv','os_madv'))
p='src-tl/store/v3_rt.tl'; s=open(p).read(); i,j=span(s,'v3t_madv_pop')
s=s[:i]+'''@total @span(p, n) fn v3t_madv_pop(p: u64, n: u64, off: u64, len: u64) -> u64 {
    if off > n || len > n - off || len == 0 {
        return 1;
    }
    return os_madv(wadd(p, off), len, 23);
}
'''+s[j:]
open(p,'w').write(s)
for p,a,b in [('src-tl/node/import.tl','through node/hex.tl nd_prefault.','through lib/os.tl os_prefault.'),('src-tl/node/state_disk3_hot.tl','(state_disk3.tl d3_punch)','(lib/os.tl os_madv MADV_REMOVE)'),('src-tl/xe/xe_stage.tl','with xo_populate','with os_prefault')]:
    s=open(p).read(); assert a in s,(p,a); open(p,'w').write(s.replace(a,b))
