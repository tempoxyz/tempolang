// A keyed table whose key no keyed function reads: its layout cannot
// depend on the key. 216 at the table.
// Expected: tl0c: error 216 line 7
@deterministic;
var key: u64;
var other: u64;
@keyed(key) var tab: [u64; 8];
@keyed(key) fn put(x: u64) -> u64 { tab[(x ^ other) & 7] = x; return 0; }
fn main() -> u64 { key = 5; put(3); return 0; }
@legacy;
