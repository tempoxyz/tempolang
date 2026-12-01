import os,re
os.chdir(os.path.expanduser('~/repos/tl-alloc'))
p='src-tl/node/hex.tl'
s=open(p).read()
assert s.count('<<<<<<< ')==1, s.count('<<<<<<< ')
a=s.index('<<<<<<< HEAD\n'); m=s.index('=======\n',a); b=s.index('>>>>>>> ',m); be=s.index('\n',b)+1
head=s[a+len('<<<<<<< HEAD\n'):m]; mine=s[m+len('=======\n'):b]
k=head.index('// The same mapping kept on 4 KiB pages')
sparse=head[k:]
var_line=[l for l in sparse.split('\n') if l.startswith('var nd_shm_sparse')][0]
sparse=sparse.replace(var_line+'\n','')
mine=mine.replace('syscall6(28, m, n, 14, 0, 0, 0)','syscall6(28, m, n, 14 + (nd_shm_sparse & 1), 0, 0, 0)')
mine=mine.replace('(ND_HUGE), a hint that changes no contents") @span(return, n) fn nd_map','(ND_HUGE), MADV_NOHUGEPAGE under nd_mmap_sparse (nd_shm_sparse 1), a hint that changes no contents") @span(return, n) fn nd_map')
mine=mine.replace('// for huge pages. The one mmap behind nd_mmap_shared and nd_shm.\n','// for huge pages (4 KiB pages under nd_mmap_sparse). The one mmap behind\n// nd_mmap_shared, nd_mmap_sparse and nd_shm.\n'+var_line+'\n')
res=mine+'    return m;\n}\n\n'+sparse
s=s[:a]+res+s[be:]
open(p,'w').write(s)
