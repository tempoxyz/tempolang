// A worker join (wait4 without WNOHANG) in pool maintenance: the pool
// stops until the child exits. WNOHANG (1) reaps without waiting, and an
// options word the code computes is not read.
// Expected: tl0c: error 228 line 15
var st: [u8; 8];

@stage_root("the shutdown path waits for every worker")
fn shutdown(pid: u64) -> u64 {
    return syscall6(61, pid, bufaddr(st), 0, 0, 0, 0) & 0;
}

fn pool_tick(pid: u64, opts: u64) -> u64 {
    let r = syscall6(61, pid, bufaddr(st), 1, 0, 0, 0);
    let q = syscall6(61, pid, bufaddr(st), opts, 0, 0, 0);
    return syscall6(61, pid, bufaddr(st), 0, 0, 0, 0) & r & q & 0;
}

fn main() -> u64 {
    return pool_tick(0, 1) + shutdown(0);
}
