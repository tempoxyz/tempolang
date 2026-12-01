// @deadlines; alone opts a file's raw waits in: no @blocks or @stage_root
// function needed.
// Expected: tl0c: error 228 line 10
@deadlines;
var pf: [u8; 8];

fn ok_wait() -> u64 { return syscall6(7, bufaddr(pf), 1, 10, 0, 0, 0) & 0; }

fn rd_wait() -> u64 {
    return syscall6(7, bufaddr(pf), 1, 18446744073709551615, 0, 0, 0) & 0;
}

fn main() -> u64 {
    return ok_wait() + rd_wait();
}
