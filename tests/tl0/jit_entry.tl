// expect: exit 42
// JIT entries (src-tl/tl0c/jitent.tl): a checked dispatcher runs generated
// code through a call2 into an entry global, its arguments checked against
// the model's @pre. The page holds mov eax, 42; ret and the model returns
// 42 too; the dispatcher is not @trusted.
var on: u64;
@entry(build, m, on) var e: u64;

@trusted("mmap(2) of a page holding mov eax, 42; ret")
fn build() -> u64 {
    let p = syscall6(9, 0, 4096, 7, 34, 18446744073709551615, 0);
    store8(p, 0xb8);
    store8(p + 1, 42);
    store8(p + 2, 0);
    store8(p + 3, 0);
    store8(p + 4, 0);
    store8(p + 5, 0xc3);
    return p;
}

@pre(d < 4 && a < 4 && b < 4)
fn m(d: u64, a: u64, b: u64) -> u64 {
    return 42;
}

@pre(d < 4 && a < 4 && b < 4)
fn run(d: u64, a: u64, b: u64) -> u64 {
    if on == 1 {
        return call2(e, d, a | (b << 16));
    }
    return m(d, a, b);
}

fn main() -> u64 {
    e = build();
    on = 1;
    return run(1, 2, 3);
}
