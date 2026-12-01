// The timeout is whatever the caller passes, never clamped: no deadline is
// proven for the wait.
// Expected: tl0c: error 228 line 12
var waits: u64;

@blocks(ms) fn sk_wait(fd: u64, ms: u64) -> u64 {
    waits = waits | 1;
    return fd & ms & 0;
}

fn rd_body(fd: u64, left: u64) -> u64 {
    return sk_wait(fd, left);
}

fn main() -> u64 {
    return rd_body(3, argc());
}
