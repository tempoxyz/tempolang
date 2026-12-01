// zalloc self-test: byte 0 picks: 'u' use after free, 'd' double free,
// 'i' invalid free, 's' wrong free size, 'l' leak (za_leaks > 0 fails),
// 'p' a manually poisoned pool slot read, 'k' everything freed (passes).
@span(p, n) @pre(n <= 1048576) fn fz_one(p: u64, n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    let c = load8(p);
    let a = za_alloc(40, 1);
    let b = za_alloc(13, 2);
    store64(a, 7);
    if c == 'u' {
        za_free(a, 40);
        return load64(a);
    }
    if c == 'd' {
        za_free(b, 13);
        za_free(b, 13);
    }
    if c == 'i' {
        // memory zalloc never handed out
        let o = arena_alloc(32);
        za_free(o, 32);
    }
    if c == 's' {
        za_free(a, 39);
    }
    if c == 'p' {
        za_poison(a, 40);
        return load8(a + 3);
    }
    if c == 'l' {
        za_free(a, 40);
        if za_leaks() != 0 {
            fz_fail(9);
        }
    }
    if c == 'k' {
        za_free(a, 40);
        za_free(b, 13);
        if za_leaks() != 0 {
            fz_fail(9);
        }
    }
    return 0;
}
