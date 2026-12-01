// A per-event walk of the whole table inside the drain makes one turn
// QUOTA times QN entries: the root's bound is over its @tick budget.
// Expected: tl0c: error 229 line 52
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

fn sweep() -> u64 {
    let s = 0;
    let i = 0;
    while i < q_n && i < QN fuel QN {
        s = s | q_v[i];
        i = i + 1;
    }
    return s;
}

@drain(QUOTA) fn drain_some() -> u64 {
    let k = 0;
    while k < QUOTA fuel QUOTA {
        if q_take() == 0 {
            break;
        }
        acc = sweep() & 255;
        k = k + 1;
    }
    return k;
}

const TB = 1500;
@tick(TB) fn turn() -> u64 {
    drain_some();
    return 0;
}

fn main() -> u64 {
    if q_push(1) == 0 {
        return 1;
    }
    return turn();
}
