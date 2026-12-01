import os,re
os.chdir(os.path.expanduser('~/repos/tl-alloc'))
def rd(p): return open(p).read()
def wr(p,s): open(p,'w').write(s)
p='src-tl/store/r3_sys.tl'; s=rd(p)
s=s.replace('    return os_madv(a, n, 14);\n}','    os_madv(a, n, 14);\n    return 0;\n}').replace('    return os_madv(a, n, 23);\n}','    os_madv(a, n, 23);\n    return 0;\n}')
wr(p,s)
p='src-tl/xe/xe_st.tl'; s=rd(p)
old=s[s.index('@trusted("mmap(2) MAP_PRIVATE | MAP_ANONYMOUS | MAP_POPULATE of n bytes'):]
old=old[:old.index('\n}\n')+3]
s=s.replace(old,'''@total @span(return, n) fn xs_pmap(n: u64) -> u64 {
    let p = os_mmap(n, 32802);
    if p == 0 {
        exit(XS_HALT);
    }
    return p;
}
''')
wr(p,s)
p='src-tl/store/state.tl'; s=rd(p)
old=s[s.index('@trusted("mmap(2) MAP_SHARED | MAP_ANONYMOUS of n bytes, shared with forked workers'):]
old=old[:old.index('\n}\n')+3]
s=s.replace(old,'''// MAP_SHARED | MAP_ANONYMOUS (lib/os.tl os_mmap), shared with forked
// workers: n bytes mapped, or 0 when the mapping fails (callers test it).
@total @span(return, n) fn st_shmap(n: u64) -> u64 {
    return os_mmap(n, 33);
}
''')
wr(p,s)
p='docs/ENGINE.md'; s=rd(p)
s=s.replace('The block path should not map memory or take a first-touch page fault. node/hex.tl holds the one helper every validator build links:','The block path should not map memory or take a first-touch page fault. src-tl/lib/os.tl, linked right after rt.tl by every build that maps memory, holds the one copy of each mapping and madvise call: os_mmap (the anonymous mmap, a fixed list of flag words) and os_madv (madvise, a fixed list of advice values) under these:')
s=s.replace('nd_shm and nd_mmap_shared are its shared form.','node/hex.tl nd_mmap_shared and nd_mmap_sparse are the halting shared form.')
s=s.replace('unless it calls nd_prefault itself after the fork','unless it calls os_prefault itself after the fork')
wr(p,s)
