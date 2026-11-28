// xe_sys.tl: the system leaves of the xe execution engine (prefix xs_):
// shared memory mapped before any fork (2 MiB hugetlb pages when reserved,
// else plain pages with a THP hint), prefaulting, fork, pinning one
// process to one CPU, futex sleep and wake on single-writer words, clocks,
// and three machine-code leaves tl0 has no instruction for (rdtsc, pause,
// mfence), built once into a JIT page. Each raw syscall is an @trusted
// leaf whose reason says exactly what it touches; callers are checked.
//
// Shared words: every word in an xs_map mapping has one writer process;
// x86 keeps stores in order (TSO), and tl0c emits every load and store it
// is given, so a publish is a plain store after the payload's stores. The
// one reordering TSO allows, a later load passing an earlier store, matters
// only to a sleep/wake handshake (a sleeper's flag store then its load of
// the word it waits on, against the writer's word store then its load of
// the flag): put xs_fence() between the store and the load on both sides.

const XS_HALT = 87;

// xs_map options.
const XS_PRIV = 1;          // MAP_PRIVATE (this process only) instead of MAP_SHARED
const XS_HUGETLB = 2;       // MAP_HUGETLB with 2 MiB pages first; falls back when none are reserved
const XS_THP = 4;           // madvise(MADV_HUGEPAGE) on a plain mapping (and on the hugetlb fallback)
const XS_NOTHP = 8;         // madvise(MADV_NOHUGEPAGE): 4 KiB pages even when THP is always on
const XS_POP = 16;          // prefault every page (MADV_POPULATE_WRITE, else a write per 4 KiB)

// What the last xs_map got (xs_got): its pages.
const XS_GOT_PLAIN = 0;     // plain pages, no hint (shared memory with shmem THP off: 4 KiB)
const XS_GOT_HUGETLB = 1;   // 2 MiB hugetlb pages
const XS_GOT_THP = 2;       // plain pages with MADV_HUGEPAGE accepted (huge only if the kernel's THP mode allows)
const XS_GOT_4K = 3;        // plain pages with MADV_NOHUGEPAGE accepted
const XS_MAXB = 1099511627776; // the largest mapping xs_map takes (1 TiB)
var xs_got: u64;
var xs_popok: u64;          // 1 when the last XS_POP used MADV_POPULATE_WRITE, 0 when it fell back to touching

@total fn xs_bad(r: u64) -> u64 {
    return r >= 0xfffffffffffff000;
}

// n rounded up to a whole number of 2 MiB pages.
@total @pre(n < XS_MAXB) fn xs_r2m(n: u64) -> u64 {
    return (n + 2097151) / 2097152 * 2097152;
}

@trusted("raw syscall: madvise(a, n, MADV_POPULATE_WRITE) on the caller's n-byte span at a; when the kernel refuses it (before Linux 5.14) rewrites the byte at every 4 KiB step with its own value, which faults the zero-filled pages in unchanged; 1 when the madvise did it") @span(a, n) fn xs_populate(a: u64, n: u64) -> u64 {
    if syscall6(28, a, n, 23, 0, 0, 0) == 0 {
        return 1;
    }
    let i = 0;
    while i < n fuel XS_MAXB {
        store8(a + i, load8(a + i));
        i = i + 4096;
    }
    return 0;
}

