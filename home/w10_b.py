import os,re
os.chdir(os.path.expanduser('~/repos/tl-alloc'))
p='src-tl/node/hex.tl'
s=open(p).read()
i=s.index('@trusted("mmap(2) of n read-write MAP_ANONYMOUS and MAP_NORESERVE bytes, MAP_SHARED when sh is 1')
j=s.index('\n}\n',i)+3
s=s[:i]+'''@trusted("mmap(2) of n read-write MAP_ANONYMOUS and MAP_NORESERVE bytes, MAP_SHARED when sh is 1 and MAP_PRIVATE otherwise; 0 when the mapping fails; then madvise(2) MADV_HUGEPAGE of a mapping of 2 MiB or more (ND_HUGE), a hint that changes no contents") @span(return, n) fn nd_map(n: u64, sh: u64) -> u64 {
    let m = syscall6(9, 0, n, 3, 16418 - (sh == 1), 18446744073709551615, 0);
    if m > 18446744073709547520 { return 0; }
    if n >= ND_HUGE { syscall6(28, m, n, 14, 0, 0, 0); }
    return m;
}
'''+s[j:]
i=s.index('@trusted("madvise(2) MADV_POPULATE_WRITE (23) of the whole pages over [a, a + n)')
j=s.index('\n}\n',i)+3
s=s[:i]+'''@trusted("madvise(2) MADV_POPULATE_WRITE (23) of the whole pages over [a, a + n): it only faults in pages already mapped read-write, contents kept, and fails harmlessly past them; with touch 1 (after EINVAL or ENOSYS) or 2, rewrites the byte at a and at every 4 KiB page start in (a, a + n) with its own value, which callers that ask pass only for n bytes at a they mapped read-write and no other process writes yet") fn nd_prefault(a: u64, n: u64, touch: u64) -> u64 {
    let r = ND_EINVAL;
    if touch != 2 { r = syscall6(28, a & ND_PMASK, ((a + n + 4095) & ND_PMASK) - (a & ND_PMASK), 23, 0, 0, 0); }
    if r == 0 { return 1; }
    if touch == 0 || (r != ND_EINVAL && r != ND_ENOSYS) { return 2; }
    let p = a;
    while p < a + n fuel 68719476736 { store8(p, load8(p)); p = (p & ND_PMASK) + 4096; }
    return 0;
}
'''+s[j:]
s=s.replace('const ND_PAGE = 4096;\n','const ND_PMASK = 18446744073709547520;  // a page\'s start: address & ND_PMASK\n')
open(p,'w').write(s)
