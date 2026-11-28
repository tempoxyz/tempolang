// xe_mem.tl: xe's static shared memory and long-lived pinned workers,
// prefix xm_ (docs/engine/xe_intake.md section 5). One region is mapped
// before any fork (2 MiB pages from the host's reserved pool when it has
// them, else 4 KiB pages with MADV_HUGEPAGE), xe's shared tables are bump
// allocated from it, and it is faulted in once (MADV_POPULATE_WRITE, else
// a store to every page) before the workers fork, so no hot path takes a
// page fault. Workers are forked once (xm_spawn), die with the process
// that forked them (PR_SET_PDEATHSIG) and are pinned to one CPU each.
//
//   xm_init(n)      once, before any fork: maps n bytes (rounded up to
//                   2 MiB); 0 when it was mapped already
//   xm_alloc(n)     n bytes of the region, 64-byte aligned (2 MiB when n is
//                   at least 2 MiB), zero; halts when the region is full
//   xm_fault()      faults in every byte allocated so far (call before the
//                   forks): 0 with MADV_POPULATE_WRITE, 1 when it touched
//                   every page itself
//   xm_spawn(cpu)   fork: 0 in the child (pinned to cpu unless XM_NOCPU,
//                   killed when the parent dies), the child's pid in the
//                   parent (kept for xm_reap_all), 2^64 - 1 when fork failed
//   xm_pin(cpu)     pins the calling process to one CPU (0, or the errno)
//   xm_wait(a, v, ns) / xm_wake(a): futex on a shared word's low 32 bits
//
// The syscalls are r3_sys.tl's leaves (r3s_fork, r3s_pdeath, r3s_wait,
// r3s_wake, r3s_now) and this file's three: xms_map, xms_populate and
// xms_pin.

const XM_HALT = 88;
const XM_HUGE = 2097152;      // 2 MiB
const XM_MAX = 68719476736;   // 64 GiB: the largest region
const XM_NOCPU = 4096;
const XM_PIDS = 64;

var xm_ready: u64;            // 1 once xm_init ran
var xm_base: u64;             // the region (0 before xm_init)
var xm_n: u64;                // its bytes
var xm_top: u64;              // bytes allocated (at most xm_n)
var xm_hp: u64;               // 1: 2 MiB pages (MAP_HUGETLB)
var xm_faulted: u64;          // bytes faulted in by xm_fault
var xm_pid: [u64; 64];        // workers forked by xm_spawn
@capacity(64, drop) var xm_npid: u64;
var xms_mask: [u8; 128];      // xms_pin's cpu mask

// mmap(2) of n shared bytes: MAP_HUGETLB first (2 MiB pages; fails when
// the host reserved fewer than n / 2 MiB), else 4 KiB pages
// (MAP_NORESERVE) with MADV_HUGEPAGE. Sets xm_hp.
@trusted("raw syscalls: mmap(NULL, n, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS | MAP_HUGETLB), else mmap(NULL, n, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS | MAP_NORESERVE) then madvise(MADV_HUGEPAGE); halts when both fail, so the result maps n bytes shared with the processes forked after it") @span(return, n) fn xms_map(n: u64) -> u64 {
    let p = syscall6(9, 0, n, 3, 262177, 18446744073709551615, 0);
    if p <= 18446744073709547520 {
        xm_hp = 1;
        return p;
    }
    p = syscall6(9, 0, n, 3, 16417, 18446744073709551615, 0);
    if p > 18446744073709547520 {
        exit(XM_HALT);
    }
    syscall6(28, p, n, 14, 0, 0, 0);
    xm_hp = 0;
    return p;
}

@trusted("raw syscall: madvise(a, n, MADV_POPULATE_WRITE) on the caller's n-byte span at a: faults the pages in (zero, as they were); 0, or a negative errno when the kernel lacks it") @span(a, n) fn xms_populate(a: u64, n: u64) -> u64 {
    return syscall6(28, a, n, 23, 0, 0, 0);
}

@trusted("raw syscall: sched_setaffinity(0, 128, mask) with its own 128-byte xms_mask holding only bit cpu (cpu < 1024 checked); 0 or a negative errno") fn xms_pin(cpu: u64) -> u64 {
    if cpu >= 1024 {
        return 18446744073709551594;
    }
    let m = bufaddr(xms_mask);
    let i = 0;
    while i < 16 fuel 16 {
        store64(m + 8 * i, 0);
        i = i + 1;
    }
    store8(m + (cpu >> 3), 1 << (cpu & 7));
    return syscall6(203, 0, 128, m, 0, 0, 0);
}