// n bytes of zeroed memory, shared with every process forked after the
// call unless XS_PRIV. With XS_HUGETLB it first asks for 2 MiB hugetlb
// pages (no MAP_NORESERVE: the mmap fails at once when too few are
// reserved, rather than SIGBUS at a later fault) and falls back to plain
// pages with the THP hint. xs_got says what it got. Halts when no mapping
// can be made.
@trusted("raw syscalls: mmap(NULL, len, PROT_READ | PROT_WRITE, MAP_SHARED or MAP_PRIVATE | MAP_ANONYMOUS, with MAP_HUGETLB | MAP_HUGE_2MB and len = n rounded up to 2 MiB first when asked, else MAP_NORESERVE and len = n), then madvise(MADV_HUGEPAGE or MADV_NOHUGEPAGE) on that mapping, then xs_populate when asked; halts when the plain mmap fails, so the result maps at least n bytes") @span(return, n) @pre(n < XS_MAXB) fn xs_map(n: u64, opt: u64) -> u64 {
    let share = 1;
    if (opt & XS_PRIV) != 0 {
        share = 2;
    }
    xs_got = XS_GOT_PLAIN;
    xs_popok = 0;
    let p = 0;
    if (opt & XS_HUGETLB) != 0 {
        // MAP_ANONYMOUS 0x20 | MAP_HUGETLB 0x40000 | MAP_HUGE_2MB (21 << 26)
        let q = syscall6(9, 0, xs_r2m(n), 3, share | 32 | 262144 | 1409286144, 18446744073709551615, 0);
        if xs_bad(q) == 0 {
            p = q;
            xs_got = XS_GOT_HUGETLB;
        }
    }
    if p == 0 {
        // MAP_ANONYMOUS 0x20 | MAP_NORESERVE 0x4000
        p = syscall6(9, 0, n, 3, share | 32 | 16384, 18446744073709551615, 0);
        if xs_bad(p) == 1 {
            exit(XS_HALT);
        }
        if (opt & (XS_THP | XS_HUGETLB)) != 0 {
            if syscall6(28, p, n, 14, 0, 0, 0) == 0 {
                xs_got = XS_GOT_THP;
            }
        } else if (opt & XS_NOTHP) != 0 {
            if syscall6(28, p, n, 15, 0, 0, 0) == 0 {
                xs_got = XS_GOT_4K;
            }
        }
    }
    if (opt & XS_POP) != 0 {
        xs_popok = xs_populate(p, n);
    }
    return p;
}

@trusted("raw syscall: munmap(a, len) of a mapping xs_map made with this n, len rounded to 2 MiB as xs_map rounded it when got says hugetlb; the caller drops its span") @span(a, n) @pre(n < XS_MAXB) fn xs_unmap(a: u64, n: u64, got: u64) -> u64 {
    if got == XS_GOT_HUGETLB {
        syscall6(11, a, xs_r2m(n), 0, 0, 0, 0);
    } else {
        syscall6(11, a, n, 0, 0, 0, 0);
    }
    return 0;
}

// A fork wrapper as tl0c knows one (its body returns the fork's result), so
// until-fork units read past a call of it are 118.
@trusted("raw syscall: fork; 0 in the child, the child's pid in the parent, a negative errno (above 2^64 - 4096) when it fails") fn xs_fork() -> u64 {
    return syscall6(57, 0, 0, 0, 0, 0, 0);
}

@trusted("raw syscall: getpid") fn xs_getpid() -> u64 {
    return syscall6(39, 0, 0, 0, 0, 0, 0);
}

@trusted("raw syscalls: prctl(PR_SET_PDEATHSIG, SIGKILL), then getppid: a forked worker dies with the process that forked it, and exits at once if that one is already gone") fn xs_pdeath(ppid: u64) -> u64 {
    syscall6(157, 1, 9, 0, 0, 0, 0);
    if syscall6(110, 0, 0, 0, 0, 0, 0) != ppid {
        syscall6(231, 0, 0, 0, 0, 0, 0);
    }
    return 0;
}

@trusted("raw syscall: wait4(pid, NULL, 0, NULL): no buffers; the pid reaped or a negative errno") fn xs_reap(pid: u64) -> u64 {
    return syscall6(61, pid, 0, 0, 0, 0, 0);
}

@total fn xs_exit(code: u64) -> u64 {
    exit(code);
    return 0;
}

// sched_setaffinity(0, 128, mask of cpu alone): this process runs only on
// cpu from now on (a forked child inherits it until it pins itself). 0, or
// a negative errno (the CPU is offline or outside the cpuset).
var xs_mask: [u8; 128];
@trusted("raw syscall: sched_setaffinity(0, 128, xs_mask), the 128-byte mask in its own global array with bit cpu set alone (cpu < 1024 by the precondition)") @pre(cpu < 1024) fn xs_pin(cpu: u64) -> u64 {
    let i = 0;
    while i < 128 fuel 128 {
        xs_mask[i] = 0;
        i = i + 1;
    }
    xs_mask[cpu / 8] = 1 << (cpu % 8);
    return syscall6(203, 0, 128, bufaddr(xs_mask), 0, 0, 0);
}

