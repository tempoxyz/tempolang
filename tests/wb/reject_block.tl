// A let in a block is not seen after the block.
// tl0c: rejects
fn main() -> u64 {
    if 1 == 1 {
        let c = 2;
    }
    return c;
}
