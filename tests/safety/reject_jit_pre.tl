// JIT entries (src-tl/tl0c/jitent.tl): a call2 into an entry proves its
// model's @pre and @slots on the decoded arguments as a direct call does:
// a < 8 is not proven for a field (72), and a slot of k6v computed from a
// counter with no region named is refused: own.tl follows the counter to
// its let, the literal 0, not a region of k6v (99).
// Expected: tl0c: error 99 line 39 (check0 also lists line 30)
var on: u64;
var k6v: [u64; 64];
@slots(k6v, 4) const R0 = 0;
@entry(build, m, on) var e: u64;

@trusted("mmap(2) of a page holding ret")
fn build() -> u64 {
    let p = syscall6(9, 0, 4096, 7, 34, 18446744073709551615, 0);
    store8(p, 0xc3);
    return p;
}

@slots(k6v, d, a)
@pre(d < 8 && a < 8)
fn m(d: u64, a: u64) -> u64 {
    k6v[d] = k6v[a];
    return 0;
}

@slots(k6v, a)
@pre(a < 9)
fn over(a: u64) -> u64 {
    if on == 1 {
        call2(e, R0, a);
    }
    return 0;
}

fn counted() -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        if on == 1 {
            call2(e, R0, i);
        }
        i = i + 1;
    }
    return 0;
}

fn main() -> u64 {
    e = build();
    on = 1;
    over(R0 + 3);
    counted();
    return 0;
}
