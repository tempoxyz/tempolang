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
// intrinsic call2: call2(f, a, b): raw unless the enclosing fn has @jit, f is a proven-nonzero @call2(...) global holding only 0 or a sealed RX JIT page (mprotect(..., 5)), and a, b and any declared control-block pointers carry proven spans matching its contract (sf_call2_ok)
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
// syscall 157 prctl (PR_SET_PDEATHSIG, sig; PR_SET_CHILD_SUBREAPER, on): option 1 or 36, a constant: no memory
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
        return in_one(base + 1) && (sf_ash[base + 1] == 1 || sf_ash[base + 1] == 36);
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


// ---- checked call2 contracts (@call2 on JIT page globals) ----
//
// A scalar u64 global holding a JIT code page may declare its ABI:
//   @call2(A, B[, OFF, LEN, ...]) var g: u64;
// A: required byte span for arg1 (a), or 0 if scalar.
// B: 0 if scalar, constant bytes K for arg2 (b), at(OFF) [* S] requiring
//    b to span (u64 stored at a + OFF) * S bytes, or mode(MOFF, OFF, POFF, P1)
//    which requires a + OFF / arg2 in mode 0 (no nonzero store to a + MOFF on
//    the path), and in mode 1 (a + MOFF stored >= 1 on the path and restored
//    to 0 by the immediately following store64(a + MOFF, 0); statement)
//    allows arg2 == 0 and requires P1 bytes for the pointer stored at a + POFF.
// Optional (OFF, LEN) pairs check pointers stored at a + OFF: LEN is either
// constant bytes K or arg2 [* S] (requiring S * b bytes).
//
// Soundness (c2_scan + sf_call2_ok):
// - Every assignment to g in the program must store 0 or a page originating
//   from a function that unconditionally seals a local page read+exec via
//   mprotect(x, _, 5) at top level (with no later reassignment, mprotect or
//   syscall6 before return x), propagated by least fixed point through
//   builder/checker wrappers; g must not be shadowed, have a nonzero
//   initializer, or be passed to bufaddr/mprotect/unmapping syscalls.
//   Violation 65 otherwise.
// - Each call2(g, a, b) site outside @trusted must be in a @jit function,
//   prove g >= 1, and prove every required span for a, b and (OFF, LEN).

const C2_MAX = 64;
const C2_MP = 4;
const C2_MPS = 256;
const C2_MC = 64;
const C2_ROUNDS = 16;

var c2_wtxt: [u8; 16] = "at\0mode\0arg2\0";
var c2_pat: u64;
var c2_vtok: [u64; SYM_CAP];
var c2_id: [u8; SYM_CAP];
var c2_nc: u64;
var c2_a: [u64; C2_MAX];
var c2_bk: [u8; C2_MAX];
var c2_bv: [u64; C2_MAX];
var c2_bs: [u64; C2_MAX];
var c2_bmoff: [u64; C2_MAX];
var c2_bpoff: [u64; C2_MAX];
var c2_bp1: [u64; C2_MAX];
var c2_np: [u8; C2_MAX];
var c2_poff: [u64; C2_MPS];
var c2_pk: [u8; C2_MPS];
var c2_pv: [u64; C2_MPS];

var c2_fok: [u8; SF_FN];
var c2_gok: [u8; SYM_CAP];
var c2_gbad: [u8; SYM_CAP];
var c2_gseen: [u8; SYM_CAP];
var c2_gfail: [u8; SYM_CAP];

var c2_mn: u64;
var c2_mlive: u64;
var c2_mb: [u64; C2_MC];
var c2_moff: [u64; C2_MC];
var c2_mlo: [u64; C2_MC];
var c2_mhi: [u64; C2_MC];
var c2_msym: [u64; C2_MC];
var c2_mtok: [u64; C2_MC];
var c2_mend: [u64; C2_MC];
var c2_mrk: [u64; C2_MC];
var c2_mrv: [u64; C2_MC];
var c2_mrr: [u64; C2_MC];
var c2_ab: u64;
var c2_ao: u64;

@total fn c2_attr_var(name: u64) -> u64 {
    if name >= SYM_CAP {
        return 0;
    }
    c2_vtok[name] = c2_pat;
    c2_pat = 0;
    return 0;
}

@total fn c2_word_eq(sym: u64, w: u64) -> u64 {
    if sym >= SYM_CAP {
        return 0;
    }
    let ws = 0;
    let wn = 2;
    if w == 1 {
        ws = 3;
        wn = 4;
    } else if w == 2 {
        ws = 8;
        wn = 4;
    }
    if sym_len[sym] != wn {
        return 0;
    }
    let st = sym_start[sym];
    let k = 0;
    while k < wn fuel 4 {
        let p = st + k;
        let q = ws + k;
        if p >= POOL_CAP || q >= 16 {
            return 0;
        }
        if sym_pool[p] != c2_wtxt[q] {
            return 0;
        }
        k = k + 1;
    }
    return 1;
}

