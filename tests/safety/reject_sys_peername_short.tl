// getpeername(2) into a 16-byte address: the table wants 128 bytes at it
// (sizeof(struct sockaddr_storage)) and 4 at lenp, so the call is a raw site.
// Expected: tl0c: error 65 line 7 (the getpeername)
var sa: [u8; 16];
var sal: [u8; 4];
@total fn peer(fd: u64) -> u64 {
    return syscall6(52, fd, bufaddr(sa), bufaddr(sal), 0, 0, 0); }

fn main() -> u64 { return peer(3); }
