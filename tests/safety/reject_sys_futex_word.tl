// futex on a 4-byte buffer: the registry's futex contract wants the
// 8-byte word it names (tl0c/intrinsics.tl), so the call is a raw site.
// Expected: tl0c: error 65 line 7 (the futex)
var w: [u8; 4];

@total fn wake() -> u64 {
    return syscall6(202, bufaddr(w), 1, 1, 0, 0, 0); }

fn main() -> u64 { return wake(); }