// Next top-level "," in [t, e), or e.
@total fn c2_comma(t: u64, e: u64) -> u64 {
    let d = 0;
    while t < e && t < MAX_TOK fuel MAX_TOK {
        if sf_isp(t, P_LP) {
            if d < MAX_TOK {
                d = d + 1;
            }
        } else if sf_isp(t, P_RP) {
            if d > 0 {
                d = d - 1;
            }
        } else if d == 0 && sf_isp(t, P_COMMA) {
            return t;
        }
        t = t + 1;
    }
    return e;
}

// End token of a call argument starting at t (the depth-0 "," or ")").
@total fn c2_arg_end(t: u64) -> u64 {
    let d = 0;
    let n = t0_n_tok;
    if n > MAX_TOK {
        n = MAX_TOK;
    }
    while t < n && t < MAX_TOK fuel MAX_TOK {
        if sf_isp(t, P_LP) || sf_isp(t, P_LS) {
            if d < MAX_TOK {
                d = d + 1;
            }
        } else if sf_isp(t, P_RP) || sf_isp(t, P_RS) {
            if d == 0 {
                return t;
            }
            d = d - 1;
        } else if d == 0 && sf_isp(t, P_COMMA) {
            return t;
        }
        t = t + 1;
    }
    return t;
}

// Parse @call2(A, B[, OFF, LEN, ...]) for global s with first inner token vt.
fn c2_parse(s: u64, vt: u64) -> u64 {
    if s >= SYM_CAP || vt < 1 || vt >= MAX_TOK {
        fail_at(1, 0);
    }
    let e = sf_match(vt - 1);
    if c2_nc >= C2_MAX || !rg_gcand(s) {
        tp = vt;
        t0_fail(60);
    }
    let c1 = c2_comma(vt, e);
    if c1 >= e || !rg_garg(vt, c1) || rg_gcap != 0 {
        tp = vt;
        t0_fail(60);
    }
    let ka = rg_gval;
    let t2 = c1 + 1;
    let c2 = c2_comma(t2, e);
    let bk = 0;
    let bv = 0;
    let bs = 1;
    let bmoff = 0;
    let bpoff = 0;
    let bp1 = 0;
    if t2 + 3 < c2 && sf_tk(t2) == TK_IDENT && c2_word_eq(sf_ts(t2), 0) && sf_isp(t2 + 1, P_LP) {
        bk = 2;
        let rp = sf_match(t2 + 1);
        if rp >= c2 || !rg_garg(t2 + 2, rp) || rg_gcap != 0 || ka < 8 || rg_gval > ka - 8 {
            tp = t2;
            t0_fail(60);
        }
        bv = rg_gval;
        if rp + 1 == c2 {
            bs = 1;
        } else if rp + 3 == c2 && sf_isp(rp + 1, P_STAR) {
            bs = rg_cval(rp + 2);
            if bs == 0 {
                tp = t2;
                t0_fail(60);
            }
        } else {
            tp = t2;
            t0_fail(60);
        }
    } else if t2 + 7 < c2 && sf_tk(t2) == TK_IDENT && c2_word_eq(sf_ts(t2), 1) && sf_isp(t2 + 1, P_LP) {
        bk = 3;
        let rp = sf_match(t2 + 1);
        if rp + 1 != c2 || ka < 8 {
            tp = t2;
            t0_fail(60);
        }
        let m1 = c2_comma(t2 + 2, rp);
        if m1 >= rp || !rg_garg(t2 + 2, m1) || rg_gcap != 0 || rg_gval > ka - 8 {
            tp = t2;
            t0_fail(60);
        }
        bmoff = rg_gval;
        let m2 = c2_comma(m1 + 1, rp);
        if m2 >= rp || !rg_garg(m1 + 1, m2) || rg_gcap != 0 || rg_gval > ka - 8 {
            tp = t2;
            t0_fail(60);
        }
        bv = rg_gval;
        let m3 = c2_comma(m2 + 1, rp);
        if m3 >= rp || !rg_garg(m2 + 1, m3) || rg_gcap != 0 || rg_gval > ka - 8 {
            tp = t2;
            t0_fail(60);
        }
        bpoff = rg_gval;
        if c2_comma(m3 + 1, rp) < rp || !rg_garg(m3 + 1, rp) || rg_gcap != 0 || rg_gval == 0 {
            tp = t2;
            t0_fail(60);
        }
        bp1 = rg_gval;
    } else {
        if !rg_garg(t2, c2) || rg_gcap != 0 {
            tp = t2;
            t0_fail(60);
        }
        if rg_gval != 0 {
            bk = 1;
            bv = rg_gval;
        }
    }
    let id = c2_nc;
    if id >= C2_MAX {
        fail_at(1, 0);
    }
    c2_nc = id + 1;
    c2_id[s] = id + 1;
    c2_a[id] = ka;
    c2_bk[id] = bk;
    c2_bv[id] = bv;
    c2_bs[id] = bs;
    c2_bmoff[id] = bmoff;
    c2_bpoff[id] = bpoff;
    c2_bp1[id] = bp1;
    c2_np[id] = 0;
    let np = 0;
    while c2 < e && np < C2_MP fuel C2_MP {
        let t3 = c2 + 1;
        let c3 = c2_comma(t3, e);
        if c3 >= e || !rg_garg(t3, c3) || rg_gcap != 0 || ka < 8 || rg_gval > ka - 8 {
            tp = t3;
            t0_fail(60);
        }
        let poff = rg_gval;
        let t4 = c3 + 1;
        let c4 = c2_comma(t4, e);
        let pk = 0;
        let pv = 0;
        if t4 < c4 && sf_tk(t4) == TK_IDENT && c2_word_eq(sf_ts(t4), 2) {
            pk = 2;
            if t4 + 1 == c4 {
                pv = 1;
            } else if t4 + 3 == c4 && sf_isp(t4 + 1, P_STAR) {
                pv = rg_cval(t4 + 2);
                if pv == 0 {
                    tp = t4;
                    t0_fail(60);
                }
            } else {
                tp = t4;
                t0_fail(60);
            }
        } else {
            if !rg_garg(t4, c4) || rg_gcap != 0 || rg_gval == 0 {
                tp = t4;
                t0_fail(60);
            }
            pk = 1;
            pv = rg_gval;
        }
        let slot = id * C2_MP + np;
        if slot >= C2_MPS {
            fail_at(1, 0);
        }
        c2_poff[slot] = poff;
        c2_pk[slot] = pk;
        c2_pv[slot] = pv;
        np = np + 1;
        c2 = c4;
    }
    if c2 < e {
        tp = c2;
        t0_fail(60);
    }
    c2_np[id] = np;
    return 0;
}

