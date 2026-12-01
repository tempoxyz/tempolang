import re,os
os.chdir(os.path.expanduser('~/repos/tl-alloc'))
p='src-tl/store/state.tl'; s=open(p).read()
i=s.index('// MAP_SHARED | MAP_ANONYMOUS (lib/os.tl os_mmap), shared with forked'); j=s.index('\n}\n',i)+3
s=s[:i]+s[j:].lstrip('\n')
s=s.replace('let tk = st_shmap(tsz);','let tk = os_mmap(tsz, 33);')
s=s.replace('that st_shmap mapped (callers drop p)','that st_compact_par mapped with lib/os.tl os_mmap(n, 33) (callers drop p)')
open(p,'w').write(s)
