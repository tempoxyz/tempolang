
import os
os.chdir(os.path.expanduser('~/repos/tl-os2'))
p='docs/ENGINE.md'; s=open(p).read()
i=s.index('The halting mapping wrappers (store/r3_sys.tl r3s_shm')
j=s.index('\n',i)
s=s[:i]+"The halting shared form is os_shm(n, huge, code): MAP_SHARED | MAP_NORESERVE, the huge-page hint at 2 MiB or more when huge is 1, exit code when the mapping fails; it is the one copy of the shared maps store/r3_sys.tl, v2_delta.tl, v2_import.tl, v2_root.tl and v3_rt.tl each kept. Its body opens with the mapping itself, so it can be the right-hand side of first-use guards and @once regions, which tl0c accepts only from a function whose body opens with the mapping (safety.tl sf_fresh), one level deep. The other halting wrappers keep their own mmap: store/v2_wal_file.tl v2wd_shm (a seam store/v2_wal_sim.tl defines over the simulated device), the wipe-on-fork pages (store/r3_sys.tl r3s_wof, store/v3_rt.tl v3t_wof, xe/xe_sys.tl xo_wof, xe/xe_st.tl xs_wof), xe/xe_st.tl xs_pmap (MAP_POPULATE) and net/bstore.tl bs_shm (halts through rt_fatal)."+s[j:]
open(p,'w').write(s)
