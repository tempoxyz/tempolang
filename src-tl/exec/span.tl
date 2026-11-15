// span.tl: mem.tl's bounds-checked arena accessors (src-tl/lib/mem.tl) for
// exec files that are also in the pure SPF core (alist.tl, logs.tl,
// trace.tl). The same contract: a span is (base, n), each accessor is
// @trusted (its raw load or store and base + i * size are audited here), its
// @pre makes every checked caller prove the index, and a caller that breaks
// it halts. It halts through rt_fatal, which exits in src-tl/rt.tl and traps
// in src-tl/spf/rt_core.tl, where exit is not allowed.

const SPAN_BAD = 70;

@trusted("raw arena load; @pre and a halting check keep i inside the span") @span(base, n) @pre(i < n) fn span_ld64(base: u64, n: u64, i: u64) -> u64 {
    if i >= n {
        rt_fatal(SPAN_BAD);
        return 0;
    }
    return load64(base + i * 8);
}

@trusted("raw arena store; @pre and a halting check keep i inside the span") @span(base, n) @pre(i < n) fn span_st64(base: u64, n: u64, i: u64, v: u64) -> u64 {
    if i >= n {
        rt_fatal(SPAN_BAD);
        return 0;
    }
    store64(base + i * 8, v);
    return 0;
}

@trusted("raw arena load; @pre and a halting check keep i inside the span") @span(base, n) @pre(i < n) fn span_ld8(base: u64, n: u64, i: u64) -> u64 {
    if i >= n {
        rt_fatal(SPAN_BAD);
        return 0;
    }
    return load8(base + i);
}

@trusted("raw arena store; @pre and a halting check keep i inside the span") @span(base, n) @pre(i < n && v <= 255) fn span_st8(base: u64, n: u64, i: u64, v: u64) -> u64 {
    if i >= n || v > 255 {
        rt_fatal(SPAN_BAD);
        return 0;
    }
    store8(base + i, v);
    return 0;
}

@trusted("arena_alloc halts when the arena is full") @span(return, n) fn ex_alloc(n: u64) -> u64 {
    return arena_alloc(n);
}
