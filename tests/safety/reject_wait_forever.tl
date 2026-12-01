// A wait with no timeout outside a stage root: a request body read that
// waits forever holds its worker for as long as the peer stays silent.
// Expected: tl0c: error 228 line 13
const NO_TIMEOUT = 18446744073709551615;
var waits: u64;

@blocks(ms) fn sk_wait(fd: u64, ms: u64) -> u64 {
    waits = waits | 1;
    return fd & ms & 0;
}

fn rd_body(fd: u64) -> u64 {
    return sk_wait(fd, NO_TIMEOUT);
}

fn main() -> u64 {
    return rd_body(3);
}
