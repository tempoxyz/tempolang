// A zeroing loop that may leave early (break) stores only some cells, so
// it is no fill: u keeps its own bound and the sum is not proven:
// tl0c: error 65 line 24.
var u: [u64; 16];
var g: u64;

fn junk(v: u64) -> u64 {
    u[1] = v;
    return 0;
}

fn acc(n: u64) -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        if i == n {
            break;
        }
        u[i] = 0;
        i = i + 1;
    }
    i = 0;
    let s = 0;
    while i < 16 fuel 16 {
        s = s + u[i];
        i = i + 1;
    }
    return s;
}

fn main() -> u64 {
    junk(g);
    return acc(g);
}
