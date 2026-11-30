// Scaled @pre conjuncts (tl0c/ensures.tl es_sc_*), each proven at its
// call: by the arguments' intervals (main's constants, (7 + 1) * 32 <=
// 256, computed without wrapping), by the caller's own @pre fact of a
// scale at least as large (f's (m + 1) * 32 for cells16's * 16, and the
// mirrored "tb >= (m + 1) * 32"), by a halting check's fact (g), and by
// "n * 16 <= nb" for "n * 8 <= nb" (h). In f, c = w & m and o = c * 32
// give o < tb (inside's @pre). Runs: exit 42.
@pre(o < tb) fn inside(o: u64, tb: u64) -> u64 {
    return 1;
}

@pre(m < 4294967296 && (m + 1) * 16 <= tb) fn cells16(m: u64, tb: u64) -> u64 {
    return 2;
}

@pre(m < 4294967296 && tb >= (m + 1) * 32) fn cells32(m: u64, tb: u64) -> u64 {
    return 3;
}

@pre(n * 8 <= nb) fn words(n: u64, nb: u64) -> u64 {
    return 4;
}

@pre(m < 4294967296 && (m + 1) * 32 <= tb) fn f(m: u64, tb: u64, w: u64) -> u64 {
    let c = w & m;
    let o = c * 32;
    return inside(o, tb) + cells16(m, tb) + cells32(m, tb);
}

@pre(m < 4294967296) fn g(m: u64, tb: u64) -> u64 {
    if (m + 1) * 32 > tb {
        return 0;
    }
    return cells32(m, tb);
}

@pre(n < 4294967296 && n * 16 <= nb) fn h(n: u64, nb: u64) -> u64 {
    return words(n, nb);
}

@trusted("an unchecked caller") fn main() -> u64 {
    let a = f(argc() * 7, argc() * 256, argc());
    let b = cells32(7, 256) + g(argc() * 7, argc() * 256);
    return a + b + h(argc() * 4, argc() * 64) + 26;
}
