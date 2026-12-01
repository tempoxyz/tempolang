
import re,sys
def res(path, choice):
    s=open(path).read()
    out=[];i=0
    pat=re.compile(r'<<<<<<< [^\n]*\n(.*?)=======\n(.*?)>>>>>>> [^\n]*\n', re.S)
    def f(m):
        o,t=m.group(1),m.group(2)
        return {'ours':o,'theirs':t,'both':o+t}[choice]
    s2=pat.sub(f,s)
    open(path,'w').write(s2)
for p,c in [l.split() for l in sys.stdin.read().strip().splitlines()]:
    res(p,c)
