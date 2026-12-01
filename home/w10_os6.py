import os,re
os.chdir(os.path.expanduser('~/repos/tl-alloc'))
B=os.path.expanduser('~/w10/base/')
def span(s,name):
    m=re.search(r'^[^\n]*\bfn %s\(' % re.escape(name), s, re.M); i=m.start(); j=s.index('\n}\n',i)+3; return i,j
for f,names in [('src-tl/store/r3_sys.tl',['r3s_shm','r3s_wof']),('src-tl/store/v2_delta.tl',['v2l_shm']),('src-tl/store/v2_import.tl',['v2i_shm']),('src-tl/store/v2_root.tl',['v2r_shm']),('src-tl/store/v2_wal_file.tl',['v2wd_shm']),('src-tl/store/v3_rt.tl',['v3t_shm','v3t_wof']),('src-tl/xe/xe_sys.tl',['xo_wof']),('src-tl/xe/xe_st.tl',['xs_wof','xs_pmap'])]:
    s=open(f).read(); b=open(B+f).read()
    for n in names:
        i,j=span(s,n); bi,bj=span(b,n)
        s=s[:i]+b[bi:bj]+s[j:]
    open(f,'w').write(s)
p='src-tl/lib/os.tl'; s=open(p).read()
s=s.replace('@total @span(return, n) fn os_map(','@total fn os_map(').replace('@total @span(return, n) fn os_region(','@total fn os_region(')
open(p,'w').write(s)
