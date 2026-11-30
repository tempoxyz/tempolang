// A block cursor: "while n - off >= K" stepping off by K keeps off <= n
// at the loop's head, so the guard's "-" is proven there, the loop's fuel
// is (n - K) / K + 1 trips, and after it n - off < K bounds the tail;
// "let rem = n - off" makes p + off a span of rem bytes.
// Expected: builds and checks clean. Runs: exit 42.
var buf: [u8; 64];
var tail: [u8; 16];

@total @span(p, n) fn blocks(p: u64, n: u64) -> u64 {
    let acc = 0;
    let off = 0;
    while n - off >= 16 fuel 8796093022208 {
        acc = acc ^ load64(p + off + 8);
        off = off + 16;
    }
    let rem = n - off;
    let i = 0;
    while i < rem fuel 16 {
        tail[i] = load8(p + off + i);
        i = i + 1;
    }
    return 4 * rem + (acc & 1) + 2;
}

fn main() -> u64 {
    let k = 0;
    while k < 64 fuel 64 {
        buf[k] = k;
        k = k + 1;
    }
    return blocks(bufaddr(buf), 42);
}
