// expect: exit 7
// A program's own fn rotl (or carry) wins over the intrinsic of that name.
fn rotl(a: u64, b: u64) -> u64 { return a + b; }
fn main() -> u64 { return rotl(3, 4); }
