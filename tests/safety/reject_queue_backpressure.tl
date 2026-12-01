// backpressure: the producer keeps the item when the queue is full, so the
// push must report full to its caller (@must), as reject does.
// Expected: tl0c: error 74 line 12
const QN = 16;
@capacity(QN, backpressure, 256) var q_n: u64;
var q_v: [u64; QN];

fn q_push(v: u64) -> u64 {
    if q_n == QN {
        return 0;
    }
    q_n = q_n + 1;
    q_v[q_n - 1] = v;
    return 1;
}

fn main() -> u64 {
    q_push(1);
    return 0;
}
