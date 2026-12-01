
import os
os.chdir(os.path.expanduser('~/repos/tl-os2'))
p='src-tl/lib/os.tl'; s=open(p).read()
old=s[s.index('// fl itself when it is one of'):s.index('// n zeroed read-write anonymous bytes with flags fl')]
new='''// fl itself when it is one of MAP_SHARED | MAP_ANONYMOUS (33) or either
// sharing with MAP_ANONYMOUS | MAP_NORESERVE (16417 shared, 16418
// private); any other value is 0, neither MAP_SHARED nor MAP_PRIVATE, so
// the mmap fails (EINVAL) and the caller sees its -errno.
@total fn os_mflags(fl: u64) -> u64 {
    if fl == 33 || fl == 16417 || fl == 16418 {
        return fl;
    }
    return 0;
}

'''
s=s.replace(old,new)
s=s.replace('MAP_SHARED or MAP_PRIVATE with MAP_ANONYMOUS | MAP_NORESERVE (halts on any other)','MAP_SHARED or MAP_PRIVATE with MAP_ANONYMOUS | MAP_NORESERVE (any other is 0, which the kernel refuses with EINVAL)')
s=s.replace('const OS_BAD = 81;                        // a flags word or advice outside the lists below','const OS_BAD = 81;                        // an advice outside os_madv\'s list')
open(p,'w').write(s)
p='src-tl/store/v3_rt.tl'; s=open(p).read()
o='@total @span(p, n) fn v3t_madv_pop(p: u64, n: u64, off: u64, len: u64) -> u64 {'
assert o in s; s=s.replace(o,'@total @span(p, n) fn v3t_madv_pop(p: u64, n: u64, off: Off, len: Len) -> u64 {'); open(p,'w').write(s)
