// FUTEX_WAIT with an 8-byte timeout: the kernel reads a 16-byte timespec.
// Expected: tl0c: error 65 line 8 (the futex)
var w: [u8; 8];
var t: [u8; 8];

@total fn sleep() -> u64 {
    let v = 0;
    return syscall6(202, bufaddr(w), 0, v, bufaddr(t), 0, 0); }

fn main() -> u64 { return sleep(); }
