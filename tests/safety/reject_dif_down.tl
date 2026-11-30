// A difference fact moved by a down-step: n <= off + 7, then off goes
// down by 4, so n <= off + 11 and an 8-entry table indexed by n - off can
// overflow.
// Expected: tl0c: error 65 line 15 (t[n - off])
var t: [u64; 8];

@total fn f(n: u64, off: u64) -> u64 {
    if off > n || off < 4 {
        return 0;
    }
    if n - off >= 8 {
        return 0;
    }
    off = off - 4;
    return t[n - off];
}

fn main() -> u64 { return f(20, 15) & 1; }
