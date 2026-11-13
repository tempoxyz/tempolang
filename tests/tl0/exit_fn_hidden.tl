// expect: exit 3
fn exit(a: u64) -> u64 { return 1; } fn main() -> u64 { exit(3); return 0; }
