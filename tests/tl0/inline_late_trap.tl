// expect: trap
// An overflow inside the inlined body of a function defined after its
// caller traps (tl0c inlines sub into main).
fn main() -> u64 { let x = 1; return sub(x, 2); }
fn sub(a: u64, b: u64) -> u64 { return a - b; }
@legacy;
