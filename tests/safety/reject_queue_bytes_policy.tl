// The entry's push reports a full queue (@must), but the byte charge it
// calls does not: under the reject policy the charge's full result must
// reach its caller, or a caller may drop it and keep the bytes uncounted.
// Expected: tl0c: error 222 line 16
const QN = 64;
const QB = 8192;
const QH = 7680;
@capacity(QN, reject, QB) var q_n: u64;
@bytes(q_n) var q_used: u64;
var q_v: [u64; QN];

fn q_charge(n: u64) -> u64 {
    if q_used + n > QH {
        return 0;
    }
    q_used = q_used + n;
    return 1;
}

@must fn q_push(v: u64, n: u64) -> u64 {
    if q_n == QN {
        return 0;
    }
    if q_charge(n) == 0 {
        return 0;
    }
    q_v[q_n] = v;
    q_n = q_n + 1;
    return 1;
}

fn main() -> u64 {
    if q_push(1, 100) == 0 {
        return 1;
    }
    return 0;
}
