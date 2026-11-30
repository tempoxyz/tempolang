// A name nothing declares: wb reports it.
// tl0c: rejects
@legacy;
fn main() -> u64 {
    let a = 1;
    return a + b;
}
