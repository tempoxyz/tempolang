// fork outside the seam: 185.
// Expected: tl0c: error 195 line 5
@deterministic;
fn spawn() -> u64 {
    return syscall6(57, 0, 0, 0, 0, 0, 0);
}
fn main() -> u64 { return spawn() & 0; }
@legacy;
