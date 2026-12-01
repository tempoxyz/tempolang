// zalloc: a Zig-DebugAllocator-style allocator for tl0 code that frees
// (fuzz/README.md), on top of arena_alloc and TL_ASAN's shadow memory
// (src-tl/tl0c/san.tl). What Zig's std.heap.DebugAllocator checks in a
// safe build, this checks:
//   - double free, free of a pointer it never handed out, free with a
//     length other than the allocation's (Zig's "invalid free size"):
//     each prints a "==ZALLOC==" line and aborts (SIGABRT);
//   - use after free: freed memory is filled with 0xaa and, under TL_ASAN,
//     poisoned (shadow ZA_FREED), so any later load or store through a
//     stale pointer is a TLSAN report; freed memory is never handed out
//     again (an endless quarantine), so a stale pointer never aliases a
//     newer allocation;
//   - reads of memory that was never written: new memory is filled with
//     0xaa (Zig's undefined), not the arena's zeros, so code that relies
//     on zeroed memory it did not ask for misbehaves under the fuzzer;
//   - overflows: under TL_ASAN each allocation has the arena's redzone;
//   - leaks: za_leaks() reports every live allocation with its site tag
//     (the caller's number) and returns the count; a harness calls it at
//     the end of a case that should free everything and fails on > 0.
// za_poison / za_unpoison are the manual poisoning calls (ASan's
// ASAN_POISON_MEMORY_REGION) for a pool that keeps its own free list: poison
// a slot when it goes back on the list, unpoison it when handed out.
// Without TL_ASAN the shadow does not exist and they do nothing; the other
// checks still run.

const ZA_CAP = 131072;
const ZA_MASK = 131071;
const ZA_SHADOW = 17592186044416;
const ZA_FREED = 253;
const ZA_POISON = 247;
const ZA_UNDEF = 170;

var za_key: [u64; 131072];
var za_len: [u64; 131072];
var za_site: [u64; 131072];
// 0 empty, 1 live, 2 freed
var za_st: [u8; 131072];
var za_used: u64;
var za_live: u64;
var za_bytes: u64;
var za_sh: u64;
var za_init_done: u64;
var za_m_dbl: [u8; 40] = "==ZALLOC== double free at 0x";
var za_m_inv: [u8; 40] = "==ZALLOC== invalid free at 0x";
var za_m_len: [u8; 48] = "==ZALLOC== invalid free size at 0x";
var za_m_leak: [u8; 40] = "==ZALLOC== leak at 0x";
var za_m_full: [u8; 48] = "==ZALLOC== table full\n";
var za_m_site: [u8; 16] = " site ";
var za_m_size: [u8; 16] = " size ";
var za_hexb: [u8; 24];

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn za_init() -> u64 {
    if za_init_done {
        return 0;
    }
    za_init_done = 1;
    // madvise(ZA_SHADOW, 4096, MADV_NORMAL) is 0 only when the shadow is mapped
    za_sh = syscall6(28, ZA_SHADOW, 4096, 0, 0, 0, 0) == 0;
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn za_hex(v: u64) -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        let d = (v >> (60 - 4 * i)) & 15;
        if d < 10 {
            za_hexb[i] = '0' + d;
        } else {
            za_hexb[i] = 'a' + d - 10;
        }
        i = i + 1;
    }
    write(2, za_hexb, 0, 16);
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn za_abort() -> ! {
    za_hexb[0] = 10;
    write(2, za_hexb, 0, 1);
    let pid = syscall6(39, 0, 0, 0, 0, 0, 0);
    syscall6(62, pid, 6, 0, 0, 0, 0);
    exit(134);
    return 0;
}

// Set the shadow of the granules of [p, p + n) to v (p 8-aligned for a
// whole-granule poison; the tail granule gets n & 7 when v is 0).
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn za_shadow(p: u64, n: u64, v: u64) -> u64 {
    za_init();
    if za_sh == 0 || n == 0 {
        return 0;
    }
    let g = p >> 3;
    let e = (p + n) >> 3;
    while g < e fuel 1073741824 {
        store8(ZA_SHADOW + g, v);
        g = g + 1;
    }
    if ((p + n) & 7) != 0 {
        if v == 0 {
            store8(ZA_SHADOW + e, (p + n) & 7);
        } else {
            store8(ZA_SHADOW + e, v);
        }
    }
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn za_poison(p: u64, n: u64) -> u64 {
    return za_shadow(p, n, ZA_POISON);
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn za_unpoison(p: u64, n: u64) -> u64 {
    return za_shadow(p, n, 0);
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn za_slot(p: u64) -> u64 {
    let h = wmul(p >> 3, 11400714819323198485) >> 47;
    let i = 0;
    while i < ZA_CAP fuel 131072 {
        let k = (h + i) & ZA_MASK;
        if za_st[k] == 0 || za_key[k] == p {
            return k;
        }
        i = i + 1;
    }
    write(2, za_m_full, 0, 22);
    za_abort();
    return 0;
}

// n bytes (filled with 0xaa), tagged with the caller's site number.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn za_alloc(n: u64, site: u64) -> u64 {
    za_init();
    if za_used >= ZA_CAP - ZA_CAP / 4 {
        write(2, za_m_full, 0, 22);
        za_abort();
    }
    let p = arena_alloc(n);
    let i = 0;
    while i < n fuel 1073741824 {
        store8(p + i, ZA_UNDEF);
        i = i + 1;
    }
    let k = za_slot(p);
    za_key[k] = p;
    za_len[k] = n;
    za_site[k] = site;
    za_st[k] = 1;
    za_used = za_used + 1;
    za_live = za_live + 1;
    za_bytes = za_bytes + n;
    return p;
}

// Free p, which za_alloc gave with exactly n bytes.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn za_free(p: u64, n: u64) -> u64 {
    za_init();
    let k = za_slot(p);
    if za_st[k] == 0 {
        write(2, za_m_inv, 0, 29);
        za_hex(p);
        za_abort();
    }
    if za_st[k] == 2 {
        write(2, za_m_dbl, 0, 28);
        za_hex(p);
        write(2, za_m_site, 0, 6);
        za_hex(za_site[k]);
        za_abort();
    }
    if za_len[k] != n {
        write(2, za_m_len, 0, 34);
        za_hex(p);
        write(2, za_m_size, 0, 6);
        za_hex(n);
        za_abort();
    }
    let i = 0;
    while i < n fuel 1073741824 {
        store8(p + i, ZA_UNDEF);
        i = i + 1;
    }
    za_shadow(p, n, ZA_FREED);
    za_st[k] = 2;
    za_live = za_live - 1;
    za_bytes = za_bytes - n;
    return 0;
}

// Report every live allocation; the count.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn za_leaks() -> u64 {
    let k = 0;
    let c = 0;
    while k < ZA_CAP fuel 131072 {
        if za_st[k] == 1 {
            c = c + 1;
            if c <= 16 {
                write(2, za_m_leak, 0, 21);
                za_hex(za_key[k]);
                write(2, za_m_size, 0, 6);
                za_hex(za_len[k]);
                write(2, za_m_site, 0, 6);
                za_hex(za_site[k]);
                za_hexb[0] = 10;
                write(2, za_hexb, 0, 1);
            }
        }
        k = k + 1;
    }
    return c;
}

// Forget every allocation (between test cases in persistent mode); freed
// memory stays poisoned.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn za_reset() -> u64 {
    let k = 0;
    while k < ZA_CAP fuel 131072 {
        za_st[k] = 0;
        za_key[k] = 0;
        k = k + 1;
    }
    za_used = 0;
    za_live = 0;
    za_bytes = 0;
    return 0;
}
