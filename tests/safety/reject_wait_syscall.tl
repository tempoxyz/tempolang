// A raw poll(2) with timeout -1 (no deadline) in a file that declares its
// waits: a worker that polls its socket this way waits forever. The
// worker's other waits are fine: a 50 ms poll, a poll with a clamped
// timeout, a futex wake, a futex wait with a timeout and a WNOHANG reap.
// Expected: tl0c: error 228 line 33
const SYS_POLL = 7;
var pf: [u8; 8];
var ts: [u8; 16];
var st: [u8; 8];

@stage_root("the main loop sleeps until a socket is ready")
fn main_loop() -> u64 {
    return syscall6(SYS_POLL, bufaddr(pf), 1, 18446744073709551615, 0, 0, 0) & 0;
}

@trusted("futex(2) FUTEX_WAKE on pf") fn fx_wake() -> u64 { return syscall6(202, bufaddr(pf), 1, 1, 0, 0, 0); }
@trusted("futex(2) FUTEX_WAIT on pf, its timeout in ts") fn fx_wait() -> u64 { return syscall6(202, bufaddr(pf), 0, 0, bufaddr(ts), 0, 0); }

fn worker(ms: u64, pid: u64) -> u64 {
    let w = ms;
    if w > 1000 {
        w = 1000;
    }
    let nap = syscall6(SYS_POLL, bufaddr(pf), 1, 50, 0, 0, 0);
    let ev = syscall6(SYS_POLL, bufaddr(pf), 1, w, 0, 0, 0);
    let wk = fx_wake();
    let fw = fx_wait();
    let rp = syscall6(61, pid, bufaddr(st), 1, 0, 0, 0);
    return poll_forever() & nap & ev & wk & fw & rp & 0;
}

fn poll_forever() -> u64 {
    return syscall6(SYS_POLL, bufaddr(pf), 1, 18446744073709551615, 0, 0, 0) & 0;
}

fn main() -> u64 {
    return worker(argc(), 0) + main_loop();
}