// 1 when function i unconditionally seals a non-parameter local x with
// mprotect(x, _, 5) at top level (brace depth 0, declared with "let x = ..."
// earlier), never reassigns x or calls mprotect/syscall6 afterwards, returns
// only 0 before it, and returns only 0 or x after it (at least one return x).
fn c2_sealer(i: u64) -> u64 {
    if i >= SF_FN {
        return 0;
    }
    let b = sf_bs[i];
    let e = sf_be[i];
    if e > MAX_TOK || b >= e || b + 1 >= e {
        return 0;
    }
    let d = 0;
    let u = b + 1;
    while u < e && u + 6 < e fuel MAX_TOK {
        if sf_isp(u, P_LB) {
            if d < MAX_TOK {
                d = d + 1;
            }
        } else if sf_isp(u, P_RB) {
            if d > 0 {
                d = d - 1;
            }
        } else if d == 0 && sf_tk(u) == TK_IDENT && sf_ts(u) == S_MPROTECT && sf_isp(u + 1, P_LP) {
            let rp = sf_match(u + 1);
            if rp < e && sf_tk(u + 2) == TK_IDENT && sf_isp(u + 3, P_COMMA) {
                let a2 = rg_gargn(u + 1, 2);
                if a2 != SF_NONE && rg_gae == a2 + 1 && sf_tk(a2) == TK_NUM && sf_tv(a2) == 5 {
                    let x = sf_ts(u + 2);
                    if rg_pof(i, x) == SF_NONE {
                        let ok = 1;
                        let got = 0;
                        let has_let = 0;
                        let v = b + 1;
                        while v < e && v + 2 < e fuel MAX_TOK {
                            if v > 0 && v < u && sf_iskw(v - 1, S_LET) && sf_tk(v) == TK_IDENT && sf_ts(v) == x && sf_isp(v + 1, P_EQ) {
                                has_let = 1;
                            }
                            if v > 0 && v > rp && sf_tk(v) == TK_IDENT && sf_ts(v) == x && sf_isp(v + 1, P_EQ) && !sf_isp(v - 1, P_DOT) {
                                ok = 0;
                            }
                            if v > rp && sf_tk(v) == TK_IDENT && sf_isp(v + 1, P_LP) && (sf_ts(v) == S_MPROTECT || sf_ts(v) == S_SYSCALL6) {
                                ok = 0;
                            }
                            if sf_iskw(v, S_RETURN) {
                                if sf_tk(v + 1) == TK_NUM && sf_tv(v + 1) == 0 && sf_isp(v + 2, P_SEMI) {
                                    // return 0
                                } else if v > rp && sf_tk(v + 1) == TK_IDENT && sf_ts(v + 1) == x && sf_isp(v + 2, P_SEMI) {
                                    got = 1;
                                } else {
                                    ok = 0;
                                }
                            }
                            v = v + 1;
                        }
                        if ok && got && has_let {
                            return 1;
                        }
                    }
                }
            }
        }
        u = u + 1;
    }
    return 0;
}

