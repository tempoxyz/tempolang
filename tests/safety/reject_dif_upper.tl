// A difference fact's bound: on exit n - off < 8 gives n - off <= 7, not
// less, so a 7-entry table indexed by it can overflow.
// Expected: tl0c: error 65 line 13 (t[n - off])
var buf: [u8; 64];
var t: [u64; 7];

@total @span(src, n) fn f(src: u64, n: u64) -> u64 {
    let off = 0;
    while n - off >= 8 fuel 17592186044416 {
        off = off + 8;
    }
    let r = n - off;
    return t[r];
}

fn main() -> u64 { return f(bufaddr(buf), 40) & 1; }
