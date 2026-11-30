// An aligned block past its array: the rounded address may sit 63 bytes
// in, so a 160-byte array keeps only 97 bytes from it and a store at + 97
// can leave it.
// Expected: tl0c: error 65 line 8 (the store8)
var blk: [u8; 160];

@total fn f() -> u64 {
    store8(((bufaddr(blk) + 63) & 18446744073709551552) + 97, 1);
    return 0;
}

fn main() -> u64 { return f(); }
