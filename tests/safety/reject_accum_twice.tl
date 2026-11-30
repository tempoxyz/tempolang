// Two accumulations into the same cell per step, each adding up to 2^62:
// one alone takes a cell to 2 * 2^62 over the nest (j is the inner
// counter), both together to 2^64, which wraps (cell 1 gets four
// additions from (0, 1) and (1, 0)); the cap counts every store:
// tl0c: error 65 line 24.
var u: [u64; 8];
var g: u64;

fn junk(v: u64) -> u64 {
    u[1] = v;
    return 0;
}

fn acc() -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        u[i] = 0;
        i = i + 1;
    }
    i = 0;
    while i < 2 fuel 2 {
        let j = 0;
        while j < 4 fuel 4 {
            u[i + j] = u[i + j] + 4611686018427387904;
            u[i + j] = u[i + j] + 4611686018427387904;
            j = j + 1;
        }
        i = i + 1;
    }
    return u[1];
}

fn main() -> u64 {
    junk(g);
    return acc();
}