// RHS at token a ending at ";": 2 valid non-zero JIT page (c2_gok global or
// c2_fok call), 1 literal 0, 0 otherwise.
fn c2_rhs_ok(a: u64) -> u64 {
    if a >= MAX_TOK - 2 {
        return 0;
    }
    if sf_tk(a) == TK_NUM && sf_tv(a) == 0 && sf_isp(a + 1, P_SEMI) {
        return 1;
    }
    if sf_tk(a) == TK_IDENT && sf_isp(a + 1, P_SEMI) {
        let h = sf_ts(a);
        if h < SYM_CAP && c2_gok[h] != 0 {
            return 2;
        }
        return 0;
    }
    if sf_tk(a) == TK_IDENT && sf_isp(a + 1, P_LP) {
        let f = sf_ts(a);
        let rp = sf_match(a + 1);
        if rp < MAX_TOK - 1 && sf_isp(rp + 1, P_SEMI) && f < SYM_CAP && sf_user(f) {
            let j = sf_fn_of(f);
            if j < SF_FN && c2_fok[j] != 0 {
                return 2;
            }
        }
    }
    return 0;
}

// 2 when non-parameter local v in function i is only initialized/assigned
// 0 or valid JIT pages (with at least one non-zero).
fn c2_loc_ok(i: u64, v: u64) -> u64 {
    if i >= SF_FN || v >= SYM_CAP || rg_pof(i, v) != SF_NONE {
        return 0;
    }
    let b = sf_bs[i];
    let e = sf_be[i];
    if e > MAX_TOK || b >= e {
        return 0;
    }
    let got = 0;
    let has_let = 0;
    let t = b;
    while t < e && t + 2 < e fuel MAX_TOK {
        if sf_tk(t) == TK_IDENT && sf_ts(t) == v && sf_isp(t + 1, P_EQ) && (t == 0 || !sf_isp(t - 1, P_DOT)) {
            if t > 0 && sf_iskw(t - 1, S_LET) {
                has_let = 1;
            }
            let r = c2_rhs_ok(t + 2);
            if r == 0 {
                return 0;
            }
            if r == 2 {
                got = 1;
            }
        }
        t = t + 1;
    }
    if has_let && got {
        return 2;
    }
    return 0;
}

// 1 when every return of function i returns 0 or a proven JIT page (at least
// one non-zero).
fn c2_fn_ret_ok(i: u64) -> u64 {
    if i >= SF_FN {
        return 0;
    }
    let b = sf_bs[i];
    let e = sf_be[i];
    if e > MAX_TOK || b >= e {
        return 0;
    }
    let got = 0;
    let t = b;
    while t < e && t + 2 < e fuel MAX_TOK {
        if sf_iskw(t, S_RETURN) {
            let r = c2_rhs_ok(t + 1);
            if r == 0 && sf_tk(t + 1) == TK_IDENT && sf_isp(t + 2, P_SEMI) {
                r = c2_loc_ok(i, sf_ts(t + 1));
            }
            if r == 0 {
                return 0;
            }
            if r == 2 {
                got = 1;
            }
        }
        t = t + 1;
    }
    return got;
}

