// expect: exit 42
// A size global in an @insns form (tl0c/cost.tl, ic_g*): a scalar global
// named in the form takes a position past the parameters. A loop bounded
// by it, or by a local copy of it, counts its body times it where neither
// the function nor anything it calls stores it (safety.tl sf_mods); a
// caller whose form names it takes a callee's term through as its own; a
// caller that stores it (fill) counts the callee at its range.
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

@insns(30 + 12 * cnt)
fn walk2() -> u64 {
    let n = cnt;
    let i = 0;
    let s = 0;
    while i < n fuel 4096 {
        s = wadd(s, tab[i]);
        i = i + 1;
    }
    return s;
}

@insns(100 + 30 * cnt)
fn both() -> u64 {
    return wadd(walk(), walk2());
}

// the stored value is any up to the range: walk at cnt = 4096
@insns(46000)
fn fill(n: u64) -> u64 {
    if n > 4096 {
        return 0;
    }
    cnt = n;
    return walk();
}

fn main() -> u64 {
    let p = mmap(4096);
    tab[0] = 30;
    tab[1] = 12;
    if fill(wadd(load64(p) % 4096, 2)) != 42 {
        return 1;
    }
    if both() != 84 {
        return 2;
    }
    return 42;
}
@legacy;
