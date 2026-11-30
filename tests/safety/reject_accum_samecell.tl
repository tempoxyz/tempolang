// The inner loop adds to u[i], which its counter j does not move: each
// run of it adds 8 products to one cell, 64 over the nest, past 2^64 for
// products near 2^58 (it wraps), so the cell's count is the product of
// both fuels and the cap does not fit: tl0c: error 65 line 25.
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
    i = 0;
    while i < 8 fuel 8 {
        let j = 0;
        while j < 64 fuel 64 {
            u[i] = u[i] + f[i] * f[i + 8];
            j = j + 1;
        }
        i = i + 1;
    }
    return u[0];
}

fn main() -> u64 {
    junk(g);
    return acc();
}
