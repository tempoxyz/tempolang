// Two functions of one name.
// tl0c: rejects
fn f() -> u64 {
    return 1;
}
fn f() -> u64 {
    return 2;
}
fn main() -> u64 {
    return f();
}
