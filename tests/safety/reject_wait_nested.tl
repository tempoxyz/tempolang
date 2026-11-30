// The timeout argument found past an argument with commas of its own:
// sk_wait(pick(a, b), ms) passes ms, the caller's unclamped number.
// Expected: tl0c: error 228 line 16
var waits: u64;

@blocks(ms) fn sk_wait(fd: u64, ms: u64) -> u64 {
    waits = waits | 1;
    return fd & ms & 0;
}

fn pick(a: u64, b: u64) -> u64 {
    return a & b;
}

fn rd(left: u64) -> u64 {
    return sk_wait(pick(3, 7), left);
}

fn main() -> u64 {
    return rd(argc());
}
