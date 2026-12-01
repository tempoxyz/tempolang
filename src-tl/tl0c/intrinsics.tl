// tl0c/intrinsics.tl: the intrinsic registry. Every intrinsic tl0c
// compiles, with the contract the checker holds each call site to. What
// the checker takes on trust (the kernel's x86-64 syscall ABI as read
// below, the CPU's manual, the generator of a page call2 runs) is here and
// nowhere else: a site that meets its contract is proven and counts as
// checked; one that does not is a raw site, which only a @trusted function
// may hold (error 65 in a checked one). So "no @trusted under src-tl"
// leaves exactly this file's contracts trusted. docs/ARCHITECTURE.md (section
// "The intrinsic registry") lists them as a table; scripts/meter.sh counts the
// "// intrinsic " lines as the trusted base (Trusted base ratchet) and the
// "// syscall " lines as the syscall contracts (Syscall contract ratchet);
// tests/intrin checks each contract against the running kernel or CPU (a
// buffer of exactly the contract's size ending at an unmapped page: the
// kernel stays inside it, and where it writes them all, one byte less
// faults). The kernel ABI and the committed seed are stated assumptions;
// this file is what we read in them.
//
// Entries, "intrinsic NAME: contract", one line each:
// intrinsic exit: exit(c) halts with status c; touches no memory
// intrinsic read: read(fd, buf, off, len): buf a global u8 array, off + len within it (gen traps otherwise)
// intrinsic write: write(fd, buf, off, len): as read
// intrinsic wadd: a value: x86 add, wrapping (gen.tl; checked as code, assumes nothing)
// intrinsic wsub: a value: x86 sub, wrapping
// intrinsic wmul: a value: x86 imul, wrapping
// intrinsic sar: a value: x86 sar
// intrinsic slt: a value: 1 when a < b signed, else 0
// intrinsic neg: a value: x86 neg
// intrinsic arena_alloc: n fresh bytes of the bump arena below 2^47, or a trap; a region of n
// intrinsic mmap: mmap(n) (builtin): n fresh read-write private bytes below 2^47, or a trap; a region of n
// intrinsic load64: 8 bytes at a: proven by regions (tl0c/region.tl) at each site, else raw
// intrinsic load8: 1 byte at a: as load64
// intrinsic store64: 8 bytes at a: as load64
// intrinsic store8: 1 byte at a, a value below 256: as load64
// intrinsic argc: the argument count; no memory
// intrinsic argv: argv(i, buf, off, max): at most max bytes of argument i into global array buf at off; raw
// intrinsic mprotect: mprotect(a, n, prot) (builtin): raw: it takes away access regions assume
// intrinsic call2: call2(f, a, b): raw: runs code the program generated; what it touches is the generator's promise
// intrinsic syscall6: syscall6(nr, a1..a6): raw unless nr is one value with a "// syscall" contract below and every buffer it hands the kernel lies in a region as long as the kernel may touch (sf_sys_ok)
// intrinsic bufaddr: bufaddr(g): the address of global array g, a region of g's size
// intrinsic arena_reserve: arena_reserve(n): sets the arena's size before its first use, or a trap; no memory
// intrinsic mulhi: a value: the high word of a * b
// intrinsic adc: a value: a + b + carry-in, wrapping
// intrinsic sbb: a value: a - b - borrow-in, wrapping
// intrinsic carry: a value: the carry of the last adc or sbb
// intrinsic rotl: a value: x86 rol
// intrinsic rotr: a value: x86 ror
// intrinsic not: a value: x86 not
// intrinsic bswap: a value: x86 bswap
// intrinsic prefetch: prefetch(a): a cache-line hint; never faults, touches no memory, returns 0
// intrinsic calldepth: the call depth the prologues keep in r10; no memory
// intrinsic vcopy: vcopy(d, s, n): n bytes (16..256, a constant) at d and at s, proven by regions
// intrinsic vzero: vzero(d, n): n bytes at d, as vcopy
// intrinsic viszero: viszero(a, n): n bytes at a, as vcopy
// intrinsic veq: veq(a, b, n): n bytes at a and at b, as vcopy
// intrinsic mfence: mfence(): a full fence (no later load passes an earlier store); an effect, no memory; 0. test: tests/tl0/fence_pause_rdtsc.tl
// intrinsic pause: pause(): one spin-wait hint; an effect, no memory; 0. test: tests/tl0/fence_pause_rdtsc.tl
// intrinsic rdtsc: rdtsc(): lfence; rdtsc: the time-stamp counter, a plain u64; reads the clock, no memory. test: tests/tl0/fence_pause_rdtsc.tl
// intrinsic load32: load32(a): the 4 bytes at a, little-endian: as load64, width 4. test: tests/tl0/load32_store32.tl
// intrinsic store32: store32(a, v): v into the 4 bytes at a, a trap unless v < 2^32 (proven or checked): as load64, width 4. test: tests/tl0/store32_trap.tl
// intrinsic sfence: sfence(): earlier stores (non-temporal ones too) before later ones; an effect, no memory; 0. test: tests/tl0/sfence_store64_nt.tl
// intrinsic store64_nt: store64_nt(a, v): v into the 8 bytes at a past the caches (movnti): as store64. test: tests/tl0/sfence_store64_nt.tl
// intrinsic fence_sl: fence_sl(): lock or [rsp], 0: no later load passes an earlier store on write-back memory; an effect, no memory; 0. test: tests/tl0/fence_sl.tl
//
// Syscall contracts, "syscall NR name (args): what the kernel may touch":
// syscall 0 read, 1 write, 17 pread64, 18 pwrite64 (fd, b, n): n bytes at b, or b = x + y, n = m - y with m bytes at x
// syscall 2 open (path, flags, mode): 4096 bytes at path (PATH_MAX, read up to its NUL); flags a constant without O_PATH, O_TMPFILE or O_DIRECT; mode <= 07777
// syscall 82 rename (from, to), 87 unlink (path), 21 access (path, mode), 80 chdir (path): 4096 bytes at each path
// syscall 4 stat (path, st): 4096 bytes at path, 144 at st
// syscall 5 fstat (fd, st): 144 bytes at st
// syscall 3 close, 8 lseek, 74 fsync, 75 fdatasync, 77 ftruncate, 285 fallocate, 221 fadvise64, 73 flock, 72 fcntl (commands 1..4 only): no memory
// syscall 7 poll (fds, k, ms): 8 bytes per pollfd, k <= 1024
// syscall 9 mmap fresh (0, n, prot, flags, fd, off): no hint, prot PROT_READ or PROT_READ | PROT_WRITE, flags MAP_SHARED or MAP_PRIVATE with at most MAP_ANONYMOUS, MAP_NORESERVE, MAP_POPULATE, MAP_HUGETLB and a huge page size: new pages, none of the program's; the result, let to a local, is a region of n bytes (n a stable local or a constant) where it is known below 2^47 or below the -errno range (2^64 - 4095 up)
// syscall 9 mmap over (a, n, prot, MAP_FIXED | MAP_PRIVATE or MAP_SHARED [| MAP_NORESERVE | MAP_POPULATE], fd, off): prot as above, n bytes at a: replaces pages the program owns (page-multiple assumption below)
// syscall 28 madvise (a, n, advice): advice a constant; a hint that keeps every byte and mapping (0-3, 11, 14-17, 19-23): no memory; one that may zero pages (4 DONTNEED, 8 FREE, 9 REMOVE, 18 WIPEONFORK): n bytes at a (page-multiple assumption below)
// syscall 202 futex (w, op, v, ts, 0, 0): op FUTEX_WAIT or FUTEX_WAKE, private or shared (0, 1, 128, 129), a constant; 8 bytes at w; a wait's ts 0 or 16 bytes
// syscall 24 sched_yield, 39 getpid, 110 getppid, 109 setpgid, 141 setpriority, 149 mlock, 150 munlock, 37 alarm: no memory
// syscall 57 fork, 56 clone (flags only CLONE_FILES, CLONE_PARENT and the exit signal, a constant; no stack, ids or TLS): no memory; a fork for tl0c/units.tl
// syscall 60 exit, 231 exit_group, 62 kill: no memory
// syscall 61 wait4 (pid, st, opt, ru): 4 bytes at st, ru 0
// syscall 157 prctl (PR_SET_PDEATHSIG, sig): option 1, a constant: no memory
// syscall 98 getrusage (who, ru): 144 bytes at ru
// syscall 97 getrlimit, 160 setrlimit (res, rl): 16 bytes at rl
// syscall 203 sched_setaffinity, 204 sched_getaffinity (pid, n, m): n bytes at m
// syscall 237 mbind (a, n, mode, nm, maxnode, flags): maxnode <= 4096; 8 bytes of nm per 64 nodes, or a zero nm
// syscall 228 clock_gettime (clk, ts): 16 bytes at ts
// syscall 35 nanosleep (req, rem): 16 bytes at req; rem 0 or 16 bytes
// syscall 293 pipe2 (fds, flags): 8 bytes at fds; 53 socketpair (d, t, p, sv): 8 bytes at sv
// syscall 41 socket, 50 listen, 290 eventfd2, 291 epoll_create1, 33 dup2: no memory
// syscall 43 accept, 288 accept4 (fd, 0, 0, flags): no memory
// syscall 51 getsockname, 52 getpeername (fd, a, lenp), and 43 accept, 288 accept4 with an address (fd, a, lenp, flags): 4 bytes at lenp and 128 at a (the kernel copies min(*lenp, the address's length) bytes, and an address is at most sizeof(struct sockaddr_storage), 128, whatever *lenp says)
// syscall 42 connect, 49 bind (fd, a, n): n bytes at a; 54 setsockopt (fd, level, opt, v, n): n bytes at v
// syscall 55 getsockopt (fd, SOL_SOCKET, SO_ERROR, v, lenp): 4 bytes at v and at lenp
// syscall 44 sendto, 45 recvfrom (fd, b, n, flags, 0, 0): as write and read
// syscall 233 epoll_ctl (ep, op, fd, ev): 12 bytes at ev, or a zero ev; 232 epoll_wait (ep, ev, k, ms): 12 bytes per event, k <= 1024
// syscall 318 getrandom (b, n, flags): n bytes at b
// syscall 425 io_uring_setup (entries, p): 120 bytes at p (struct io_uring_params)
// Assumption: the length of a MAP_FIXED mmap or a zeroing madvise is a whole number of pages from a page-aligned a: the kernel acts on [a, a + n rounded up to 4096) and the checker proves n bytes at a (a constant length is checked to be a page multiple; a variable one is assumed)
//
// Raw, and why: execve (59: argv and envp arrays of strings), memfd_create
// (319: a name read to its NUL), munmap (11) and mremap (25) (they unmap
// pages regions rely on), mprotect (10) (it takes away access regions
// assume), other mmaps (an executable mapping or a hint), madvise
// MADV_DONTFORK (10: a child loses the pages), brk (12), rt_sigaction
// (13: a handler is a code address), io_uring_enter (426: its SQEs name
// buffers anywhere), perf_event_open (298: the kernel reads as many bytes
// as the attr says), writev, sendmsg,
// recvmsg (iovecs), ioctl.

