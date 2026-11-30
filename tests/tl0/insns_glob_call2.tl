// expect: error error 136
// A call through a pointer on the way may store any global (safety.tl
// sf_mall): cnt is no size in step, which reaches one through poke, so
// walk counts at cnt's range (136).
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

@cost(20, "generated code: two instructions")
fn poke(p: u64) -> u64 {
    return call2(p, 2, 3);
}

@insns(100 + 30 * cnt)
fn step(p: u64) -> u64 {
    let s = walk();
    return wadd(s, poke(p));
}

fn main() -> u64 {
    let p = mmap(4096);
    store8(p, 72); store8(p + 1, 141); store8(p + 2, 4); store8(p + 3, 55); store8(p + 4, 195);
    mprotect(p, 4096, 5);
    cnt = load64(p + 8) % 4096;
    return step(p);
}
@legacy;
