// expect: error error 136
// A size global a callee stores is no size in its caller: walk's term on
// cnt counts at cnt's range (4096) in step, whose form names cnt, so the
// constant is over (136).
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

fn bump() -> u64 {
    if cnt < 4096 {
        cnt = cnt + 1;
    }
    return 0;
}

@insns(100 + 30 * cnt)
fn step() -> u64 {
    let s = walk();
    bump();
    return s;
}

fn main() -> u64 {
    let p = mmap(4096);
    cnt = load64(p) % 4096;
    return step();
}
@legacy;
