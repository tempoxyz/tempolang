// A zeroing loop inside an if is no fill (only one at the function's top
// level is): when the branch is not taken u still holds what junk stored,
// so the sum is not proven: tl0c: error 65 line 23.
var u: [u64; 16];
var g: u64;

fn junk(v: u64) -> u64 {
    u[1] = v;
    return 0;
}

fn acc(n: u64) -> u64 {
    let i = 0;
    if n == 0 {
        while i < 16 fuel 16 {
            u[i] = 0;
            i = i + 1;
        }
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
