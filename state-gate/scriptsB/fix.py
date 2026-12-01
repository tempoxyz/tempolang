
s=open('/home/hand/k1/scriptsB/e2.py').read()
a='("    if v2wd_isopen == 0 {\\n","    if v2wd_isopen == V2wdFile.Closed {\\n",3)'
assert s.count(a)==1
s=s.replace(a,a[:-2]+'2)')
i=s.index("sub(P+'v2_wal_file.tl'")
j=s.index("P='src-tl/store/'")+len("P='src-tl/store/'")+1
open('/home/hand/k1/scriptsB/e2b.py','w').write(s[:j]+s[i:])

