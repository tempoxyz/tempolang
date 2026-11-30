// A fresh mmap's result returned as a span without ruling out -errno: the
// result is a mapping only below 2^47 (or below the -errno range).
// Expected: tl0c: error 65 line 7 (the return)
@total @span(return, n) fn shm(n: u64) -> u64 {
    let p = syscall6(9, 0, n, 3, 16417, 18446744073709551615, 0);
    let q = p;
    return q;
}

fn main() -> u64 { return shm(4096); }
