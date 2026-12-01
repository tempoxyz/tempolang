import os
os.chdir(os.path.expanduser('~/repos/tl-alloc'))
p='docs/ENGINE.md'; s=open(p).read()
a="the pattern node/import.tl imp_px_fresh already follows per worker.\n"
b=a+"\nThe halting mapping wrappers (store/r3_sys.tl r3s_shm and r3s_wof, store/v2_delta.tl v2l_shm, v2_import.tl v2i_shm, v2_root.tl v2r_shm, v2_wal_file.tl v2wd_shm, store/v3_rt.tl v3t_shm and v3t_wof, xe/xe_sys.tl xo_wof, xe/xe_st.tl xs_wof and xs_pmap) keep their own mmap: they are the right-hand side of first-use guards and @once regions, which tl0c accepts only from a function whose body opens with the mapping itself (safety.tl sf_fresh), one level deep.\n"
assert a in s; s=s.replace(a,b,1); open(p,'w').write(s)
