// JIT entries (src-tl/tl0c/jitent.tl): a call2 into an entry decodes its
// arguments into its model's: rdi is the first, rsi packs the rest as
// 16-bit fields f1 | (f2 << 16) | .., each a local or number below 2^16.
// 142: a field joined with + (or a shift that is not 16 k), a field count
// that is not the model's, a field that may be 2^16 or more (it would spill
// into the next); 143: neither the entry nor its guard is proven nonzero (a
// call to address 0).
// Expected: tl0c: error 142 line 27 (check0 also lists lines 30, 33, 41, 48)
var on: u64;
@entry(build, m, on) var e3: u64;

@trusted("mmap(2) of a page holding ret")
fn build() -> u64 {
    let p = syscall6(9, 0, 4096, 7, 34, 18446744073709551615, 0);
    store8(p, 0xc3);
    return p;
}

@pre(d < 8 && a < 8 && b < 8)
fn m(d: u64, a: u64, b: u64) -> u64 {
    return 0;
}

@pre(d < 8 && a < 8 && b < 8)
fn plus(d: u64, a: u64, b: u64) -> u64 {
    if on == 1 {
        call2(e3, d, a + (b << 16));
    }
    if on == 1 {
        call2(e3, d, a | (b << 8));
    }
    if on == 1 {
        call2(e3, d, a);
    }
    return 0;
}

@pre(d < 8 && a < 8)
fn wide(d: u64, a: u64, b: u64) -> u64 {
    if on == 1 {
        call2(e3, d, a | (b << 16));
    }
    return 0;
}

@pre(d < 8 && a < 8 && b < 8)
fn unguarded(d: u64, a: u64, b: u64) -> u64 {
    call2(e3, d, a | (b << 16));
    return 0;
}

fn main() -> u64 {
    e3 = build();
    on = 1;
    plus(1, 2, 3);
    wide(1, 2, 3);
    unguarded(1, 2, 3);
    return 0;
}
