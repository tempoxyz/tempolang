// An indirect call from deterministic code outside a @trusted function:
// 189 (its target is not on the call graph).
// Expected: tl0c: error 199 line 5
@deterministic;
fn run(f: u64) -> u64 { return call2(f, 1, 2); }
fn main() -> u64 { return run(0) & 0; }
@legacy;
