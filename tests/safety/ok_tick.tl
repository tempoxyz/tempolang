// One turn of an event loop does a constant amount of work: the root's
// bound is within its @tick budget, the queue is drained at most QUOTA
// entries a turn (@drain(QUOTA): the rest waits for the next turn), and a
// full sweep of the fixed table (reading q_n, taking nothing) is charged
// its capacity by the bound.
// Runs: exit 0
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

@drain(QUOTA) fn drain_some() -> u64 {
    let k = 0;
    while k < QUOTA fuel QUOTA {
        if q_take() == 0 {
            break;
        }
        k = k + 1;
    }
    return k;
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

@tick(1200) fn turn() -> u64 {
    drain_some();
    acc = sweep() & 255;
    return 0;
}

fn main() -> u64 {
    let i = 0;
    while i < 10 fuel 10 {
        if q_push(i) == 0 {
            return 1;
        }
        i = i + 1;
    }
    let t = 0;
    while q_n > 0 && t < 8 fuel 8 {
        turn();
        t = t + 1;
    }
    return q_n;
}
