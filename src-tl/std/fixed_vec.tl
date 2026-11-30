// std::fixed_vec: a vector of u64 values with a fixed capacity, in a block
// of n words the caller owns (an arena block or a global array): word 0
// holds the length, words 1..n-1 the values, so the capacity is n - 1.
//
// Contract:
//   - std_fixed_vec_init(v, n)       empty
//   - std_fixed_vec_len(v, n)        the length, at most n - 1
//   - std_fixed_vec_push(v, n, x)    @must: appends x and returns 1, or returns 0
//                                    and changes nothing when full (the full
//                                    policy is the caller's: the result has to
//                                    be read, error 64 otherwise)
//   - std_fixed_vec_get(v, n, i)     the i-th value; halts unless i < length
//   - std_fixed_vec_set(v, n, i, x)  the i-th value = x; halts unless i < length
//   - std_fixed_vec_pop(v, n)        removes and returns the last value; halts
//                                    when empty
//   - std_fixed_vec_clear(v, n)      length 0
// A length word that is not at most n - 1 (the block written by something
// else) halts with STD_FV_BAD rather than reaching past the block.
// Proven by tlc check0: every function @total, @span(v, n * 8): every word
// access is proven inside the block, and every caller proves the block.
// A vector whose capacity is part of the program's type is a global array
// with an @capacity(N, full) fill counter (docs/STD.md): tl0c then proves
// every insert's room check itself (73, 74).

const STD_FV_BAD = 71;

@total @span(v, n * 8) @pre(n >= 1) fn std_fixed_vec_init(v: u64, n: u64) -> u64 {
    if n == 0 {
        rt_fatal(STD_FV_BAD);
        return 0;
    }
    store64(v, 0);
    return 0;
}

@total @span(v, n * 8) @pre(n >= 1) fn std_fixed_vec_len(v: u64, n: u64) -> u64 {
    if n == 0 {
        rt_fatal(STD_FV_BAD);
        return 0;
    }
    let l = load64(v);
    if l >= n {
        rt_fatal(STD_FV_BAD);
        return 0;
    }
    return l;
}

@must @total @span(v, n * 8) @pre(n >= 1) fn std_fixed_vec_push(v: u64, n: u64, x: u64) -> u64 {
    let l = std_fixed_vec_len(v, n);
    let k = l + 1;
    if k >= n {
        return 0;
    }
    store64(v + 8 * k, x);
    store64(v, k);
    return 1;
}

@total @span(v, n * 8) @pre(n >= 1) fn std_fixed_vec_get(v: u64, n: u64, i: u64) -> u64 {
    let l = std_fixed_vec_len(v, n);
    if i >= l {
        rt_fatal(STD_FV_BAD);
        return 0;
    }
    let k = i + 1;
    if k >= n {
        rt_fatal(STD_FV_BAD);
        return 0;
    }
    return load64(v + 8 * k);
}

@total @span(v, n * 8) @pre(n >= 1) fn std_fixed_vec_set(v: u64, n: u64, i: u64, x: u64) -> u64 {
    let l = std_fixed_vec_len(v, n);
    if i >= l {
        rt_fatal(STD_FV_BAD);
        return 0;
    }
    let k = i + 1;
    if k >= n {
        rt_fatal(STD_FV_BAD);
        return 0;
    }
    store64(v + 8 * k, x);
    return 0;
}

@total @span(v, n * 8) @pre(n >= 1) fn std_fixed_vec_pop(v: u64, n: u64) -> u64 {
    let l = std_fixed_vec_len(v, n);
    if l == 0 || l >= n {
        rt_fatal(STD_FV_BAD);
        return 0;
    }
    let x = load64(v + 8 * l);
    store64(v, l - 1);
    return x;
}

@total @span(v, n * 8) @pre(n >= 1) fn std_fixed_vec_clear(v: u64, n: u64) -> u64 {
    return std_fixed_vec_init(v, n);
}
@halts("std::fixed_vec: an index past the length or a bad header stops the program with STD_FV_BAD (rt_fatal), never a wrong answer");
