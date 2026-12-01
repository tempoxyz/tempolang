// A byte budget names a const that is not declared.
// Expected: tl0c: error 223 line 4
const QN = 64;
@capacity(QN, drop, QB_MISSING) var q_n: u64;
var q_v: [u64; QN];

fn q_add(v: u64) -> u64 {
    if q_n == QN {
        return 0;
    }
    q_v[q_n] = v;
    q_n = q_n + 1;
    return 1;
}

fn main() -> u64 {
    q_add(1);
    return q_n;
}
