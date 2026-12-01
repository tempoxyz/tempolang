// The same, in the other order: @capacity before @bytes.
// Expected: tl0c: error 223 line 6
const QN = 64;
@capacity(QN, drop, 4096) var q_n: u64;
var q_v: [u64; QN];
@capacity(QN, drop) @bytes(q_n) var q_used: u64;

fn main() -> u64 {
    return q_used;
}