// The argument at stack index i is one value (a literal or a constant).
@total fn in_one(i: u64) -> u64 {
    if i >= SF_ARGS {
        return 0;
    }
    return sf_asl[i] == sf_ash[i];
}

// A length at stack index i that the kernel rounds up to whole pages: a
// constant must be a multiple of 4096; any other value is the registry's
// page-multiple assumption.
@total fn in_pages(i: u64) -> u64 {
    if i >= SF_ARGS {
        return 0;
    }
    if sf_asl[i] == sf_ash[i] {
        return (sf_ash[i] & 4095) == 0;
    }
    return 1;
}

// A syscall6 whose number (the argument at stack index base) is one value
// the table above knows, with every buffer it passes the kernel inside a
// region (tl0c/region.tl) as long as the kernel may touch. The entries'
// "// syscall" lines above say which; b = x + y with n = m - y is the sub-span
// rule (rg_subspan_ok).
fn sf_sys_ok(base: u64) -> u64 {
    if base >= SF_ARGS - 7 {
        return 0;
    }
    let v = sf_asl[base];
    if v != sf_ash[base] {
        return 0;
    }
    if v == 3 || v == 33 || v == 57 || v == 60 || v == 62 || v == 231 {
        return 1;
    }
    if v == 0 || v == 1 {
        return rg_span_ok(base + 2, base + 3, 0) || rg_subspan_ok(base + 2, base + 3);
    }
    if v == 293 {
        return rg_span_ok(base + 1, SF_NONE, 8);
    }
    if v == 61 {
        return sf_ash[base + 4] == 0 && rg_span_ok(base + 2, SF_NONE, 4);
    }
    if v == 7 {
        let k = sf_ash[base + 2];
        return k <= 1024 && rg_span_ok(base + 1, SF_NONE, k * 8);
    }
    if v == 41 || v == 50 {
        return 1;
    }
    if v == 43 || v == 288 {
        if sf_ash[base + 2] == 0 && sf_ash[base + 3] == 0 {
            return 1;
        }
        return rg_span_ok(base + 2, SF_NONE, 128) && rg_span_ok(base + 3, SF_NONE, 4);
    }
    // getsockname, getpeername: the address's 128 bytes and lenp's 4
    if v == 51 || v == 52 {
        return rg_span_ok(base + 2, SF_NONE, 128) && rg_span_ok(base + 3, SF_NONE, 4);
    }
    if v == 42 || v == 49 {
        return rg_span_ok(base + 2, base + 3, 0);
    }
    if v == 54 {
        return rg_span_ok(base + 4, base + 5, 0);
    }
    if v == 44 || v == 45 {
        return sf_ash[base + 5] == 0 && sf_ash[base + 6] == 0 && (rg_span_ok(base + 2, base + 3, 0) || rg_subspan_ok(base + 2, base + 3));
    }
    if v == 24 || v == 39 {
        return 1;
    }
    if v == 228 {
        return rg_span_ok(base + 2, SF_NONE, 16);
    }
    if v == 35 {
        return rg_span_ok(base + 1, SF_NONE, 16) && (sf_ash[base + 2] == 0 || rg_span_ok(base + 2, SF_NONE, 16));
    }
    if v == 8 || v == 74 || v == 77 || v == 291 || v == 290 || v == 110 {
        return 1;
    }
    if v == 72 {
        return sf_asl[base + 2] >= 1 && sf_ash[base + 2] <= 4;
    }
    if v == 17 || v == 18 {
        return rg_span_ok(base + 2, base + 3, 0) || rg_subspan_ok(base + 2, base + 3);
    }
    if v == 5 {
        return rg_span_ok(base + 2, SF_NONE, 144);
    }
    if v == 53 {
        return rg_span_ok(base + 4, SF_NONE, 8);
    }
    if v == 204 || v == 203 {
        return rg_span_ok(base + 3, base + 2, 0);
    }
    if v == 233 {
        return sf_ash[base + 4] == 0 || rg_span_ok(base + 4, SF_NONE, 12);
    }
    if v == 232 {
        let k = sf_ash[base + 3];
        return k <= 1024 && rg_span_ok(base + 2, SF_NONE, k * 12);
    }
    if v == 2 {
        let f = sf_ash[base + 2];
        return rg_span_ok(base + 1, SF_NONE, 4096) && sf_asl[base + 2] == f && (f & 18446744073708822588) == 0 && sf_ash[base + 3] <= 4095;
    }
    if v == 82 {
        return rg_span_ok(base + 1, SF_NONE, 4096) && rg_span_ok(base + 2, SF_NONE, 4096);
    }
    if v == 87 || v == 21 || v == 80 {
        return rg_span_ok(base + 1, SF_NONE, 4096);
    }
    if v == 4 {
        return rg_span_ok(base + 1, SF_NONE, 4096) && rg_span_ok(base + 2, SF_NONE, 144);
    }
    if v == 9 {
        if sf_mmap_fresh(base) {
            return 1;
        }
        // MAP_FIXED over pages the program owns: n bytes at a, and n a
        // page multiple when it is a constant (in_pages).
        let p = sf_ash[base + 3];
        let f = sf_ash[base + 4];
        return in_one(base + 3) && (p == 1 || p == 3) && in_one(base + 4) && (f & 16) != 0 && ((f & 3) == 1 || (f & 3) == 2) && (f & 18446744073709502444) == 0 && in_pages(base + 2) && rg_span_ok(base + 1, base + 2, 0);
    }
    if v == 56 {
        let f = sf_ash[base + 1];
        return sf_asl[base + 1] == f && (f & 18446744073709517568) == 0 && sf_ash[base + 2] == 0 && sf_ash[base + 3] == 0 && sf_ash[base + 4] == 0 && sf_ash[base + 5] == 0;
    }
    // getrandom(2) of (b, n, flags): n bytes at b (tl0c/det.tl's rand seams)
    if v == 318 {
        return rg_span_ok(base + 1, base + 2, 0) || rg_subspan_ok(base + 1, base + 2);
    }
    if v == 75 || v == 285 || v == 221 || v == 73 || v == 109 || v == 141 || v == 149 || v == 150 || v == 37 {
        return 1;
    }
    if v == 28 {
        if !in_one(base + 3) {
            return 0;
        }
        let a = sf_ash[base + 3];
        if a <= 3 || a == 11 || (a >= 14 && a <= 17) || (a >= 19 && a <= 23) {
            return 1;
        }
        if a == 4 || a == 8 || a == 9 || a == 18 {
            return in_pages(base + 2) && (rg_span_ok(base + 1, base + 2, 0) || rg_subspan_ok(base + 1, base + 2));
        }
        return 0;
    }
    if v == 202 {
        if !in_one(base + 2) {
            return 0;
        }
        let op = sf_ash[base + 2];
        if !rg_span_ok(base + 1, SF_NONE, 8) {
            return 0;
        }
        if op == 1 || op == 129 {
            return 1;
        }
        if op == 0 || op == 128 {
            return sf_ash[base + 4] == 0 || rg_span_ok(base + 4, SF_NONE, 16);
        }
        return 0;
    }
    if v == 157 {
        return in_one(base + 1) && sf_ash[base + 1] == 1;
    }
    if v == 98 {
        return rg_span_ok(base + 2, SF_NONE, 144);
    }
    if v == 97 || v == 160 {
        return rg_span_ok(base + 2, SF_NONE, 16);
    }
    if v == 237 {
        let m = sf_ash[base + 5];
        if m > 4096 {
            return 0;
        }
        return sf_ash[base + 4] == 0 || rg_span_ok(base + 4, SF_NONE, (m + 63) / 64 * 8);
    }
    if v == 55 {
        return in_one(base + 2) && sf_ash[base + 2] == 1 && in_one(base + 3) && sf_ash[base + 3] == 4 && rg_span_ok(base + 4, SF_NONE, 4) && rg_span_ok(base + 5, SF_NONE, 4);
    }
    if v == 425 {
        return rg_span_ok(base + 2, SF_NONE, 120);
    }
    return 0;
}