// Once per program (after rg_gspans): parse @call2(...) declarations and
// prove JIT page provenance for all @call2 globals.
fn c2_scan() -> u64 {
    let s = 0;
    while s < SYM_CAP fuel SYM_CAP {
        let vt = c2_vtok[s];
        if vt != 0 {
            c2_parse(s, vt);
        }
        s = s + 1;
    }
    if c2_nc == 0 {
        return 0;
    }
    let n = t0_n_tok;
    if n > MAX_TOK {
        fail_at(1, 0);
    }
    s = 0;
    while s < SYM_CAP fuel SYM_CAP {
        if rg_gshd[s] != 0 || !rg_gcand(s) {
            c2_gbad[s] = 1;
        }
        s = s + 1;
    }
    let t = 1;
    while t < n && t + 6 < n fuel MAX_TOK {
        if sf_iskw(t - 1, S_VAR) && sf_tk(t) == TK_IDENT && sf_isp(t + 3, P_EQ) {
            let g = sf_ts(t);
            if !(sf_tk(t + 4) == TK_NUM && sf_tv(t + 4) == 0 && sf_isp(t + 5, P_SEMI)) {
                c2_gbad[g] = 1;
            }
        }
        if sf_tk(t) == TK_IDENT && sf_isp(t + 1, P_LP) {
            let f = sf_ts(t);
            let bad = f == S_MPROTECT || f == S_BUFADDR;
            if f == S_SYSCALL6 && rg_gsys_bad(t) {
                bad = 1;
            }
            if bad {
                let e = sf_match(t + 1);
                let u = t + 2;
                while u < e fuel MAX_TOK {
                    if sf_tk(u) == TK_IDENT {
                        c2_gbad[sf_ts(u)] = 1;
                    }
                    u = u + 1;
                }
            }
        }
        t = t + 1;
    }
    let i = 0;
    while i < n_fl && i < SF_FN fuel SF_FN {
        if c2_sealer(i) {
            c2_fok[i] = 1;
        }
        i = i + 1;
    }
    let round = 0;
    let more = 1;
    while more && round < C2_ROUNDS fuel C2_ROUNDS {
        more = 0;
        round = round + 1;
        s = 0;
        while s < SYM_CAP fuel SYM_CAP {
            c2_gseen[s] = 0;
            c2_gfail[s] = 0;
            s = s + 1;
        }
        i = 0;
        while i < n_fl && i < SF_FN fuel SF_FN {
            let b = sf_bs[i];
            let e = sf_be[i];
            if e <= MAX_TOK && b <= e {
                let u = b;
                while u < e && u + 2 < e fuel MAX_TOK {
                    if sf_tk(u) == TK_IDENT && sf_isp(u + 1, P_EQ) && (u == 0 || (!sf_isp(u - 1, P_DOT) && !sf_iskw(u - 1, S_LET) && !sf_iskw(u - 1, S_VAR))) {
                        let g = sf_ts(u);
                        if g < SYM_CAP && c2_gbad[g] == 0 && c2_gok[g] == 0 {
                            let r = c2_rhs_ok(u + 2);
                            if r == 0 && sf_tk(u + 2) == TK_IDENT && sf_isp(u + 3, P_SEMI) {
                                r = c2_loc_ok(i, sf_ts(u + 2));
                            }
                            if r == 0 {
                                c2_gfail[g] = 1;
                            } else if r == 2 {
                                c2_gseen[g] = 1;
                            }
                        }
                    }
                    u = u + 1;
                }
            }
            i = i + 1;
        }
        s = 0;
        while s < SYM_CAP fuel SYM_CAP {
            if c2_gbad[s] == 0 && c2_gok[s] == 0 && c2_gfail[s] == 0 && (c2_gseen[s] != 0 || c2_id[s] != 0) {
                c2_gok[s] = 1;
                more = 1;
            }
            s = s + 1;
        }
        i = 0;
        while i < n_fl && i < SF_FN fuel SF_FN {
            if c2_fok[i] == 0 && c2_fn_ret_ok(i) {
                c2_fok[i] = 1;
                more = 1;
            }
            i = i + 1;
        }
    }
    s = 0;
    while s < SYM_CAP fuel SYM_CAP {
        if c2_id[s] != 0 && (c2_gbad[s] != 0 || c2_gok[s] == 0) {
            let vt = c2_vtok[s];
            if vt < MAX_TOK {
                sf_viol(65, tok_line[vt]);
            }
        }
        s = s + 1;
    }
    return 0;
}

// Determinism (tl0c/det.tl): a call2 at token t in @jit function me targeting
// a verified @call2 global.
@total fn c2_det_ok(me: u64, t: u64) -> u64 {
    if me >= SYM_CAP || ic_jit[me] == 0 || t >= MAX_TOK - 3 {
        return 0;
    }
    if !sf_isp(t + 1, P_LP) || sf_tk(t + 2) != TK_IDENT || !sf_isp(t + 3, P_COMMA) {
        return 0;
    }
    let g = sf_ts(t + 2);
    return c2_id[g] != 0 && c2_gok[g] != 0;
}

// ---- control-block store tracker ----

// Function entry: reset slot counter and live mask.
@total fn c2_m_reset() -> u64 {
    c2_mn = 0;
    c2_mlive = 0;
    return 0;
}

