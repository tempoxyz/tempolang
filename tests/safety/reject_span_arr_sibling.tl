// A sibling let of the same local name does not inherit the earlier
// branch's array-element span.
// tl0c: error 65 line 15.
@span(32) var g_tab: [u64; 4];

fn check(c: u64) -> u64 {
    if c == 1 {
        let p = g_tab[0];
        if p != 0 {
            return load8(p) & 0;
        }
    } else {
        let p = 4096;
        if p != 0 {
            return load8(p) & 0;
        }
    }
    return 0;
}

fn main() -> u64 {
    return check(0);
}
