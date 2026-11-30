// madvise MADV_DONTFORK: a forked child loses the pages, so regions it
// holds would point at nothing; it stays raw (tl0c/intrinsics.tl).
// Expected: tl0c: error 65 line 6 (the madvise)
var b: [u8; 8192];

@total fn skip() -> u64 { return syscall6(28, bufaddr(b), 4096, 10, 0, 0, 0); }

fn main() -> u64 { return skip(); }
