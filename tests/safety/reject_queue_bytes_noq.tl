// A byte counter must belong to a queue with a byte budget: q_n has none.
// Expected: tl0c: error 223 line 6
const QN = 64;
@capacity(QN, drop) var q_n: u64;
var q_v: [u64; QN];
@bytes(q_n) var q_used: u64;

fn main() -> u64 {
    return q_used;
}
