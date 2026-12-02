// Division-tail spans (tl0c/region.tl rg_dvtail_ok): q == m / K
// (safety.tl sf_dv_let) leaves m - K * q bytes past the q whole K-byte
// blocks of a span of m bytes, so (p + K * q, m - K * q) is a span of p;
// either with q * K (crypto/sha256.tl
// sha256_update's tail).
// Runs: exit 42
const SPAN_MAX = 140737488355328;

@total @span(p, n) fn sum8(p: u64, n: u64) -> u64 {
    let s = 0;
    let i = 0;
    while i < n fuel SPAN_MAX {
        s = s ^ load8(p + i);
        i = i + 1;
    }
    return s;
}

@total @span(p, m) fn tail(p: u64, m: u64) -> u64 {
    let q = m / 64;
    return sum8(p + 64 * q, m - 64 * q);
}

@total @span(p, m) fn tail2(p: u64, m: u64) -> u64 {
    let q = m / 32;
    return sum8(p + q * 32, m - q * 32);
}

// p + k a span of r == len - k bytes (region.tl rg_add), its tail.
@total @span(a, len) fn rest(a: u64, len: u64, k: u64) -> u64 {
    if k > len { return 0; }
    let r = len - k;
    let p = a + k;
    let nb = r / 16;
    return sum8(p + 16 * nb, r - 16 * nb);
}

var a: [u8; 80];

fn main() -> u64 {
    store8(bufaddr(a) + 70, 40);
    store8(bufaddr(a) + 76, 2);
    return tail(bufaddr(a), 72) ^ tail2(bufaddr(a), 72) ^ rest(bufaddr(a), 80, 5);
}
