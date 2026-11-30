// A futex wait with no timeout (the literal 0 for its timespec) outside a
// stage root: an idle worker that misses its wake sleeps forever.
// Expected: tl0c: error 228 line 13
var word: [u8; 8];

@stage_root("the pool's shutdown waits for the last worker")
@trusted("futex(2) FUTEX_WAIT on word, no timeout")
fn shutdown() -> u64 {
    return syscall6(202, bufaddr(word), 0, 0, 0, 0, 0) & 0;
}

@trusted("futex(2) FUTEX_WAIT_PRIVATE on word, no timeout")
fn idle() -> u64 { return syscall6(202, bufaddr(word), 128, 0, 0, 0, 0) & 0; }

fn main() -> u64 {
    return idle() + shutdown();
}
