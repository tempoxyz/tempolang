
import os,re
os.chdir(os.path.expanduser('~/repos/tl-os2'))
p='src-tl/lib/os.tl'; s=open(p).read()
s=s.replace("""// os.tl: the anonymous mappings and madvise(2) calls every program makes,
// one copy each (the halting shared form os_shm included), linked right after rt.tl by every build that maps memory
// (node, store, r3, xe and their tests and benches), so callers compiled
// after it can inline them.""","""// os.tl: the anonymous mappings and madvise(2) calls every program makes,
// one copy each (os_shm, the halting shared form, included), linked right
// after rt.tl (or units.tl) by every build that maps memory (node, store,
// r3, xe and their tests and benches), so callers compiled after it can
// inline them.""")
old=s[s.index('// fl itself when it is one of'):s.index('// n zeroed read-write anonymous bytes with flags fl')]
new='''// fl itself when it is one of MAP_SHARED | MAP_ANONYMOUS (33) or either
// sharing with MAP_ANONYMOUS | MAP_NORESERVE (16417 shared, 16418
// private); any other value halts (OS_BAD).
@halts("a flags word outside the list: the caller's bug, never input") fn os_mflags(fl: u64) -> u64 {
    if fl != 33 && fl != 16417 && fl != 16418 {
        exit(OS_BAD);
    }
    return fl;
}

'''
s=s.replace(old,new)
s=s.replace('flags os_mflags(fl): MAP_SHARED or MAP_PRIVATE with MAP_ANONYMOUS and at most one of MAP_NORESERVE or MAP_POPULATE (halts on any other)','flags os_mflags(fl): MAP_SHARED | MAP_ANONYMOUS, or MAP_SHARED or MAP_PRIVATE with MAP_ANONYMOUS | MAP_NORESERVE (halts on any other)')
open(p,'w').write(s)
