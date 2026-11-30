// A queue whose capacity is declared in entries and bytes, with its full
// policy: q_n holds at most QN entries, its storage (q_v and q_len, inferred:
// q_v is indexed by q_n, q_len is a per-slot table of QN entries) and the
// heap bytes its entries own (q_used, a @bytes counter) at most QB bytes.
// A push checks both rooms and returns 0 when full (reject: the caller
// handles it, @must); a pop takes the oldest. A ring (drop_oldest) evicts
// before it writes.
// Runs: exit 3
const QN = 64;
const QB = 8192;
const QH = 7104;                     // QB less the 1088 static bytes
@capacity(QN, reject, QB) var q_n: u64;
@bytes(q_n) var q_used: u64;
var q_v: [u64; QN];
var q_len: [u64; QN];
var q_tag: [u8; QT];                 // a per-slot table, its const declared below
var seen: [u64; 4096];               // not the queue's: neither indexed by q_n nor QN long
const QT = 64;

@must fn q_push(v: u64, n: u64) -> u64 {
    if q_n == QN {
        return 0;
    }
    if q_used + n > QH {
        return 0;
    }
    q_v[q_n] = v;
    q_len[q_n] = n;
    q_tag[q_n] = 1;
    seen[v & 4095] = 1;
    q_n = q_n + 1;
    q_used = q_used + n;
    return 1;
}

// The guard's other spellings: x > K - e, e + x > K and e > K - x.
@must fn q_charge_a(n: u64) -> u64 {
    if n > QH || q_used > QH - n {
        return 0;
    }
    q_used = q_used + n;
    return 1;
}

@must fn q_charge_b(n: u64) -> u64 {
    if n + q_used > QH {
        return 0;
    }
    q_used = q_used + n;
    return 1;
}

@must fn q_charge_c(n: u64) -> u64 {
    if n > QH - q_used || n == 0 {
        return 0;
    }
    q_used = q_used + n;
    return 1;
}

// a literal charge
@must fn q_charge_8() -> u64 {
    if q_used + 8 > QH {
        return 0;
    }
    q_used = q_used + 8;
    return 1;
}

fn q_pop() -> u64 {
    if q_n == 0 {
        return 0;
    }
    q_n = q_n - 1;
    let n = q_len[q_n];
    if n > q_used {
        q_used = 0;
    } else {
        q_used = q_used - n;
    }
    return q_v[q_n];
}

const RN = 8;
@capacity(RN, drop_oldest, 64) var r_n: u64;
var r_v: [u64; RN];

fn r_add(v: u64) -> u64 {
    if r_n == RN {
        r_n = r_n - 1;
    }
    r_v[r_n] = v;
    r_n = r_n + 1;
    return 0;
}

fn main() -> u64 {
    if q_push(1, 100) == 0 {
        return 9;
    }
    if q_push(2, 7000) == 0 {
        return 9;
    }
    if q_push(3, 100) != 0 {
        return 9;
    }
    r_add(1);
    let a = q_pop();
    let b = q_pop();
    if q_charge_a(1) == 0 || q_charge_b(1) == 0 || q_charge_c(1) == 0 || q_charge_8() == 0 {
        return 9;
    }
    if a > 2 || b > 2 {
        return 9;
    }
    return a + b;
}
