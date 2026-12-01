import os,re
os.chdir(os.path.expanduser('~/repos/tl-alloc'))
p='src-tl/lib/os.tl'; s=open(p).read()
old=s[s.index('// n zeroed read-write anonymous bytes; 0 when the mapping fails.'):s.index('// madvise(2) of [a, a + n) with advice adv;')]
new='''// fl itself when it is one of MAP_SHARED | MAP_ANONYMOUS (33), MAP_PRIVATE |
// MAP_ANONYMOUS (34), either with MAP_NORESERVE (16417, 16418), or
// MAP_PRIVATE | MAP_ANONYMOUS | MAP_POPULATE (32802); any other value halts
// (OS_BAD).
@total fn os_mflags(fl: u64) -> u64 {
    if fl != 33 && fl != 34 && fl != 16417 && fl != 16418 && fl != 32802 {
        exit(OS_BAD);
    }
    return fl;
}

// n zeroed read-write anonymous bytes with flags fl (os_mflags): the
// kernel's answer, a fresh mapping or a -errno above OS_ERR, which every
// caller tests before use. Its body opens with the mmap and returns only its
// result, so tl0c's static-allocation check (safety.tl sf_fresh) counts a
// call of it, or of a function that calls it, as an allocation: a first-use
// block around such a call is a guard.
@trusted("mmap(2) of n read-write anonymous bytes at an address the kernel picks, flags os_mflags(fl): MAP_SHARED or MAP_PRIVATE with MAP_ANONYMOUS and at most one of MAP_NORESERVE or MAP_POPULATE (halts on any other); the kernel's result: a fresh mapping of at least n bytes, or a -errno above OS_ERR that every caller tests before it uses the span") @span(return, n) fn os_mmap(n: u64, fl: u64) -> u64 {
    let m = syscall6(9, 0, n, 3, os_mflags(fl), 18446744073709551615, 0);
    return m;
}

'''
s=s.replace(old,new)
s=s.replace("const OS_BAD = 81;                        // a flags word or advice outside the lists below",
 "const OS_BAD = 81;                        // a flags word or advice outside the lists below\nconst OS_ERR = 18446744073709547520;     // a raw syscall result above this is a -errno")
s=s.replace('''    let m = os_mmap(n, 16418 - (sh == 1));
    if m != 0 && n >= OS_HUGE {
        os_madv(m, n, 14);
    }
    return m;''','''    let m = os_mmap(n, 16418 - (sh == 1));
    if m > OS_ERR {
        return 0;
    }
    if n >= OS_HUGE {
        os_madv(m, n, 14);
    }
    return m;''')
open(p,'w').write(s)
for f in ['src-tl/node/hex.tl','src-tl/store/r3_sys.tl','src-tl/store/v2_delta.tl','src-tl/store/v2_import.tl','src-tl/store/v2_root.tl','src-tl/store/v2_wal_file.tl','src-tl/store/v3_rt.tl','src-tl/xe/xe_st.tl','src-tl/xe/xe_sys.tl','src-tl/store/state.tl']:
    t=open(f).read()
    t2=re.sub(r'(let (\w+) = os_mmap\([^;]*\);\n(\s*)if )\2 == 0 \{', lambda m: m.group(1)+m.group(2)+' > OS_ERR {', t)
    assert t2!=t, f
    open(f,'w').write(t2)
