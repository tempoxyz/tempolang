// ok_loop_steps.tl's sl with a call that returns in place of the halt: its
// "return 0" is reached, and 0 does not have k bytes (error 65 line 10).
fn note() -> u64 {
    return 0;
}

@span(base, n, return, k) fn sl(base: u64, n: u64, off: u64, k: u64) -> u64 {
    if off > n || k > n - off {
        note();
        return 0;
    }
    return base + off;
}

var xa: [u8; 32];

fn main() -> u64 {
    return load8(sl(bufaddr(xa), 32, 28, 4)) + 42;
}
