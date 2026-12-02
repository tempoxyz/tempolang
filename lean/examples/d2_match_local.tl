// A match temporary must not hide a local in arm scope. Both sides return 42.
enum E { A }
fn main() -> u64 {
    let __m18 = 42;
    match E.A { E.A => { return __m18; } }
}
