
import re,sys,os
os.chdir(os.path.expanduser('~/repos/tl-os2'))
def ed(path, old, new, count=1, regex=False):
    s=open(path).read()
    if regex:
        s2,n=re.subn(old,new,s)
    else:
        n=s.count(old); s2=s.replace(old,new)
    if (count is not None and n!=count) or n==0:
        print("FAIL",path,repr(old[:80]),n); return
    open(path,'w').write(s2)
# hex.tl
ed('src-tl/node/hex.tl','@total @span(return, n) fn nd_mmap_shared','@halts("unreviewed") @span(return, n) fn nd_mmap_shared')
ed('src-tl/node/hex.tl','spawn: nd_fork, nd_shm, nd_mmap_shared, nd_map, nd_getpid','spawn: nd_fork, nd_mmap_shared, nd_getpid')
# node_follow
ed('src-tl/drivers/node_follow.tl','        ys_mem = nd_shm(YS_RING);','        ys_mem = os_map(YS_RING, 1);')
ed('src-tl/drivers/node_follow.tl','// nd_shm of YS_RING, its only assignments).','// os_map of YS_RING, its only assignments).')
# handler world
ed('src-tl/node/handler.tl','// World seam (tl0c/det.tl): madvise of exec\'s index and cache pages around forks (DONTNEED, WIPEONFORK, KEEPONFORK, POPULATE_WRITE).\nworld handler_os { spawn: hd_fk_madv; }\n','')
# state_disk3
s=open('src-tl/node/state_disk3.tl').read()
s2=re.sub(r'@trusted\("raw syscall: madvise\(p, n, MADV_REMOVE\)[^\n]*fn d3_punch\(p: u64, n: u64\) -> u64 \{\n    syscall6\(28, p, n, 9, 0, 0, 0\);\n    return 0;\n\}\n\n','',s)
assert s2!=s; open('src-tl/node/state_disk3.tl','w').write(s2)
ed('src-tl/node/state_disk3.tl','world state_disk3_os { env: d3_slurp; disk: d3_punch; }','world state_disk3_os { env: d3_slurp; }')
# mpt_mem
ed('src-tl/store/mpt_mem.tl','world mpt_mem_os { spawn: mm_os_init, mm_madv; }','world mpt_mem_os { spawn: mm_os_init; }')
# xe_sys
s=open('src-tl/xe/xe_sys.tl').read()
s2=re.sub(r'@trusted\("raw syscall: madvise\(a, n, MADV_POPULATE_WRITE\)[^\n]*fn xo_populate\(a: u64, n: u64\) -> u64 \{\n(.*?\n)\}\n\n','',s,count=1,flags=re.S)
assert s2!=s; s=s2
s=s.replace('    disk: xo_unmap, xo_dontneed, xo_madv;\n','    disk: xo_unmap;\n')
s2=s.replace('@total @span(a, n) fn xo_dontneed(a: u64, n: u64) -> u64 {\n    return os_madv(a, n, 4);\n}\n@total @span(a, n) fn xo_dontfork(a: u64, n: u64) -> u64 {\n    return os_madv(a, n, 10);\n}\n@total @span(a, n) fn xo_dofork(a: u64, n: u64) -> u64 {\n    return os_madv(a, n, 11);\n}\n\n','')
assert s2!=s; s=s2
s=s.replace('var xo_popok: u64;          // 1 when the last XO_POP used MADV_POPULATE_WRITE, 0 when it fell back to touching','var xo_popok: u64;          // the last XO_POP\'s lib/os.tl os_prefault: 1 MADV_POPULATE_WRITE, 0 the touch fallback, 2 neither')
open('src-tl/xe/xe_sys.tl','w').write(s)
# r3_sys
s=open('src-tl/store/r3_sys.tl').read()
s2=s.replace('// madvise MADV_HUGEPAGE: a hint.\n@span(a, n) fn r3s_huge(a: u64, n: u64) -> u64 {\n    os_madv(a, n, 14);\n    return 0;\n}\n\n// madvise MADV_POPULATE_WRITE: the pages faulted in (zero, as they were).\n@span(a, n) fn r3s_populate(a: u64, n: u64) -> u64 {\n    os_madv(a, n, 23);\n    return 0;\n}\n\n','')
assert s2!=s; s=s2
s2=re.sub(r'@trusted\("raw syscall: mmap\(NULL, n, PROT_READ \| PROT_WRITE, MAP_SHARED \| MAP_ANONYMOUS \| MAP_NORESERVE\); halts when it fails[^\n]*fn r3s_shm\(n: u64\) -> u64 \{\n.*?\n\}\n\n','',s,count=1,flags=re.S)
assert s2!=s; s=s2
s=s.replace('world r3_sys_os { spawn: r3s_shm, r3s_wof,','world r3_sys_os { spawn: r3s_wof,').replace(', r3s_kill, r3s_madv; clock',', r3s_kill; clock')
open('src-tl/store/r3_sys.tl','w').write(s)