// futex(FUTEX_WAIT) on the shared word at a while its low 32 bits hold v,
// at most ns nanoseconds: returns at once when the word differs; spurious
// wakes and the timeout are the caller's loop. Not FUTEX_PRIVATE: the
// word lives in a MAP_SHARED mapping that several processes map.
var xs_ws: [u8; 16];
@trusted("raw syscall: futex(a, FUTEX_WAIT, v, timeout) on the 8-byte word at a (its declared span), the relative timeout in its own 16-byte xs_ws") @span(a, 8) fn xs_wait(a: u64, v: u64, ns: u64) -> u64 {
    store64(bufaddr(xs_ws), ns / 1000000000);
    store64(bufaddr(xs_ws) + 8, ns % 1000000000);
    return syscall6(202, a, 0, v & 0xFFFFFFFF, bufaddr(xs_ws), 0, 0);
}

// futex(FUTEX_WAKE) of at most n sleepers on the word at a: how many woke.
@trusted("raw syscall: futex(a, FUTEX_WAKE, n) on the 8-byte word at a (its declared span)") @span(a, 8) fn xs_wake(a: u64, n: u64) -> u64 {
    return syscall6(202, a, 1, n & 0x7FFFFFFF, 0, 0, 0);
}

var xs_ts: [u8; 16];
@trusted("raw syscall: clock_gettime(CLOCK_MONOTONIC) into its own 16-byte xs_ts; nanoseconds") fn xs_now() -> u64 {
    syscall6(228, 1, bufaddr(xs_ts), 0, 0, 0, 0);
    return load64(bufaddr(xs_ts)) * 1000000000 + load64(bufaddr(xs_ts) + 8);
}

var xs_cs: [u8; 16];
@trusted("raw syscall: clock_gettime(CLOCK_PROCESS_CPUTIME_ID) into its own 16-byte xs_cs; this process's CPU time in nanoseconds") fn xs_cpu() -> u64 {
    syscall6(228, 2, bufaddr(xs_cs), 0, 0, 0, 0);
    return load64(bufaddr(xs_cs)) * 1000000000 + load64(bufaddr(xs_cs) + 8);
}

// The machine-code leaves, one 4 KiB page made once (xs_jit_init) and
// read+exec from then on. Calls go through tl0c's call2, which saves and
// restores every register a caller may keep, so each costs a call plus
// those pushes and pops (a few ns) on top of its instruction.
//   +0  lfence; rdtsc; shl rdx, 32; or rax, rdx; ret   (xs_tsc)
//   +16 pause; ret                                      (xs_pause)
//   +32 mfence; ret                                     (xs_fence)
// Each line below is 8 code bytes, little-endian; 0x90 (nop) pads.
var xs_jit: u64;

@trusted("raw mmap(2) of one 4096-byte private page, 48 constant code bytes stored into its first 48, then mprotect(2) to read+exec; the page's address goes to xs_jit, which only this function sets") fn xs_jit_init() -> u64 {
    if xs_jit != 0 {
        return xs_jit;
    }
    let p = mmap(4096);
    store64(p, 0xe2c148310fe8ae0f);
    store64(p + 8, 0x909090c3d0094820);
    store64(p + 16, 0x9090909090c390f3);
    store64(p + 24, 0x9090909090909090);
    store64(p + 32, 0x90909090c3f0ae0f);
    store64(p + 40, 0x9090909090909090);
    mprotect(p, 4096, 5);
    xs_jit = p;
    return p;
}

// The time-stamp counter (lfence; rdtsc): a count at the TSC's fixed rate,
// which is not the core clock under boost.
@trusted("call2 into xs_jit_init's read+exec page at offset 0: lfence; rdtsc; shl rdx, 32; or rax, rdx; ret, which touches no memory") fn xs_tsc() -> u64 {
    return call2(xs_jit_init(), 0, 0);
}

// One pause instruction: a spin-wait hint (tl0 has no pause).
@trusted("call2 into xs_jit_init's read+exec page at offset 16: pause; ret, which touches no memory") fn xs_pause() -> u64 {
    call2(xs_jit_init() + 16, 0, 0);
    return 0;
}

// A full fence (mfence): no load after it passes a store before it.
@trusted("call2 into xs_jit_init's read+exec page at offset 32: mfence; ret, which touches no memory") fn xs_fence() -> u64 {
    call2(xs_jit_init() + 32, 0, 0);
    return 0;
}
