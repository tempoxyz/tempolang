// Inference (tlc check0): in a @legacy file nothing is required, but the
// checker still reports each function it proves total, callees included
// (infer NAME line L): pick is proven; sum8 is not (its sum is unbounded to
// the prover) and main is not (it calls
// read_one, whose load at an unknown offset is a raw site). Runs: exit 3.
var tab: [u64; 8];

fn sum8() -> u64 {
    let s = 0;
    let i = 0;
    while i < 8 fuel 8 {
        s = s + (tab[i] & 255);
        i = i + 1;
    }
    return s;
}

fn pick(p: u64, i: u64) -> u64 {
    if i >= 8 {
        return 0;
    }
    return load64(p + 8 * i);
}

fn read_one(a: u64) -> u64 {
    return load64(a + load64(a));
}

fn main() -> u64 {
    tab[1] = 3;
    let v = pick(tab, 0) & 7;
    return sum8() + v + (read_one(tab) & 1);
}

@legacy;
