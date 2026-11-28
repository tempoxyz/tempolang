// A write(2) from deterministic code that is not a seam call: 180.
// Expected: tl0c: error 190 line 6
@deterministic;
var b: [u8; 8];
fn say() -> u64 {
    return syscall6(1, 1, bufaddr(b), 0, 0, 0, 0);
}
fn main() -> u64 { say(); return 0; }
@legacy;
