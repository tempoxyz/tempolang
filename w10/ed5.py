
import os,re
os.chdir(os.path.expanduser('~/repos/tl-os2'))
p='src-tl/lib/os.tl'; s=open(p).read()
old_r=re.search(r'@trusted\("madvise\(2\) of \[a, a \+ n\), advice only one of[^\n]*?"\) fn os_madv', s).group(0)
new_r='@trusted("madvise(2) of [a, a + n), advice only one of 4, 9, 10, 11, 14, 15, 18, 19, 22, 23 (halts on any other). 14, 15, 22 and 23 keep every page mapped with its contents (huge-page hints, or the pages faulted in). 4 (MADV_DONTNEED) and 9 (MADV_REMOVE) zero the range, which their callers pass only for ranges whose contents they drop: exec\'s transient indexes before a worker rebuilds them (node/handler.tl exec_fork_fresh), xe\'s consumed ring and expiry pages (xe/xe_nb.tl xe_rel2) and the kept receipts\' buffers it replaces (xe/xe_x4.tl x4_start), the disk3 nonce tables and the stager\'s consumed ring pages (node/state_disk3_hot.tl d3h_zero, node/state_disk3_stx.tl d3x_madv) and the delta layer arena\'s freed ranges (store/v2_delta.tl v2l_punch). 18/19 (MADV_WIPEONFORK/KEEPONFORK) are passed only for exec\'s indexes around the in-block workers\' fork (node/handler.tl exec_fork_wipe), and 10/11 (MADV_DONTFORK/DOFORK) only for mappings the caller owns around forks of processes that never read them (store/mpt_mem.tl\'s pool and tables, the mappings store/state_r3.tl and drivers/node_follow.tl read from /proc/self/maps): this process keeps the pages and their contents, only what a later fork\'s child inherits changes") fn os_madv'
s=s.replace(old_r,new_r)
s=s.replace("""// pages already there without copying them (src-tl/tests/node_prefault.tl).
""","""// pages already there without copying them (src-tl/tests/node_prefault.tl).

@nondeterministic("the OS: mmap and madvise, each the syscall with its argument checks; callers reach them through the seam below");
""",1) if False else s
anchor='// The pages of [a, a + n) made present and writable now'
add='''// n zeroed read-write bytes, MAP_SHARED | MAP_ANONYMOUS | MAP_NORESERVE,
// shared with the processes forked after the call; huge 1: then
// MADV_HUGEPAGE of a mapping of OS_HUGE or more (a hint). Halts with code
// when the mapping fails, so the result maps n bytes. Its body opens with
// the mmap itself and returns only its result, so a first-use guard or an
// @once region may map with it (tl0c/safety.tl sf_fresh, one level deep).
@trusted("mmap(2) of n read-write MAP_SHARED | MAP_ANONYMOUS | MAP_NORESERVE bytes at an address the kernel picks, exit(2) with code when it fails, so the result is a fresh mapping of at least n bytes shared with the processes forked after it; with huge 1, os_madv MADV_HUGEPAGE of a mapping of OS_HUGE or more, a hint that changes no contents") @span(return, n) fn os_shm(n: u64, huge: u64, code: u64) -> u64 {
    let p = syscall6(9, 0, n, 3, 16417, 18446744073709551615, 0);
    if p > OS_ERR {
        exit(code);
    }
    if huge == 1 && n >= OS_HUGE {
        os_madv(p, n, 14);
    }
    return p;
}

'''
assert anchor in s
s=s.replace(anchor, add+anchor,1)
# world
s=s.replace("const OS_HUGE = 2097152;", """// The OS seam (tl0c/det.tl): each function named here is its syscall with
// its argument checks and result handling only.
world lib_os { spawn: os_mmap, os_madv, os_shm, os_prefault; }

const OS_HUGE = 2097152;""",1)
s=s.replace("""// os.tl: the anonymous mappings and madvise(2) calls every program makes,
// one copy each,""","""// os.tl: the anonymous mappings and madvise(2) calls every program makes,
// one copy each (the halting shared form os_shm included),""",1)
open(p,'w').write(s)
