// A byte counter is not a queue of its own: @bytes beside @capacity.
// Expected: tl0c: error 223 line 6
const QN = 64;
@capacity(QN, drop, 4096) var q_n: u64;
var q_v: [u64; QN];
@bytes(q_n) @capacity(QN, drop) var q_used: u64;

fn main() -> u64 {
    return q_used;
}
