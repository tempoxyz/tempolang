import re,sys
pat=re.compile(r'<<<<<<< [^\n]*\n(.*?)=======\n(.*?)>>>>>>> [^\n]*\n', re.S)
for p in sys.argv[1:]:
    s=open(p).read()
    s2,n=pat.subn(lambda m: m.group(1), s)
    open(p,'w').write(s2); print(p,n)