// Mid-function invalidation (calls, loops, unknown stores): clear live bits
// only, keeping c2_mn monotonic so branch masks never alias a reused slot.
@total fn c2_m_clear() -> u64 {
    c2_mlive = 0;
    return 0;
}

@total fn c2_m_join(tmask: u64, tx: u64, ex: u64) -> u64 {
    if tx != 0 {
        return 0;
    }
    if ex != 0 {
        c2_mlive = tmask;
        return 0;
    }
    c2_mlive = tmask & c2_mlive;
    return 0;
}

@total fn c2_expr_uses(a: u64, b: u64, s: u64) -> u64 {
    let t = a;
    while t < b && t < MAX_TOK fuel MAX_TOK {
        if sf_tk(t) == TK_IDENT && sf_ts(t) == s {
            return 1;
        }
        t = t + 1;
    }
    return 0;
}

@total fn c2_m_drop(s: u64) -> u64 {
    if c2_mlive == 0 {
        return 0;
    }
    let i = 0;
    while i < c2_mn && i < C2_MC fuel C2_MC {
        if ((c2_mlive >> i) & 1) != 0 {
            let kill = c2_mb[i] == s || c2_msym[i] == s;
            if kill == 0 && c2_mrk[i] == RG_SPAN && rg_sn(c2_mrr[i]) == s {
                kill = 1;
            }
            if kill == 0 && c2_expr_uses(c2_mtok[i], c2_mend[i], s) != 0 {
                kill = 1;
            }
            if kill {
                c2_mlive = c2_mlive & (T0_U64_MAX ^ (1 << i));
            }
        }
        i = i + 1;
    }
    return 0;
}

@total fn c2_m_store(is_place: u64, gs: u64) -> u64 {
    if is_place != 0 {
        c2_mlive = 0;
        return 0;
    }
    if gs != SF_NONE {
        c2_m_drop(gs);
    }
    return 0;
}

// Match address expression at token t: local x, x + K, bufaddr(G), or
// bufaddr(G) + K, followed by "," or ")". Sets c2_ab and c2_ao.
@total fn c2_addr_shape(t: u64) -> u64 {
    if t >= MAX_TOK - 6 {
        return 0;
    }
    if sf_tk(t) == TK_IDENT && rg_local(sf_ts(t)) {
        if sf_isp(t + 1, P_COMMA) || sf_isp(t + 1, P_RP) {
            c2_ab = sf_ts(t);
            c2_ao = 0;
            return 1;
        }
        if sf_isp(t + 1, P_PLUS) && rg_gnum(t + 2) && rg_gval <= SF_ADDR_TOP && (sf_isp(t + 3, P_COMMA) || sf_isp(t + 3, P_RP)) {
            c2_ab = sf_ts(t);
            c2_ao = rg_gval;
            return 1;
        }
        return 0;
    }
    if sf_iskw(t, S_BUFADDR) && sf_isp(t + 1, P_LP) && sf_tk(t + 2) == TK_IDENT && sf_isp(t + 3, P_RP) {
        let g = sf_ts(t + 2);
        if g < SYM_CAP && gv_def[g] && ty_kind[gv_ty[g]] == TYK_ARR {
            if sf_isp(t + 4, P_COMMA) || sf_isp(t + 4, P_RP) {
                c2_ab = SYM_CAP + g;
                c2_ao = 0;
                return 1;
            }
            if sf_isp(t + 4, P_PLUS) && rg_gnum(t + 5) && rg_gval <= SF_ADDR_TOP && (sf_isp(t + 6, P_COMMA) || sf_isp(t + 6, P_RP)) {
                c2_ab = SYM_CAP + g;
                c2_ao = rg_gval;
                return 1;
            }
        }
    }
    return 0;
}

@total fn c2_m_clob(b: u64, off: u64, w: u64) -> u64 {
    if c2_mlive == 0 {
        return 0;
    }
    let i = 0;
    while i < c2_mn && i < C2_MC fuel C2_MC {
        if ((c2_mlive >> i) & 1) != 0 {
            let kill = 0;
            if c2_mb[i] != b {
                kill = 1;
            } else {
                let mo = c2_moff[i];
                if w <= 8 && mo <= SF_ADDR_TOP && off <= SF_ADDR_TOP && mo < off + w && off < mo + 8 {
                    kill = 1;
                }
            }
            if kill {
                c2_mlive = c2_mlive & (T0_U64_MAX ^ (1 << i));
            }
        }
        i = i + 1;
    }
    return 0;
}

