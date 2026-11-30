// Drain until empty: the turn takes every queued entry, so its work grows
// with the queue rather than being a constant quota (BUGS.md #50's shape).
// Expected: tl0c: error 226 line 31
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

fn drain_all() -> u64 {
    let k = 0;
    while k < QN fuel QN {
        if q_take() == 0 {
            break;
        }
        k = k + 1;
    }
    return k;
}

@tick(100000) fn turn() -> u64 {
    drain_all();
    return 0;
}

fn main() -> u64 {
    if q_push(1) == 0 {
        return 1;
    }
    return turn();
}
