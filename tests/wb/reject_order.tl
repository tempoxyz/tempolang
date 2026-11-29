// A let is seen only by the statements after it.
// tl0c: rejects
fn main() -> u64 {
    let a = b;
    let b = 1;
    return a;
}
