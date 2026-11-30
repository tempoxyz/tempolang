// Rounding down by more than was added: (a + 31) & ~63 can be 32 bytes
// below a, outside the array.
// Expected: tl0c: error 65 line 8 (the store8)
var blk: [u8; 160];

@total fn f() -> u64 {
    let c = (bufaddr(blk) + 31) & 18446744073709551552;
    store8(c + 1, 1);
    return 0;
}

fn main() -> u64 { return f(); }
