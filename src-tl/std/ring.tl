// std::ring: a bounded FIFO queue of u64 values in a block of n words the
// caller owns: word 0 the index of the oldest value, word 1 the count,
// words 2..n-1 the slots, so the capacity is n - 2. Full is never silent:
// the caller picks the policy by the function it calls.
//
// Contract:
//   - std_ring_init(r, n)            empty
//   - std_ring_len(r, n)             the count, at most n - 2
//   - std_ring_push(r, n, x)         policy reject, @must: appends x and returns
//                                    1, or returns 0 and changes nothing when full
//   - std_ring_push_evict(r, n, x)   policy evict: appends x, dropping the oldest
//                                    value first when full; returns 1 when it
//                                    dropped one, else 0
//   - std_ring_pop(r, n)             removes and returns the oldest; halts when
//                                    empty
//   - std_ring_peek(r, n, i)         the i-th oldest (0 the oldest); halts unless
//                                    i < count
// A header that is not (oldest < n - 2, count <= n - 2) halts with
// STD_RING_BAD rather than reaching past the block.
// Proven by tlc check0: every function @total, @span(r, n * 8): each slot
// access is proven inside the block, and each caller proves the block.

const STD_RING_BAD = 72;

@total @span(r, n * 8) @pre(n >= 3) fn std_ring_init(r: u64, n: u64) -> u64 {
    if n < 3 {
        rt_fatal(STD_RING_BAD);
        return 0;
    }
    store64(r, 0);
    store64(r + 8, 0);
    return 0;
}

// The slot word of the i-th oldest value (i <= count), checked.
@total @span(r, n * 8) @pre(n >= 3) fn std_ring_slot(r: u64, n: u64, i: u64) -> u64 {
    if n < 3 {
        rt_fatal(STD_RING_BAD);
        return 0;
    }
    let cap = n - 2;
    let h = load64(r);
    let c = load64(r + 8);
    if h >= cap || c > cap || i > c {
        rt_fatal(STD_RING_BAD);
        return 0;
    }
    let j = h + i;
    if j >= cap {
        j = j - cap;
    }
    if j >= cap {
        rt_fatal(STD_RING_BAD);
        return 0;
    }
    return j + 2;
}

@total @span(r, n * 8) @pre(n >= 3) fn std_ring_len(r: u64, n: u64) -> u64 {
    if n < 3 {
        rt_fatal(STD_RING_BAD);
        return 0;
    }
    let c = load64(r + 8);
    if c > n - 2 {
        rt_fatal(STD_RING_BAD);
        return 0;
    }
    return c;
}

@must @total @span(r, n * 8) @pre(n >= 3) fn std_ring_push(r: u64, n: u64, x: u64) -> u64 {
    let c = std_ring_len(r, n);
    if c >= n - 2 {
        return 0;
    }
    let k = std_ring_slot(r, n, c);
    if k >= n {
        rt_fatal(STD_RING_BAD);
        return 0;
    }
    store64(r + 8 * k, x);
    store64(r + 8, c + 1);
    return 1;
}

@total @span(r, n * 8) @pre(n >= 3) fn std_ring_pop(r: u64, n: u64) -> u64 {
    let c = std_ring_len(r, n);
    if c == 0 {
        rt_fatal(STD_RING_BAD);
        return 0;
    }
    let k = std_ring_slot(r, n, 0);
    if k >= n || k < 2 {
        rt_fatal(STD_RING_BAD);
        return 0;
    }
    let x = load64(r + 8 * k);
    let h = k - 1;
    if h >= n - 2 {
        h = 0;
    }
    store64(r, h);
    store64(r + 8, c - 1);
    return x;
}

@total @span(r, n * 8) @pre(n >= 3) fn std_ring_push_evict(r: u64, n: u64, x: u64) -> u64 {
    let ev = 0;
    if std_ring_len(r, n) >= n - 2 {
        std_ring_pop(r, n);
        ev = 1;
    }
    if std_ring_push(r, n, x) == 0 {
        rt_fatal(STD_RING_BAD);
    }
    return ev;
}

@total @span(r, n * 8) @pre(n >= 3) fn std_ring_peek(r: u64, n: u64, i: u64) -> u64 {
    if i >= std_ring_len(r, n) {
        rt_fatal(STD_RING_BAD);
        return 0;
    }
    let k = std_ring_slot(r, n, i);
    if k >= n {
        rt_fatal(STD_RING_BAD);
        return 0;
    }
    return load64(r + 8 * k);
}
@halts("std::ring: a bad header or a pop of an empty ring stops the program with STD_RING_BAD (rt_fatal), never a wrong answer");
