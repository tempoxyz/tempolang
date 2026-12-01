
import os
os.chdir(os.path.expanduser('~/repos/tl-os2'))
def rep(path, old, new, n=1):
    s=open(path).read(); k=s.count(old)
    if k!=n: print("FAIL",path,old[:60],k); return
    open(path,'w').write(s.replace(old,new))
rep('src-tl/store/mpt_mem.tl',"""// The node pool's system calls: mm_os_init maps the pool (anonymous mmap,
// MADV_HUGEPAGE, mprotect of the stub page) and mm_madv is madvise with
// advice that keeps contents (hints, populate, DONTFORK/DOFORK around
// forks); both are the syscalls with argument checks only.""","""// The node pool's system calls: mm_os_init maps the pool (anonymous mmap,
// MADV_HUGEPAGE, mprotect of the stub page), the syscalls with argument
// checks only; its other madvise calls are lib/os.tl os_madv's.""")
rep('src-tl/store/state.tl','st_shm_back, st_shmap, st_unmap,','st_shm_back, st_unmap,')
rep('src-tl/store/v3_pf.tl',"(store/v2_delta.tl's v2l_shm)","(lib/os.tl os_shm, as store/v2_delta.tl's)")
rep('src-tl/tests/d3pf_front.tl',"v2l_shm's 4096 bytes","os_shm's 4096 bytes")
rep('src-tl/xe/xe_sys.tl','then xo_populate when asked','then lib/os.tl os_prefault(p, n, 1) when asked')
rep('tests/bugrev/d3_evict_grow.rev','(v3t_shm(V3T_SSLAB),','(os_shm(V3T_SSLAB, 1, V3T_HALT),')
rep('tests/bugrev/d3_evict_grow.rev','v3t_sslab = v3t_shm(V3T_SSLAB);\\n    let n = 0;','v3t_sslab = os_shm(V3T_SSLAB, 1, V3T_HALT);\\n    let n = 0;')
rep('tests/bugrev/d3_evict_grow.rev',"v3t_sslab = v3t_shm\\(V3T_SSLAB\\);'","v3t_sslab = os_shm\\(V3T_SSLAB, 1, V3T_HALT\\);'")
