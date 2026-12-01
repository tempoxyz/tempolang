import re,os
os.chdir(os.path.expanduser('~/repos/tl-alloc'))
p='src-tl/store/state_r3.tl'; s=open(p).read()
s=re.sub(r'<<<<<<< HEAD\n(.*?)=======\n.*?>>>>>>> [^\n]*\n', lambda m:m.group(1), s, flags=re.S)
s=s.replace('// madvise(2) MADV_DONTFORK / MADV_DOFORK (store/mpt_mem.tl mm_fork_idle,\n// mm_madv).','// madvise(2) MADV_DONTFORK / MADV_DOFORK (store/mpt_mem.tl mm_fork_idle,\n// lib/os.tl os_madv).')
open(p,'w').write(s)
