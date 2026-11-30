// std::table: an open-addressed map from u64 keys to u64 values with a
// fixed capacity, in a block of n slots (2 * n words: key, value) the caller
// owns; n is a power of two. Key 0 marks an empty slot, so keys are nonzero.
// There is no delete (open addressing would need tombstones): a table is
// filled, read and zeroed as a whole.
//
// Contract:
//   - std_table_zero(t, n)           empty
//   - std_table_put(t, n, k, v)      @must: k's value = v (inserted or replaced),
//                                    returning 1; returns 0 and changes nothing
//                                    when k is new and the table is full
//   - std_table_get(t, n, k, dflt)   k's value, or dflt when k is absent
//   - std_table_has(t, n, k)         1 when k is present
//   - std_table_len(t, n)            the number of keys
// n not a power of two, or k == 0, halts with STD_TABLE_BAD. The hash
// (std_table_hash) is a fixed mix of the key; a keyed hash replaces it when
// the program's tables need one against chosen keys.
// Proven by tlc check0: every function @total, @span(t, n * 16): each
// key and value access is proven inside the block; @pre(n <= STD_TABLE_MAX)
// bounds every probe and scan at n steps.

const STD_TABLE_BAD = 74;
const STD_TABLE_MAX = 1073741824;

@total fn std_table_hash(k: u64) -> u64 {
    let h = wmul(k ^ (k >> 32), 0x9e3779b97f4a7c15);
    return h ^ (h >> 29);
}

// The slot holding k, or the empty slot where k goes, or n when k is absent
// and the table is full.
@total @span(t, n * 16) @pre(n <= STD_TABLE_MAX) fn std_table_find(t: u64, n: u64, k: u64) -> u64 {
    if k == 0 || n == 0 || n > STD_TABLE_MAX || (n & (n - 1)) != 0 {
        rt_fatal(STD_TABLE_BAD);
        return n;
    }
    let s = std_table_hash(k) & (n - 1);
    let i = 0;
    while i < n fuel STD_TABLE_MAX {
        if s >= n {
            return n;
        }
        let q = load64(t + 16 * s);
        if q == k || q == 0 {
            return s;
        }
        s = (s + 1) & (n - 1);
        i = i + 1;
    }
    return n;
}

@total @span(t, n * 16) @pre(n <= STD_TABLE_MAX) fn std_table_zero(t: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel STD_TABLE_MAX {
        store64(t + 16 * i, 0);
        store64(t + 16 * i + 8, 0);
        i = i + 1;
    }
    return 0;
}

@must @total @span(t, n * 16) @pre(n <= STD_TABLE_MAX) fn std_table_put(t: u64, n: u64, k: u64, v: u64) -> u64 {
    let s = std_table_find(t, n, k);
    if s >= n {
        return 0;
    }
    store64(t + 16 * s, k);
    store64(t + 16 * s + 8, v);
    return 1;
}

@total @span(t, n * 16) @pre(n <= STD_TABLE_MAX) fn std_table_get(t: u64, n: u64, k: u64, dflt: u64) -> u64 {
    let s = std_table_find(t, n, k);
    if s >= n {
        return dflt;
    }
    if load64(t + 16 * s) != k {
        return dflt;
    }
    return load64(t + 16 * s + 8);
}

@total @span(t, n * 16) @pre(n <= STD_TABLE_MAX) fn std_table_has(t: u64, n: u64, k: u64) -> u64 {
    let s = std_table_find(t, n, k);
    if s >= n {
        return 0;
    }
    if load64(t + 16 * s) != k {
        return 0;
    }
    return 1;
}

@total @span(t, n * 16) @pre(n <= STD_TABLE_MAX) fn std_table_len(t: u64, n: u64) -> u64 {
    let c = 0;
    let i = 0;
    while i < n fuel STD_TABLE_MAX {
        if load64(t + 16 * i) != 0 {
            c = wadd(c, 1);
        }
        i = i + 1;
    }
    return c;
}
@halts("std::table: key 0 or a bad header stops the program with STD_TABLE_BAD (rt_fatal), never a wrong answer");
