// A queue's storage is over its byte budget: QN grew to 4096 entries and
// the two per-slot tables take 65536 bytes against a budget of 32768 (q_t
// is one by its declared length alone: it is indexed by the slot, not q_n).
// Expected: tl0c: error 220 line 7
const QN = 4096;
const QB = 32768;
@capacity(QN, drop, QB) var q_n: u64;
var q_v: [u64; QN];
var q_t: [u64; QN];

fn q_add(v: u64, t: u64) -> u64 {
    if q_n == QN {
        return 0;
    }
    q_v[q_n] = v;
    q_t[v & 4095] = t;
    q_n = q_n + 1;
    return 1;
}

fn main() -> u64 {
    q_add(1, 2);
    return q_n;
}
