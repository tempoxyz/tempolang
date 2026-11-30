// A join with no timeout at all (@blocks without a parameter) is only for
// a stage root: a worker pool's maintenance must not block on it.
// Expected: tl0c: error 228 line 12
var joined: u64;

@blocks fn wk_join(pid: u64) -> u64 {
    joined = pid & 1;
    return 0;
}

fn pool_tick(pid: u64) -> u64 {
    return wk_join(pid);
}

fn main() -> u64 {
    return pool_tick(7);
}
