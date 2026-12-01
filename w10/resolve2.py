import re,sys
pat=re.compile(r'<<<<<<< HEAD\n(.*?)=======\n(.*?)>>>>>>> [^\n]*\n', re.S)
def sh(h,o):
    out=[]
    for line in h.splitlines(True):
        if 'lib/os.tl' not in line:
            line=line.replace('src-tl/rt.tl ','src-tl/rt.tl src-tl/lib/os.tl ',1)
        out.append(line)
    return ''.join(out)
for p in sys.argv[1:]:
    s=open(p).read()
    fn = sh if p.endswith('.sh') else (lambda h,o: h)
    s2,n=pat.subn(lambda m: fn(m.group(1),m.group(2)), s)
    open(p,'w').write(s2); print(p,n)
