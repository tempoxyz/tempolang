// A fresh mmap with PROT_EXEC: executable pages are not in the registry's
// fresh-mmap contract (code the program writes and runs is call2's).
// Expected: tl0c: error 65 line 6 (the mmap)
@total fn map() -> u64 {
    let n = 4096;
    return syscall6(9, 0, n, 7, 34, 18446744073709551615, 0); }

fn main() -> u64 { return map(); }
