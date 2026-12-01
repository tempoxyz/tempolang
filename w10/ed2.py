
import re,os,subprocess
os.chdir(os.path.expanduser('~/repos/tl-os2'))
M={'r3s_shm':('0','R3S_HALT'),'v2i_shm':('0','V2I_HALT'),'v2r_shm':('0','V2R_HALT'),'v2wd_shm':('0','78'),'v2l_shm':('1','78'),'v3t_shm':('1','V3T_HALT')}
files=subprocess.check_output(['git','grep','-lE',r'\b(r3s_shm|v2i_shm|v2r_shm|v2wd_shm|v2l_shm|v3t_shm)\(','--','src-tl']).decode().split()
tot=0
for f in files:
    s=open(f).read(); out=[]; i=0
    pat=re.compile(r'\b(r3s_shm|v2i_shm|v2r_shm|v2wd_shm|v2l_shm|v3t_shm)\(')
    while True:
        m=pat.search(s,i)
        if not m: out.append(s[i:]); break
        # skip definitions "fn NAME(" and inside @trusted strings
        ls=s.rfind('\n',0,m.start())+1
        line=s[ls:s.find('\n',m.start())]
        if s[max(0,m.start()-3):m.start()]=='fn ':
            out.append(s[i:m.end()]); i=m.end(); continue
        # find matching paren
        d=1;j=m.end()
        while d:
            c=s[j]
            if c=='(':d+=1
            elif c==')':d-=1
            j+=1
        h,c=M[m.group(1)]
        inner=s[m.end():j-1]
        out.append(s[i:m.start()]+'os_shm('+inner+', '+h+', '+c+')')
        i=j; tot+=1
    open(f,'w').write(''.join(out))
print('calls',tot,files)
