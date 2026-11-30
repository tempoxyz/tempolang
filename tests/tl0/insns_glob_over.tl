// expect: error error 136
// A per-entry budget over a size global (cnt, the entries in use) with a
// loop over another (all, the whole table's entries) in it: all counts
// as its own size, which the form does not name, so its term is over the
// form's (136). The shape of #214's whole-cache write-back on a
// per-transaction path.
@range(4096) var cnt: u64;
@range(65536) var all: u64;
var tab: [u64; 65536];

@insns(30 + 12 * cnt)
fn walk() -> u64 {
    let i = 0;
    let s = 0;
    while i < all fuel 65536 {
        s = wadd(s, tab[i]);
        i = i + 1;
    }
    return s;
}

fn main() -> u64 {
    let p = mmap(4096);
    cnt = load64(p) % 4096;
    all = load64(p + 8) % 65536;
    return walk();
}
@legacy;
