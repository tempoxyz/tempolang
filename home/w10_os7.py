import os
os.chdir(os.path.expanduser('~/repos/tl-alloc'))
p='src-tl/lib/os.tl'; s=open(p).read()
old=s[s.index('// n zeroed read-write bytes, MAP_SHARED (sh 1:'):s.index('// The pages of [a, a + n) made present')]
new='''// n zeroed read-write bytes, MAP_SHARED (sh 1: the processes forked after
// the call share them) or MAP_PRIVATE (sh 0: each fork gets its copy on
// write), MAP_NORESERVE; 0 when the mapping fails. Mappings of OS_HUGE or
// more ask for huge pages (a hint).
@trusted("os_mmap of n bytes, MAP_SHARED | MAP_ANONYMOUS | MAP_NORESERVE when sh is 1, else MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE: its -errno becomes 0 (callers test it before use), else the fresh mapping of at least n bytes, then os_madv MADV_HUGEPAGE of a mapping of OS_HUGE or more (a hint)") @span(return, n) fn os_map(n: u64, sh: u64) -> u64 {
    let fl = 16418;
    if sh == 1 {
        fl = 16417;
    }
    let m = os_mmap(n, fl);
    if m > OS_ERR {
        return 0;
    }
    if n >= OS_HUGE {
        os_madv(m, n, 14);
    }
    return m;
}

'''
s=s.replace(old,new).replace('@total fn os_region(','@total @span(return, n) fn os_region(')
open(p,'w').write(s)
