// Disjunction narrowing: a condition whose parts each compare the same
// local with one token gives that local the join of what each part leaves
// it: v == 27 || v == 28 gives v in [27, 28], so v - 27 cannot borrow;
// assumed false, v != 27 && v != 28 gives the same join, and so does a
// range split v < 3 || v > 5 for an index below 8. Parts that leave
// nothing add nothing (w in [0, 5] under w == 9 || w == 1 is [1, 1]).
// Runs: exit 0.
var tab: [u64; 8];
@total fn recid(v: u64) -> u64 {
    let r = v;
    if v == 27 || v == 28 {
        r = v - 27;
    }
    return r;
}
@total fn recid2(v: u64) -> u64 {
    if v != 27 && v != 28 {
        return 0;
    }
    return v - 27;
}
@total fn pick(i: u64) -> u64 {
    if i < 3 || i == 7 {
        return tab[i];
    }
    return 0;
}
@total fn small(w0: u64) -> u64 {
    let w = w0 & 5;
    if w == 9 || 1 == w {
        return w - 1;
    }
    return 0;
}
fn main() -> u64 {
    tab[7] = 2;
    return recid(28) + recid2(27) + pick(7) + small(1) - 3;
}
@legacy;
