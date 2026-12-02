// lib/os.tl: the anonymous mappings and madvise(2) calls that several
// files made with their own copy, one copy each: the halting shared map
// (os_shm), the wipe-on-fork page (os_wof), the hole punch (os_punch) and
// madvise with an advice its caller picks (os_madv). Linked right after
// rt.tl (or units.tl) by every build that maps memory, so callers compiled
// after it can inline them. os_shm, os_wof and os_punch meet their
// "// syscall" registry contracts (tl0c/intrinsics.tl) and are checked;
// os_madv's advice is not one value, so it stays @trusted.

// The OS seam (tl0c/det.tl): each function named here is its syscall with
// its argument checks and result handling only.
world lib_os { spawn: os_shm, os_wof, os_madv; disk: os_punch; }

// mmap(NULL, n, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS |
// MAP_NORESERVE): n zeroed bytes shared with the processes forked after
// it; halts with code when the mapping fails. hp: madvise(p, n,
// MADV_HUGEPAGE) when n is at least hp (0: never), a hint whose result is
// ignored: fork(2) copies no page tables of a shared mapping, so each
// child faults at its first touch of a page, and where the host's shmem
// honours the advice (shmem_enabled advise) that fault maps 2 MiB.
@halts("start-up allocation: halts when the mmap fails") @span(return, n) fn os_shm(n: u64, hp: u64, code: u64) -> u64 {
    let p = syscall6(9, 0, n, 3, 16417, 18446744073709551615, 0);
    if p > 18446744073709547520 || p == 0 {
        rt_f86(code, 0, n, wsub(0, p), hp);
        exit(code);
    }
    if hp != 0 && n >= hp {
        syscall6(28, p, n, 14, 0, 0, 0);
    }
    return p;
}

// One private page that fork(2) and clone(2) without CLONE_VM give the
// child zero-filled (MADV_WIPEONFORK, Linux 4.14): mmap(NULL, 4096,
// PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS), then madvise(p,
// 4096, MADV_WIPEONFORK); halts with code when either fails. A per-process
// handle or role word that no forked copy inherits (store/r3.tl's producer
// handle, store/v3_rt.tl's owner handle, xe/xe_st.tl's, xe/xe_ring.tl's role).
@halts("start-up allocation: halts when the mmap or MADV_WIPEONFORK fails") @span(return, 4096) fn os_wof(code: u64) -> u64 {
    let p = syscall6(9, 0, 4096, 3, 34, 18446744073709551615, 0);
    if p > 18446744073709547520 {
        rt_f86(code, 1, 4096, wsub(0, p), 0);
        exit(code);
    }
    let mr = syscall6(28, p, 4096, 18, 0, 0, 0);
    if mr != 0 {
        rt_f86(code, 2, p, wsub(0, mr), 0);
        exit(code);
    }
    return p;
}

// madvise(p, n, MADV_REMOVE) of the caller's n-byte span at p: its pages
// freed, read back as zeros (the disk3 nonce tables and the stager's
// consumed ring pages, node/state_disk3_hot.tl and state_disk3_stx.tl; the
// delta layer arena's freed ranges, store/v2_delta.tl v2l_punch). 0 or a
// -errno.
@total @span(p, n) fn os_punch(p: u64, n: u64) -> u64 {
    return syscall6(28, p, n, 9, 0, 0, 0);
}

// madvise(2) of [a, a + n) with advice adv: 0 or a -errno. adv is one of
// 4 (MADV_DONTNEED), 10/11 (MADV_DONTFORK/DOFORK), 14 (MADV_HUGEPAGE),
// 18/19 (MADV_WIPEONFORK/KEEPONFORK), 22/23 (MADV_POPULATE_READ/WRITE);
// any other value halts (81).
@trusted("madvise(2) of [a, a + n), advice only one of 4, 10, 11, 14, 18, 19, 22, 23 (halts on any other). 14, 22 and 23 keep every page mapped with its contents (a huge-page hint, or the pages faulted in): store/mpt_mem.tl's pool, store/state.tl's tables, slabs and overlay, exec's index and cache pages (node/handler.tl hd_fk_madv). 4 (MADV_DONTNEED) zeroes the range, which its callers pass only for ranges whose contents they drop: exec's transient indexes before a worker rebuilds them (node/handler.tl exec_fork_fresh) and xe's spans (xe/xe_sys.tl xo_dontneed). 18/19 (MADV_WIPEONFORK/KEEPONFORK) are passed only for exec's indexes around the in-block workers' fork (node/handler.tl exec_fork_wipe), and 10/11 (MADV_DONTFORK/DOFORK) only for mappings the caller owns around forks of processes that never read them (store/mpt_mem.tl's pool and tables, xe's spans, the private mappings drivers/node_follow.tl reads from /proc/self/maps): this process keeps the pages and their contents, only what a later fork's child inherits changes") fn os_madv(a: u64, n: u64, adv: u64) -> u64 {
    if adv != 4 && adv != 10 && adv != 11 && adv != 14 && adv != 18 && adv != 19 && adv != 22 && adv != 23 {
        exit(81);
    }
    return syscall6(28, a, n, adv, 0, 0, 0);
}
