// std::sort: in-place sorting and search of u64 arrays (a, n): n words at a.
//
// Contract:
//   - std_sort_u64(a, n)             sorts a[0..n) ascending (heapsort: n log n
//                                    compares, no allocation, not stable)
//   - std_sort_is_sorted(a, n)       1 when a[0..n) is ascending
//   - std_sort_find(a, n, x)         on a sorted a: the first i with a[i] >= x,
//                                    else n
// Proven by tlc check0: every function @total, @span(a, n * 8): each word
// access is proven inside the array; @pre(n <= STD_SORT_MAX) bounds the
// loops, and each sift and search runs at most 64 steps (the array halves).
// That the result is sorted and a permutation is tests/std/t_sort.tl's.

const STD_SORT_MAX = 4294967296;

// Sift a[root] down the heap a[0..end).
@total @span(a, n * 8) fn std_sort_sift(a: u64, n: u64, root: u64, end: u64) -> u64 {
    let r = root;
    let it = 0;
    while it < 64 fuel 64 {
        it = it + 1;
        if r >= end || r >= n || r >= STD_SORT_MAX {
            return 0;
        }
        let c = 2 * r + 1;
        if c >= end || c >= n {
            return 0;
        }
        let c2 = c + 1;
        if c2 < end && c2 < n {
            if load64(a + 8 * c) < load64(a + 8 * c2) {
                c = c2;
            }
        }
        if c >= n {
            return 0;
        }
        let x = load64(a + 8 * r);
        let y = load64(a + 8 * c);
        if x >= y {
            return 0;
        }
        store64(a + 8 * r, y);
        store64(a + 8 * c, x);
        r = c;
    }
    return 0;
}

@total @span(a, n * 8) @pre(n <= STD_SORT_MAX) fn std_sort_u64(a: u64, n: u64) -> u64 {
    if n < 2 || n > STD_SORT_MAX {
        return 0;
    }
    let i = n / 2;
    while i > 0 fuel STD_SORT_MAX {
        i = i - 1;
        std_sort_sift(a, n, i, n);
    }
    let e = n - 1;
    while e > 0 fuel STD_SORT_MAX {
        if e >= n {
            return 0;
        }
        let x = load64(a);
        store64(a, load64(a + 8 * e));
        store64(a + 8 * e, x);
        std_sort_sift(a, n, 0, e);
        e = e - 1;
    }
    return 0;
}

@total @span(a, n * 8) @pre(n <= STD_SORT_MAX) fn std_sort_is_sorted(a: u64, n: u64) -> u64 {
    if n == 0 {
        return 1;
    }
    let p = load64(a);
    let i = 1;
    while i < n fuel STD_SORT_MAX {
        let x = load64(a + 8 * i);
        if p > x {
            return 0;
        }
        p = x;
        i = i + 1;
    }
    return 1;
}

@total @span(a, n * 8) @pre(n <= STD_SORT_MAX) fn std_sort_find(a: u64, n: u64, x: u64) -> u64 {
    let lo = 0;
    let hi = n;
    let it = 0;
    while lo < hi && it < 64 fuel 64 {
        it = it + 1;
        let m = lo + (hi - lo) / 2;
        if m >= n {
            return n;
        }
        if load64(a + 8 * m) < x {
            lo = m + 1;
        } else {
            hi = m;
        }
    }
    return lo;
}
