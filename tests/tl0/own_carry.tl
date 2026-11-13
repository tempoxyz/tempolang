// expect: exit 12
fn carry() -> u64 { return 9; }
fn not(a: u64, b: u64) -> u64 { return a - b; }
fn main() -> u64 { let x = adc(1, 2, 0); return x + carry() + not(5, 5); }
