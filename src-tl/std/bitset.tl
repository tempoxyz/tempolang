// std::bitset: a fixed set of 64 * n bits in a block of n words the caller
// owns (bit i is bit i % 64 of word i / 64).
//
// Contract:
//   - std_bitset_set(b, n, i)        bit i = 1
//   - std_bitset_clear(b, n, i)      bit i = 0
//   - std_bitset_test(b, n, i)       bit i (0 or 1)
//   - std_bitset_count(b, n)         the number of 1 bits
//   - std_bitset_zero(b, n)          every bit 0
// set, clear and test halt with STD_BITSET_BAD unless i < 64 * n.
// Proven by tlc check0: every function @total, @span(b, n * 8): each word
// access is proven inside the block; count and zero loop at most
// STD_BITSET_MAX words (@pre).

const STD_BITSET_BAD = 73;
const STD_BITSET_MAX = 2147483648;

@total @span(b, n * 8) fn std_bitset_set(b: u64, n: u64, i: u64) -> u64 {
    let w = i >> 6;
    if w >= n {
        rt_fatal(STD_BITSET_BAD);
        return 0;
    }
    store64(b + 8 * w, load64(b + 8 * w) | (1 << (i & 63)));
    return 0;
}

@total @span(b, n * 8) fn std_bitset_clear(b: u64, n: u64, i: u64) -> u64 {
    let w = i >> 6;
    if w >= n {
        rt_fatal(STD_BITSET_BAD);
        return 0;
    }
    store64(b + 8 * w, load64(b + 8 * w) & not(1 << (i & 63)));
    return 0;
}

@total @span(b, n * 8) fn std_bitset_test(b: u64, n: u64, i: u64) -> u64 {
    let w = i >> 6;
    if w >= n {
        rt_fatal(STD_BITSET_BAD);
        return 0;
    }
    return (load64(b + 8 * w) >> (i & 63)) & 1;
}

@total @span(b, n * 8) @pre(n <= STD_BITSET_MAX) fn std_bitset_count(b: u64, n: u64) -> u64 {
    let s = 0;
    let i = 0;
    while i < n fuel STD_BITSET_MAX {
        let x = load64(b + 8 * i);
        x = wsub(x, (x >> 1) & 0x5555555555555555);
        x = (x & 0x3333333333333333) + ((x >> 2) & 0x3333333333333333);
        x = (x + (x >> 4)) & 0x0f0f0f0f0f0f0f0f;
        s = wadd(s, wmul(x, 0x0101010101010101) >> 56);
        i = i + 1;
    }
    return s;
}

@total @span(b, n * 8) @pre(n <= STD_BITSET_MAX) fn std_bitset_zero(b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel STD_BITSET_MAX {
        store64(b + 8 * i, 0);
        i = i + 1;
    }
    return 0;
}
@halts("std::bitset: a bit index past the set stops the program with STD_BITSET_BAD (rt_fatal), never a wrong answer");
