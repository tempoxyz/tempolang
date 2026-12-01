// Division facts and down cursors: "let w = n / 8;" gives 8 * w <= n and
// n - 8 * w < 8, so p + 8 * i (i < w) reads whole words of an n-byte span,
// "n - 8 * w" is proven with 7 as its high bound (a shift by 8 times it
// stays below 64), and "while j > 8 * w" entered with j = n steps j down
// at most 7 times, each p + j below n. tail is a block absorb's word tail
// (keccak.tl's keccak256): 16-byte blocks, then the rest's words and bytes.
// Expected: builds and checks clean. Runs: exit 17.
var buf: [u8; 64];

@total @span(p, n) @pre(n <= 128) fn words(p: u64, n: u64) -> u64 {
    let w = n / 8;
    let acc = 0;
    let i = 0;
    while i < w fuel 16 {
        acc = acc ^ load64(p + 8 * i);
        i = i + 1;
    }
    let t = 0;
    let j = n;
    while j > 8 * w fuel 7 {
        j = j - 1;
        t = (t << 8) | load8(p + j);
    }
    return acc ^ t ^ (1 << (8 * (n - 8 * w)));
}

@total @span(p, n) fn tail(p: u64, n: u64) -> u64 {
    let acc = 0;
    let off = 0;
    while n - off >= 16 fuel 8796093022208 {
        acc = acc ^ load64(p + off) ^ load64(p + off + 8);
        off = off + 16;
    }
    let rem = n - off;
    let w = rem / 8;
    let i = 0;
    while i < w fuel 1 {
        acc = acc ^ load64(p + off + 8 * i);
        i = i + 1;
    }
    let t = 0;
    let j = rem;
    while j > 8 * w fuel 7 {
        j = j - 1;
        t = t ^ load8(p + off + j);
    }
    return acc ^ t ^ (rem - 8 * w);
}

fn main() -> u64 {
    let k = 0;
    while k < 64 fuel 64 {
        buf[k] = k;
        k = k + 1;
    }
    let a = words(bufaddr(buf), 21);
    let b = tail(bufaddr(buf), 45);
    return (a ^ b) & 255;
}
