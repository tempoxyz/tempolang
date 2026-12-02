// Exact-difference fit spans (tl0c/region.tl rg_fitspan_ok): "let k = m - f"
// computed m - f without a borrow, so f == m - k, and n <= k (or n == k)
// gives f + n <= m: p + f has n bytes when p has m, the top-up of
// min(m - f, len) bytes into a partial block (crypto/sha256.tl
// sha256_update).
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

@total @span(p, m) fn top(p: u64, m: u64, f: u64, len: u64) -> u64 {
    if f > m { return 0; }
    let k = m - f;
    if len < k {
        return sum8(p + f, len);
    }
    return sum8(p + f, k);
}

// The same with a local m under a buffer's bytes, and n <= w known.
var blk: [u8; 64];

@total fn top64(f0: u64, n: u64) -> u64 {
    let b = bufaddr(blk);
    let f = f0 & 63;
    let m = 64;
    if f > m { return 0; }
    let k = m - f;
    if n <= k {
        return sum8(b + f, n);
    }
    return 0;
}

var a: [u8; 16];

fn main() -> u64 {
    store8(bufaddr(a) + 5, 40);
    store8(bufaddr(blk) + 7, 2);
    return top(bufaddr(a), 16, 5, 1) ^ top64(7, 1);
}