// A fresh mmap at stack index base: (0, n, prot, flags, fd, off) with no
// hint, prot PROT_READ (1) or PROT_READ | PROT_WRITE (3), flags a constant
// of MAP_SHARED (1) or MAP_PRIVATE (2) with at most MAP_ANONYMOUS (0x20),
// MAP_NORESERVE (0x4000), MAP_POPULATE (0x8000), MAP_HUGETLB (0x40000)
// and a huge page size (bits 26..31) besides: no MAP_FIXED, no
// MAP_FIXED_NOREPLACE, no executable pages. The kernel maps new pages
// below 2^47 (no hint) or fails with -errno, at or above it, and touches
// none of the program's; the result is a span of n bytes where a stable
// local holds it and it is known below 2^47 (region.tl rg_let).
@total fn sf_mmap_fresh(base: u64) -> u64 {
    if base >= SF_ARGS - 7 {
        return 0;
    }
    let p = sf_ash[base + 3];
    let f = sf_ash[base + 4];
    return sf_asl[base] == 9 && sf_ash[base] == 9 && sf_ash[base + 1] == 0 && sf_asl[base + 3] == p && (p == 1 || p == 3) && sf_asl[base + 4] == f && ((f & 3) == 1 || (f & 3) == 2) && (f & 18446744069481381852) == 0;
}
