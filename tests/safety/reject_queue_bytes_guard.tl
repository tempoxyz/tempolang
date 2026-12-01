// The byte guard compares with the wrong const: QX is above the room the
// budget leaves after the static storage (8192 - 512 = 7680), so the guard
// does not keep the heap bytes within the budget.
// Expected: tl0c: error 221 line 17
const QN = 64;
const QB = 8192;
const QX = 8192;
@capacity(QN, reject, QB) var q_n: u64;
@bytes(q_n) var q_used: u64;
var q_v: [u64; QN];

@must fn q_push(v: u64, n: u64) -> u64 {
    if q_n == QN || q_used + n > QX {
        return 0;
    }
    q_v[q_n] = v;
    q_used = q_used + n;
    q_n = q_n + 1;
    return 1;
}

fn main() -> u64 {
    if q_push(1, 100) == 0 {
        return 1;
    }
    return 0;
}
