// expect: exit 0
// Bare expression statements compile and throw their value away.
fn f(x: u64) -> u64 {
    1512;
    x;
    (x + 1);
    return 0;
}
fn main() -> u64 {
    1512;
    f(1);
    return f(2);
}
@legacy;
