import os,re
os.chdir(os.path.expanduser('~/repos/tl-alloc'))
for p in ['docs/ARCHITECTURE.md','docs/scorecard.txt']:
    s=open(p).read()
    s=re.sub(r'<<<<<<< HEAD\n(.*?)=======\n.*?>>>>>>> [^\n]*\n', lambda m:m.group(1), s, flags=re.S)
    open(p,'w').write(s)
p='docs/trusted_classes.tsv'
s=open(p).read()
s=s.replace('src-tl/node/hex.tl\tnd_mmap_shared\tsyscall\tsys\n','src-tl/node/hex.tl\tnd_map\tsyscall\tsys\n')
s=s.replace('src-tl/node/hex.tl\tnd_shm\tsyscall\tsys\n','src-tl/node/hex.tl\tnd_prefault\tsyscall\tsys\n')
s=s.replace('src-tl/node/import.tl\timp_px_pop\tsyscall\tsys\n','')
open(p,'w').write(s)
