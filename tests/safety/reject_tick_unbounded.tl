// A loop whose only bound is its fuel (spin's trip count is whatever its
// caller passes) has no bound: a @tick root that reaches it
// has no instruction bound at all.
// Expected: tl0c: error 225 line 39
const QN = 64;
const QUOTA = 4;
@capacity(QN, reject, 1024) var q_n: u64;
var q_v: [u64; QN];
var acc: u64;

@must fn q_push(v: u64) -> u64 {
    if q_n == QN {
        return 0;
    }
    q_v[q_n] = v;
    q_n = q_n + 1;
    return 1;
}

// Takes the newest entry: 1, or 0 when the queue is empty.
fn q_take() -> u64 {
    if q_n == 0 {
        return 0;
    }
    q_n = q_n - 1;
    acc = q_v[q_n] & 255;
    return 1;
}

@trusted("scans n words: the caller keeps n in its table")
fn spin(n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        i = i + 1;
    }
    return i;
}

@tick(100000) fn turn(n: u64) -> u64 {
    return spin(n);
}

fn main() -> u64 {
    return turn(argc()) & 1;
}
