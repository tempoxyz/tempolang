// The guard's comparison is followed by another condition: when ok is 0
// the push charges the bytes without the room check.
// Expected: tl0c: error 221 line 16
const QN = 64;
const QB = 8192;
const QH = 7680;
@capacity(QN, reject, QB) var q_n: u64;
@bytes(q_n) var q_used: u64;
var q_v: [u64; QN];

@must fn q_push(v: u64, n: u64, ok: u64) -> u64 {
    if q_n == QN || q_used + n > QH && ok != 0 {
        return 0;
    }
    q_v[q_n] = v;
    q_used = q_used + n;
    q_n = q_n + 1;
    return 1;
}

fn main() -> u64 {
    if q_push(1, 100, 0) == 0 {
        return 1;
    }
    return 0;
}
