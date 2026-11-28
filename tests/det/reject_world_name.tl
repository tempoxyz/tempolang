// A seam that names no function: 188.
// Expected: tl0c: error 188 line 4
@deterministic;
world os { clock: no_such_fn; }
fn main() -> u64 { return 0; }
@legacy;
