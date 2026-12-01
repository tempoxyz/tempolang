import re,sys
for p,sep in [("src-tl/lib/layout.tl","}\n\n"),("src-tl/tests/layout.tl","")]:
    s=open(p).read()
    pat=re.compile(r"<<<<<<< HEAD\n(.*?)=======\n(.*?)>>>>>>> [^\n]*\n",re.S)
    n=len(pat.findall(s))
    s=pat.sub(lambda m:m.group(1)+sep+m.group(2),s)
    open(p,"w").write(s); print(p,n)
