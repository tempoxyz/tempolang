// A file both deterministic and escaped: 188 at the escape.
// Expected: tl0c: error 198 line 4
@deterministic;
@nondeterministic("both");
fn main() -> u64 { return 0; }
@legacy;
