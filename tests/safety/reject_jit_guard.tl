// JIT entries (src-tl/tl0c/jitent.tl): a guard G says its entries are
// built, so G != 0 at a call2 proves the entry nonzero. 141: G set to 1 in
// a function that has not built every entry G covers first (here e_b is
// built only inside an if, and late sets it after the store), G set to a
// value that is not a number or a restore of a value it held (a local
// assigned again after its let is no restore).
// Expected: tl0c: error 141 line 29 (check0 also lists lines 35, 43, 44)
var on: u64;
@entry(build, m, on) var e_a: u64;
@entry(build, m, on) var e_b: u64;

@trusted("mmap(2) of a page holding ret")
fn build() -> u64 {
    let p = syscall6(9, 0, 4096, 7, 34, 18446744073709551615, 0);
    store8(p, 0xc3);
    return p;
}

@pre(d < 8)
fn m(d: u64, a: u64) -> u64 {
    return 0;
}

fn half(x: u64) -> u64 {
    e_a = build();
    if x == 1 {
        e_b = build();
    }
    on = 1;
    return 0;
}

fn late() -> u64 {
    e_a = build();
    on = 1;
    e_b = build();
    return 0;
}

fn copy() -> u64 {
    let was = on;
    was = 1;
    on = was;
    on = argc();
    return 0;
}

fn main() -> u64 {
    half(argc());
    late();
    copy();
    return 0;
}
