// MADV_DONTNEED of 100 bytes: the kernel zeroes the whole page, past the
// region, so a constant length must be a multiple of 4096.
// Expected: tl0c: error 65 line 6 (the madvise)
var b: [u8; 8192];

@total fn drop() -> u64 { return syscall6(28, bufaddr(b), 100, 4, 0, 0, 0); }

fn main() -> u64 { return drop(); }
