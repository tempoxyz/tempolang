// expect: exit 42
// A @total function with a loop, over the 128 tokens a body is inlined
// within anywhere, that main calls twice outside any loop is inlined at
// both calls (tl0c/gen.tl il_hot): each copy runs its own loop and
// returns its own sum, 21 and 21.
@total fn tri(n: u64) -> u64 {
    let i = 0;
    let s = 0;
    let x = 0;
    let y = 0;
    while i < n && i < 100 fuel 100 {
        s = wadd(s, i);
        x = wadd(x ^ (s << 3), i * 3) & 0xFFFF;
        y = wadd(y ^ (x >> 2), (s & 7) * 5) & 0xFFFF;
        x = (x ^ y) & 0xFF;
        y = wadd(y, x) & 0xFFF;
        i = i + 1;
    }
    if (x ^ y ^ x ^ y) != 0 {
        return wadd(s, 1);
    }
    if wadd(x, y) == 0xFFFFFFFF {
        return wadd(s, 2);
    }
    return s;
}

fn main() -> u64 {
    let a = tri(wadd(argc(), 6));
    let b = tri(7);
    return wadd(a, b);
}
