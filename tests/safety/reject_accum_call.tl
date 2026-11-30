// ok_accum.tl with a call between the fill and the accumulation: junk may
// store any u64 into u, so every array bound goes off at the call and the
// accumulation is not proven: tl0c: error 65 line 26.
const M29 = 536870911;
@range(M29) var f: [u64; 16];
var u: [u64; 16];
var g: u64;

fn junk(v: u64) -> u64 {
    u[1] = v;
    return 0;
}

fn acc() -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        u[i] = 0;
        i = i + 1;
    }
    junk(g);
    i = 0;
    while i < 8 fuel 8 {
        let x = f[i];
        let j = 0;
        while j < 8 fuel 8 {
            u[i + j] = u[i + j] + x * f[j + 8];
            j = j + 1;
        }
        i = i + 1;
    }
    return u[0];
}

fn main() -> u64 {
    return acc();
}
