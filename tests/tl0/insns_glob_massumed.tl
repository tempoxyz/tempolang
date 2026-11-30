// expect: error error 136
// A @modifies_assumed function's call2 is assumed to store no global, but a
// store it makes itself still counts (safety.tl sf_mods reads its body): cnt
// is no size in step, which calls jc, so walk counts at cnt's range (136).
@range(4096) var cnt: u64;
var tab: [u64; 4096];

@insns(30 + 12 * cnt)
fn walk() -> u64 {
    let i = 0;
    let s = 0;
    while i < cnt fuel 4096 {
        s = wadd(s, tab[i]);
        i = i + 1;
    }
    return s;
}

@trusted("mmap(2) of a 4096-byte page") fn stub_page() -> u64 {
    let p = syscall6(9, 0, 4096, 7, 34, 18446744073709551615, 0);
    store8(p, 0xc3);
    return p;
}

@cost(30, "the stub page holds ret alone")
@trusted("call into the stub page") @modifies_assumed("the stub page holds ret alone") fn jc(f: u64) -> u64 {
    call2(f, 0, 0);
    cnt = 0;
    return 0;
}

@insns(100 + 30 * cnt)
fn step(p: u64) -> u64 {
    let s = walk();
    return wadd(s, jc(p));
}

@trusted("reads a size from the page") fn input(p: u64) -> u64 {
    return load64(p + 8) % 4096;
}

fn main() -> u64 {
    let p = stub_page();
    cnt = input(p);
    return step(p);
}