fn c2_m_call(n: u64, base: u64, na: u64) -> u64 {
    if c2_nc == 0 {
        return 0;
    }
    if n == S_STORE64 || n == S_STORE64_NT || n == S_STORE32 || n == S_STORE8 {
        if na >= 2 && base < SF_ARGS - 1 && c2_addr_shape(rg_at[base]) {
            let b = c2_ab;
            let off = c2_ao;
            let w = 8;
            if n == S_STORE32 {
                w = 4;
            } else if n == S_STORE8 {
                w = 1;
            }
            c2_m_clob(b, off, w);
            if n == S_STORE64 && c2_mn < C2_MC {
                let i = c2_mn;
                c2_mn = i + 1;
                c2_mb[i] = b;
                c2_moff[i] = off;
                c2_mlo[i] = sf_asl[base + 1];
                c2_mhi[i] = sf_ash[base + 1];
                c2_msym[i] = sf_ass[base + 1];
                c2_mtok[i] = rg_at[base + 1];
                c2_mend[i] = c2_arg_end(rg_at[base + 1]);
                c2_mrk[i] = rg_ak[base + 1];
                c2_mrv[i] = rg_av[base + 1];
                c2_mrr[i] = rg_ar[base + 1];
                c2_mlive = c2_mlive | (1 << i);
            }
        } else {
            c2_mlive = 0;
        }
        return 0;
    }
    if !pu_intrinsic_pure(n) && n != S_EXIT && n != S_WRITE && n != S_ADC && n != S_SBB {
        c2_mlive = 0;
    }
    return 0;
}

@total fn c2_m_find(b: u64, off: u64) -> u64 {
    let i = c2_mn;
    if i > C2_MC {
        i = C2_MC;
    }
    while i > 0 fuel C2_MC {
        i = i - 1;
        if ((c2_mlive >> i) & 1) != 0 && c2_mb[i] == b && c2_moff[i] == off {
            return i;
        }
    }
    return C2_MC;
}

// Copy recorded store si into argument stack slot tmp.
@total fn c2_load_tmp(tmp: u64, si: u64) -> u64 {
    if tmp >= SF_ARGS || si >= C2_MC {
        return 0;
    }
    sf_asl[tmp] = c2_mlo[si];
    sf_ash[tmp] = c2_mhi[si];
    sf_ass[tmp] = c2_msym[si];
    rg_ak[tmp] = c2_mrk[si];
    rg_av[tmp] = c2_mrv[si];
    rg_ar[tmp] = c2_mrr[si];
    rg_at[tmp] = c2_mtok[si];
    return 0;
}

// Verify call2(...) whose arg0 starts at ft is a standalone statement
// immediately followed by store64(<b1 + off>, 0); so mode-1 is restored.
fn c2_mode_clear_next(ft: u64, b1: u64, off: u64) -> u64 {
    if ft < 3 || ft >= MAX_TOK - 8 || !sf_isp(ft - 1, P_LP) {
        return 0;
    }
    if !(sf_isp(ft - 3, P_SEMI) || sf_isp(ft - 3, P_LB) || sf_isp(ft - 3, P_RB)) {
        return 0;
    }
    let crp = sf_match(ft - 1);
    if crp >= MAX_TOK - 8 || !sf_isp(crp + 1, P_SEMI) {
        return 0;
    }
    let st = crp + 2;
    if sf_tk(st) != TK_IDENT || sf_ts(st) != S_STORE64 || !sf_isp(st + 1, P_LP) {
        return 0;
    }
    if c2_addr_shape(st + 2) == 0 || c2_ab != b1 || c2_ao != off {
        return 0;
    }
    let srp = sf_match(st + 1);
    let a1 = rg_gargn(st + 1, 1);
    return srp < MAX_TOK - 1 && sf_isp(srp + 1, P_SEMI) && a1 != SF_NONE && rg_gae == a1 + 1 && sf_tk(a1) == TK_NUM && sf_tv(a1) == 0;
}

// Check that pointer arg at pa carries scale * (length arg at la) bytes,
// reusing region.tl's span, sub-span, fit-span, div-tail, scaled and quotient rules.
fn c2_span_pair(pa: u64, la: u64, scale: u64) -> u64 {
    if scale == 1 {
        return rg_span_ok(pa, la, 0) || rg_subspan_ok(pa, la) || rg_fitspan_ok(pa, la) || rg_dvtail_ok(pa, la) || rg_quot_span(pa, la, 1);
    }
    return rg_span_scaled(pa, la, scale) || rg_quot_span(pa, la, scale);
}

