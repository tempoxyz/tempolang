// std::span: bounded slices. A span is (b, n): n bytes mapped at b. The
// element accessors are std::mem's (src-tl/lib/mem.tl: mem_ld8, mem_st8,
// mem_ld64, mem_st64 under @span and @pre, and mem_sl, the sub-slice whose
// result carries its length: the audited leaves); this module adds the slice
// operations on top of them, all checked.
//
// Contract:
//   - std_span_split_at(b, n, k)     b + k: (b, k) and (b + k, n - k) are the two
//                                    halves; halts with STD_SPAN_BAD unless
//                                    k <= n. A checked caller that indexes the
//                                    right half takes mem_sl(b, n, k, n - k)
//                                    (std::mem), whose result is a span of
//                                    n - k bytes (a returned span is a trusted
//                                    leaf's contract, never a checked one's).
//   - std_span_fill(b, n, v)         b[0..n) = v & 255
//   - std_span_copy(d, dn, s, sn)    d[0..m) = s[0..m), m = min(dn, sn); returns m
//                                    (d and s do not overlap, or d <= s)
//   - std_span_eq(a, an, b, bn)      1 when an == bn and the bytes are equal
//   - std_span_find8(b, n, c)        the first i with b[i] == c, else n
// Proven by tlc check0: every function @total with @span on each slice, so
// each byte access is proven inside it and each caller proves its slice is
// mapped; the loops are bounded by @pre(n <= STD_SPAN_MAX) (16 GiB).

const STD_SPAN_BAD = 70;
const STD_SPAN_MAX = 17179869184;

@total @span(b, n) @pre(k <= n) fn std_span_split_at(b: u64, n: u64, k: u64) -> u64 {
    if k > n {
        rt_fatal(STD_SPAN_BAD);
        return b;
    }
    return b + k;
}

@total @span(b, n) @pre(n <= STD_SPAN_MAX) fn std_span_fill(b: u64, n: u64, v: u64) -> u64 {
    let i = 0;
    while i < n fuel STD_SPAN_MAX {
        store8(b + i, v & 255);
        i = i + 1;
    }
    return 0;
}

@total @span(d, dn, s, sn) @pre(dn <= STD_SPAN_MAX) fn std_span_copy(d: u64, dn: u64, s: u64, sn: u64) -> u64 {
    let i = 0;
    while i < dn && i < sn fuel STD_SPAN_MAX {
        store8(d + i, load8(s + i));
        i = i + 1;
    }
    return i;
}

@total @span(a, an, b, bn) @pre(an <= STD_SPAN_MAX) fn std_span_eq(a: u64, an: u64, b: u64, bn: u64) -> u64 {
    if an != bn {
        return 0;
    }
    let i = 0;
    while i < an && i < bn fuel STD_SPAN_MAX {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

@total @span(b, n) @pre(n <= STD_SPAN_MAX) fn std_span_find8(b: u64, n: u64, c: u64) -> u64 {
    let i = 0;
    while i < n fuel STD_SPAN_MAX {
        if load8(b + i) == c {
            return i;
        }
        i = i + 1;
    }
    return n;
}
@halts("std::span: a span past its bounds stops the program with STD_SPAN_BAD (rt_fatal), never a wrong answer");
