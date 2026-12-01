// The entry count is checked but not the bytes: every entry may own a
// buffer of up to 128 KiB, so QN entries could hold 8 MiB against a budget
// of 1 MiB. The byte counter's increment is not proven to stay in budget.
// Expected: tl0c: error 221 line 17
const QN = 64;
const QB = 1048576;
@capacity(QN, reject, QB) var q_n: u64;
@bytes(q_n) var q_used: u64;
var q_v: [u64; QN];

@must fn q_push(v: u64, n: u64) -> u64 {
    if q_n == QN || n > 131072 {
        return 0;
    }
    q_v[q_n] = v;
    q_n = q_n + 1;
    q_used = q_used + n;
    return 1;
}

fn main() -> u64 {
    if q_push(1, 100) == 0 {
        return 1;
    }
    return 0;
}
