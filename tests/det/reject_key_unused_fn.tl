// A keyed table's hash that dropped its key: the layout is fixed and known
// in advance (store/v3_rt.tl's index before its seed). 216 at the keyed
// function that names neither the key, a table keyed by it, nor another
// keyed function.
// Expected: tl0c: error 216 line 9
@deterministic;
var key: u64;
@keyed(key) var tab: [u64; 8];
@keyed(key) fn home(x: u64) -> u64 { return (x * 0x9E3779B97F4A7C15) & 7; }
@keyed(key) fn put(x: u64) -> u64 { tab[home(x ^ key)] = x; return 0; }
fn main() -> u64 { key = 5; put(3); return 0; }
@legacy;
