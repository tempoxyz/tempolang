// A local loaded from a declared span array has no span before a nonzero
// check: uninitialized entries are 0.
// tl0c: error 65 line 8.
@span(32) var g_tab: [u64; 4];

fn main() -> u64 {
    let p = g_tab[0];
    return load8(p + 31) & 0;
}
