// An aligned block inside a global array (tl0c/region.tl rg_align_m):
// (a + 63) & ~63 clears the low 6 bits of a + 63, at most 63 lower, so it
// lies in [a, a + 63] and keeps the array's bytes less 63. The stores up to
// byte 96 of a 160-byte array are proven. Runs: exit 42.
var blk: [u8; 160];

@total fn fill() -> u64 {
    let c = (bufaddr(blk) + 63) & 18446744073709551552;
    let i = 0;
    while i < 88 fuel 11 {
        store64(c + i, i);
        i = i + 8;
    }
    store8(c + 96, 42);
    return load8(c + 96);
}

@total fn main() -> u64 {
    return fill();
}