// Whether call2(f, a, b) at argument stack base meets a verified @call2
// contract in a @jit function.
fn sf_call2_ok(base: u64, na: u64) -> u64 {
    if c2_nc == 0 || na != 3 || base >= SF_ARGS - 3 {
        return 0;
    }
    if sf_cur >= MAX_FN {
        return 0;
    }
    let me = fl_sym[sf_cur];
    if me >= SYM_CAP || ic_jit[me] == 0 {
        return 0;
    }
    let ft = rg_at[base];
    if ft >= MAX_TOK - 1 || sf_tk(ft) != TK_IDENT || !sf_isp(ft + 1, P_COMMA) {
        return 0;
    }
    let g = sf_ts(ft);
    let cid = c2_id[g];
    if rg_local(g) || cid == 0 || c2_gok[g] == 0 {
        return 0;
    }
    // Target must be proven nonzero.
    if sf_asl[base] == 0 {
        return 0;
    }
    let id = cid - 1;
    if id >= C2_MAX {
        return 0;
    }
    // Arg 1 span.
    let ka = c2_a[id];
    if ka != 0 && rg_span_ok(base + 1, SF_NONE, ka) == 0 {
        return 0;
    }
    let bk = c2_bk[id];
    let np = c2_np[id];
    let b1 = 0;
    let off1 = 0;
    if bk >= 2 || np != 0 {
        if c2_addr_shape(rg_at[base + 1]) == 0 {
            return 0;
        }
        b1 = c2_ab;
        off1 = c2_ao;
    }
    let tmp = base + 3;
    let alt = 0;
    // Arg 2 span.
    if bk == 1 {
        if rg_span_ok(base + 2, SF_NONE, c2_bv[id]) == 0 {
            return 0;
        }
    } else if bk == 2 {
        let bv = c2_bv[id];
        if off1 > SF_ADDR_TOP || bv > SF_ADDR_TOP {
            return 0;
        }
        let si = c2_m_find(b1, off1 + bv);
        if si >= C2_MC {
            return 0;
        }
        c2_load_tmp(tmp, si);
        if c2_span_pair(base + 2, tmp, c2_bs[id]) == 0 {
            return 0;
        }
    } else if bk == 3 {
        let moff = c2_bmoff[id];
        let bv = c2_bv[id];
        if off1 > SF_ADDR_TOP || moff > SF_ADDR_TOP || bv > SF_ADDR_TOP {
            return 0;
        }
        let mi = c2_m_find(b1, off1 + moff);
        if mi < C2_MC {
            if c2_mlo[mi] >= 1 {
                if sf_ash[base + 2] != 0 || c2_mode_clear_next(ft, b1, off1 + moff) == 0 {
                    return 0;
                }
                alt = 1;
            } else if c2_mhi[mi] != 0 {
                return 0;
            }
        }
        if alt == 0 {
            let si = c2_m_find(b1, off1 + bv);
            if si >= C2_MC {
                return 0;
            }
            c2_load_tmp(tmp, si);
            if c2_span_pair(base + 2, tmp, 1) == 0 {
                return 0;
            }
        }
    }
    // Indirect pointer clauses stored inside arg 1.
    let got_p1 = 0;
    let j = 0;
    while j < np && j < C2_MP fuel C2_MP {
        let slot = id * C2_MP + j;
        if slot >= C2_MPS {
            return 0;
        }
        let poff = c2_poff[slot];
        if off1 > SF_ADDR_TOP || poff > SF_ADDR_TOP {
            return 0;
        }
        let si = c2_m_find(b1, off1 + poff);
        if si >= C2_MC {
            return 0;
        }
        c2_load_tmp(tmp, si);
        if alt != 0 && poff == c2_bpoff[id] {
            if rg_span_ok(tmp, SF_NONE, c2_bp1[id]) == 0 {
                return 0;
            }
            got_p1 = 1;
        } else if c2_pk[slot] == 1 {
            if rg_span_ok(tmp, SF_NONE, c2_pv[slot]) == 0 {
                return 0;
            }
        } else {
            if c2_span_pair(tmp, base + 2, c2_pv[slot]) == 0 {
                return 0;
            }
        }
        j = j + 1;
    }
    if alt != 0 && got_p1 == 0 {
        let bpoff = c2_bpoff[id];
        if off1 > SF_ADDR_TOP || bpoff > SF_ADDR_TOP {
            return 0;
        }
        let si = c2_m_find(b1, off1 + bpoff);
        if si >= C2_MC {
            return 0;
        }
        c2_load_tmp(tmp, si);
        if rg_span_ok(tmp, SF_NONE, c2_bp1[id]) == 0 {
            return 0;
        }
    }
    return 1;
}
