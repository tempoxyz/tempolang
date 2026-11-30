// Array summaries (docs/ARCHITECTURE.md, "Array summaries"): u is zeroed
// by a fill at the top level, so its cells are 0 (u's own bound, the join
// of every store in the program, is unbounded: junk stores any u64); the
// nest adds products below 2^58 to u[i + j], and j is the inner loop's
// counter, so a cell takes at most 8 of them (one per run of the inner
// loop), at most 2^61, where 64 would wrap. The plain store u[k] = x
// joins x's bound into the cap. Every trap site proves.
// Runs: exit 4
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
        let x = f[i];
        let j = 0;
        while j < 8 fuel 8 {
            u[i + j] = u[i + j] + x * f[j + 8];
            j = j + 1;
        }
        u[15] = x;
        i = i + 1;
    }
    let c = 0;
    i = 0;
    while i < 15 fuel 15 {
        let v = u[i] + u[i + 1] + c;
        c = v >> 61;
        i = i + 1;
    }
    return c + u[0];
}

fn main() -> u64 {
    f[0] = 2;
    f[8] = 2;
    junk(g);
    return acc();
}
