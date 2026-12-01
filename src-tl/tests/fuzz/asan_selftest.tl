// TL_ASAN self-test: input byte 0 picks an access. 'a': read p[n] (one past
// the input), 'b': write 8 bytes at p + n - 4 straddling the end, 'c': read
// a global one past its end through a raw pointer, 'd': arena overflow by 1
// into the redzone, 'e': far past an arena allocation (frontier), 'f': in
// bounds reads and writes of every size (must pass), 'g': vcopy past the end.
var as_g: [u8; 13];
var as_h: [u8; 64];
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fz_one(p: u64, n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    let c = load8(p);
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
    if c == 'f' {
        let q = arena_alloc(21);
        store64(q, 1);
        store32(q + 8, 2);
        store8(q + 20, 3);
        let s = load64(q) + load32(q + 8) + load8(q + 20) + load8(bufaddr(as_g) + 12);
        vcopy(bufaddr(as_h), q, 16);
        return s;
    }
    if c == 'g' {
        let q = arena_alloc(20);
        vcopy(bufaddr(as_h), q, 32);
        return 0;
    }
    return 0;
}
