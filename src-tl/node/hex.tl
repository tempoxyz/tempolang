// Hex helpers for node drivers (input lines of hex, output of hashes).

@total fn hex_val(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    if c >= 'A' && c <= 'F' {
        return c - 'A' + 10;
    }
    return 255;
}

// Big-endian u64 of n <= 8 bytes at p.
@total @span(p, n) @pre(n <= 8) fn np_be(p: u64, n: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < n fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

// Copies n bytes from s to d, front to back: a word at a time unless d
// is less than 8 bytes past s (a forward copy that repeats the pattern).
// A constant n of 32, 64, 20 or 16 (an inlined call's argument) with d
// before s, or at least n bytes past it (wsub(d, s) >= n: one compare),
// folds to vcopy (its chunks all read before any is written: the same
// bytes as front to back when the copy never reads a byte it wrote); 8 to
// one word. Any other d (s itself, or 1 to n - 1 bytes past it) takes
// hd_copy_n's loop.
@total @span(d, n, s, n) @pre(n <= 16777216) fn hd_copy(d: u64, s: u64, n: u64) -> u64 {
    if n == 32 && wsub(d, s) >= 32 {
        vcopy(d, s, 32);
        return 0;
    }
    if n == 64 && wsub(d, s) >= 64 {
        vcopy(d, s, 64);
        return 0;
    }
    if n == 20 && wsub(d, s) >= 20 {
        vcopy(d, s, 20);
        return 0;
    }
    if n == 16 && wsub(d, s) >= 16 {
        vcopy(d, s, 16);
        return 0;
    }
    if n == 8 && (d <= s || d - s >= 8) {
        store64(d, load64(s));
        return 0;
    }
    return hd_copy_n(d, s, n);
}

// d[0..32] = s[0..32] a word at a time, front to back; vcopy (the same
// bytes) when d is before s or 32 bytes or more past it.
@total @span(d, 32, s, 32) fn hd_cp32(d: u64, s: u64) -> u64 {
    if wsub(d, s) >= 32 {
        vcopy(d, s, 32);
        return 0;
    }
    store64(d, load64(s));
    store64(d + 8, load64(s + 8));
    store64(d + 16, load64(s + 16));
    store64(d + 24, load64(s + 24));
    return 0;
}

// hd_copy for any n: 32 bytes a step (vcopy) when d is before s or 32
// bytes or more past it, then words, then bytes. A step reads only bytes
// no step wrote or an earlier step wrote, so every form gives the bytes
// of a front-to-back copy.
@total @span(d, n, s, n) @pre(n <= 16777216) fn hd_copy_n(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    if wsub(d, s) >= 32 {
        while i < n && n - i >= 32 fuel 524288 {
            vcopy(d + i, s + i, 32);
            i = i + 32;
        }
    }
    if d <= s || d - s >= 8 {
        while i < n && n - i >= 8 fuel 2097152 {
            store64(d + i, load64(s + i));
            i = i + 8;
        }
    }
    while i < n fuel 16777216 {
        store8(d + i, load8(s + i));
        i = i + 1;
    }
    return 0;
}

// Decodes hex digits at src (n digits, even) into dst (dn bytes); returns
// bytes or 0xffffffff on a bad digit or when n / 2 bytes do not fit.
@span(src, n, dst, dn) fn hex_decode(src: u64, n: u64, dst: u64, dn: u64) -> u64 {
    if n % 2 != 0 || n / 2 > dn || n > 268435456 {
        return 4294967295;
    }
    let i = 0;
    let j = 0;
    while i + 1 < n && j < dn && i < 268435456 fuel 268435456 {
        let h = hex_val(load8(src + i));
        let l = hex_val(load8(src + i + 1));
        if h > 15 || l > 15 {
            return 4294967295;
        }
        store8(dst + j, h * 16 + l);
        i = i + 2;
        j = j + 1;
    }
    return n / 2;
}

// The lowercase hex digit of d (the node's one nibble encoder).
@total @pre(d <= 15) fn hex_nib(d: u64) -> u64 {
    if d < 10 {
        return '0' + d;
    }
    return 'a' + d - 10;
}

@total fn put_hex_byte(b: u64) -> u64 {
    put(hex_nib((b >> 4) & 15));
    put(hex_nib(b & 15));
    return 0;
}

@span(a, n) @pre(n <= 268435456) fn put_hex(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 268435456 {
        put_hex_byte(load8(a + i));
        i = i + 1;
    }
    return 0;
}


// The node's one allocation primitive for checked code: a buffer from the
// arena (nd_alloc, zeroed, 8-aligned) or its own mapping (nd_mmap). Both
// runtime intrinsics halt when they cannot allocate, so a caller never sees a
// failed allocation; @total callers (first-use and @once initializers) call
// these instead of the intrinsics.
@trusted("arena_alloc halts when the arena is full") @span(return, n) fn nd_alloc(n: u64) -> u64 {
    return arena_alloc(n);
}

@trusted("mmap halts when the mapping fails, and maps at least n bytes") @span(return, n) fn nd_mmap(n: u64) -> u64 {
    return mmap(n);
}

// A shared anonymous mapping, made before a fork so the children share it
// (node/rpc_memo.tl's partitions).
@trusted("mmap(2) of n read-write MAP_SHARED, MAP_ANONYMOUS and MAP_NORESERVE bytes; halts when the mapping fails, else maps at least n bytes") @span(return, n) fn nd_mmap_shared(n: u64) -> u64 {
    let m = syscall6(9, 0, n, 3, 16417, 18446744073709551615, 0);
    if m > 18446744073709547520 { rt_fatal(97); return 0; }
    return m;
}

// The process ids forked workers compare to find their parent gone.
@total fn nd_getpid() -> u64 { return syscall6(39, 0, 0, 0, 0, 0, 0); }
@trusted("getppid(2): no memory argument") fn nd_getppid() -> u64 { return syscall6(110, 0, 0, 0, 0, 0, 0); }

// Process control for the forked workers (node/vpx.tl, node/spv.tl,
// node/fpx.tl, exec/par_ahead.tl, node/val_glue.tl): one copy each.
@trusted("mmap(2) of n read-write MAP_SHARED, MAP_ANONYMOUS and MAP_NORESERVE bytes; 0 when the mapping fails") fn nd_shm(n: u64) -> u64 {
    let m = syscall6(9, 0, n, 3, 16417, 18446744073709551615, 0);
    if m > 18446744073709547520 {
        return 0;
    }
    return m;
}
@total fn nd_fork() -> u64 { return syscall6(57, 0, 0, 0, 0, 0, 0); }
@total fn nd_yield() -> u64 { return syscall6(24, 0, 0, 0, 0, 0, 0); }
@trusted("sched_getaffinity(2) of this process into the 128-byte mask m") @span(m, 128) fn nd_getaff(m: u64) -> u64 {
    return syscall6(204, 0, 128, m, 0, 0, 0);
}
@trusted("kill(2) SIGKILL to the worker pid, then wait4(2) for it, its status into the 16-byte st, again while wait4 returns -EINTR") @span(st, 16) fn nd_reap(pid: u64, st: u64) -> u64 {
    syscall6(62, pid, 9, 0, 0, 0, 0);
    while syscall6(61, pid, st, 0, 0, 0, 0) == wsub(0, 4) fuel 1048576 {
    }
    return 0;
}
