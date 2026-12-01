// The queue's storage is found by its index too: q_v is indexed by the
// counter, so it is the queue's whatever its declared length (here 8192
// entries, 64 KiB, against a 4 KiB budget).
// Expected: tl0c: error 220 line 7
const QN = 64;
const QB = 4096;
@capacity(QN, drop, QB) var q_n: u64;
var q_v: [u64; 8192];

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
