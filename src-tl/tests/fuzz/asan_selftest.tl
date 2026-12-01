// TL_ASAN self-test: input byte 0 picks an access. 'a': read p[n] (one past
// the input), 'b': write 8 bytes at p + n - 4 straddling the end, 'c': read
// a global one past its end through a raw pointer, 'd': arena overflow by 1
// into the redzone, 'e': far past an arena allocation (frontier), 'f': in
// bounds reads and writes of every size (must pass), 'g': vcopy past the end.
var as_g: [u8; 13];
var as_h: [u8; 64];

// The out-of-bounds accesses ('a' to 'e' and 'g') that TL_ASAN must report:
// they are wrong on purpose, so no proof can hold for them.
@trusted("ASan self-test: makes the out-of-bounds raw accesses TL_ASAN must report (wrong on purpose)") fn as_bad(c: u64, p: u64, n: u64) -> u64 {
    if c == 'a' {
        return load8(p + n);
    }
    if c == 'b' && n >= 4 {
        store64(p + n - 4, 1);
        return 0;
    }
    if c == 'c' {
        return load8(bufaddr(as_g) + 13);
    }
    if c == 'd' {
        let q = arena_alloc(24);
        store8(q + 23, 1);
        return load8(q + 24);
    }
    if c == 'e' {
        let q = arena_alloc(16);
        return load64(q + 100);
    }
    if c == 'g' {
        let q = arena_alloc(20);
        vcopy(bufaddr(as_h), q, 32);
        return 0;
    }
    return 0;
}

@span(p, n) @pre(n <= 1048576) fn fz_one(p: u64, n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    let c = load8(p);
    if c == 'f' {
        let q = arena_alloc(21);
        store64(q, 1);
        store32(q + 8, 2);
        store8(q + 20, 3);
        let g = bufaddr(as_g);
        let s = wadd(wadd(load64(q), load32(q + 8)), wadd(load8(q + 20), load8(g + 12)));
        vcopy(bufaddr(as_h), q, 16);
        return s;
    }
    return as_bad(c, p, n);
}