// Maps the region (n bytes rounded up to 2 MiB, at most XM_MAX): the base,
// or 0 when it was mapped already (the region is made once per program).
@once fn xm_init(n: u64) -> u64 {
    if xm_ready == 1 {
        return 0;
    }
    xm_ready = 1;
    let m = n;
    if m == 0 || m > XM_MAX {
        m = XM_MAX;
    }
    xm_n = (m + XM_HUGE - 1) & 18446744073707454464;
    xm_base = xms_map(xm_n);
    return xm_base;
}

// n zero bytes of the region, 64-byte aligned (2 MiB for n >= 2 MiB): the
// allocator of xe's shared tables, before any fork (a child's allocation
// would not be its parent's). Halts when the region is full.
@span(return, n) fn xm_alloc(n: u64) -> u64 {
    let a = 63;
    if n >= XM_HUGE {
        a = XM_HUGE - 1;
    }
    let t = wadd(xm_top, a) & (18446744073709551615 - a);
    let p = xm_sub(t, n);
    xm_top = wadd(t, n);
    return p;
}

// The region's bytes [off, off + n), checked against its size.
@trusted("xm_base is 0 or the xm_n-byte mapping xms_map made in xm_init (both assigned once there, xm_n first); off + n <= xm_n is checked (halts otherwise)") @span(return, n) fn xm_sub(off: u64, n: u64) -> u64 {
    if xm_base == 0 || off > xm_n || n > xm_n - off {
        exit(XM_HALT);
    }
    return xm_base + off;
}

// Faults in [base, base + top): MADV_POPULATE_WRITE, else a store of zero
// to every 4 KiB page. 0 when the kernel populated, 1 when touched.
fn xm_fault() -> u64 {
    if xm_base == 0 || xm_top == 0 {
        return 0;
    }
    let up = wadd(xm_top, 4095) & 18446744073709547520;
    if up > xm_n {
        up = xm_n;
    }
    let n = up;
    let p = xm_sub(0, n);
    xm_faulted = n;
    if xms_populate(p, n) == 0 {
        return 0;
    }
    let i = 0;
    let it = 0;
    while i < n && it < 16777216 fuel 16777216 {
        store8(p + i, 0);
        i = wadd(i, 4096);
        it = it + 1;
    }
    return 1;
}

@total fn xm_huge() -> u64 {
    return xm_hp;
}

@total fn xm_used() -> u64 {
    return xm_top;
}

@total fn xm_pin(cpu: u64) -> u64 {
    return xms_pin(cpu);
}

// One long-lived worker: fork; the child dies with this process and is
// pinned to cpu (XM_NOCPU: not pinned) and gets 0; the parent gets the
// child's pid (kept for xm_reap_all), or 2^64 - 1 when fork failed or
// XM_PIDS workers run already.
@total fn xm_spawn(cpu: u64) -> u64 {
    if xm_npid == XM_PIDS {
        return 18446744073709551615;
    }
    let me = r3s_getpid();
    let pid = r3s_fork();
    if pid == 0 {
        r3s_pdeath(me);
        if cpu != XM_NOCPU {
            xms_pin(cpu);
        }
        xm_npid = 0;
        return 0;
    }
    if pid > 18446744073709547520 {
        return 18446744073709551615;
    }
    xm_pid[xm_npid] = pid;
    xm_npid = xm_npid + 1;
    return pid;
}

// Kills (SIGKILL) and reaps every worker xm_spawn forked: their count.
@total fn xm_reap_all() -> u64 {
    let n = xm_npid;
    let i = 0;
    while i < n && i < XM_PIDS fuel 64 {
        r3s_kill(xm_pid[i], 9);
        r3s_reap(xm_pid[i], 0);
        i = i + 1;
    }
    xm_npid = 0;
    return n;
}

// Waits for worker i (0: the first xm_spawn) to exit: its wait4 result.
@total fn xm_join(i: u64) -> u64 {
    if i >= xm_npid || i >= XM_PIDS {
        return 0;
    }
    return r3s_reap(xm_pid[i], 0);
}

// futex(FUTEX_WAIT) while the low 32 bits of the shared word at a are v,
// at most ns; spurious wakes are the caller's loop.
@span(a, 8) fn xm_wait(a: u64, v: u64, ns: u64) -> u64 {
    return r3s_wait(a, v, ns);
}

@span(a, 8) fn xm_wake(a: u64) -> u64 {
    return r3s_wake(a);
}

@total fn xm_now() -> u64 {
    return r3s_now();
}
