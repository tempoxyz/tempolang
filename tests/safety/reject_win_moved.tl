// ok_loop_steps.tl's sl with the offset moved after the guard: off + k <= n
// was checked for the old off, so base + off need not have k bytes
// (error 65 line 10).
@span(base, n, return, k) fn sl(base: u64, n: u64, off: u64, k: u64) -> u64 {
    let o = off;
    if o > n || k > n - o {
        exit(3);
    }
    o = o + 4;
    return base + o;
}

var xa: [u8; 32];

fn main() -> u64 {
    return load8(sl(bufaddr(xa), 32, 28, 4)) + 42;
}
