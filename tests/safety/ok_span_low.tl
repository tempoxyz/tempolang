// A lower-bound span offset: p + i - K with K <= i and i <= n known reads
// K bytes of an n-byte span at p (region.tl rg_sub_rel): the + stays in
// p's span, the - stays at or above p, and n - (i - K) >= K bytes are
// left. words is mem_copy's word loop (i from 8 in steps of 8 under
// i <= n, then its byte tail); back reads the last byte below a strict
// cursor; rev puts the offset first.
// Expected: builds and checks clean. Runs: exit 42.
@total @span(dst, n, src, n) @pre(n <= 67108864) fn words(dst: u64, src: u64, n: u64) -> u64 {
    let i = 8;
    if dst <= src || dst >= src + n {
        while i <= n fuel 67108864 {
            let w = load64(src + i - 8);
            store64(dst + i - 8, w);
            i = i + 8;
        }
    }
    i = i - 8;
    while i < n fuel 67108864 {
        store8(dst + i, load8(src + i));
        i = i + 1;
    }
    return 0;
}

@total @span(p, n) @pre(n <= 4096) fn back(p: u64, n: u64) -> u64 {
    let s = 0;
    let i = 1;
    while i <= n fuel 4096 {
        s = s ^ load8(p + i - 1);
        i = i + 1;
    }
    return s;
}

@total @span(p, n) @pre(n <= 4096) fn rev(p: u64, n: u64) -> u64 {
    let s = 0;
    let i = 4;
    while i < n fuel 4096 {
        s = s ^ load32(i + p - 4);
        i = i + 4;
    }
    return s;
}

var a: [u8; 64];
var b: [u8; 64];

fn main() -> u64 {
    store8(bufaddr(a) + 3, 40);
    store8(bufaddr(a) + 42, 2);
    words(bufaddr(b), bufaddr(a), 43);
    return (back(bufaddr(b), 43) & 255) ^ (rev(bufaddr(b), 0) & 0);
}
