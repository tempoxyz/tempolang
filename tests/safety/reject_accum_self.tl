// An accumulation whose addend reads the array (u[i + 1] doubles into
// u[i]) has no fixed cap: each guess raises the addend, so after its walks
// u's bound goes off: tl0c: error 65 line 22.
var u: [u64; 16];
var g: u64;

fn junk(v: u64) -> u64 {
    u[1] = v;
    return 0;
}

fn acc() -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        u[i] = 1;
        i = i + 1;
    }
    let k = 0;
    while k < 64 fuel 64 {
        i = 0;
        while i < 15 fuel 15 {
            u[i] = u[i] + u[i + 1];
            i = i + 1;
        }
        k = k + 1;
    }
    return u[0];
}

fn main() -> u64 {
    junk(g);
    return acc();
}
