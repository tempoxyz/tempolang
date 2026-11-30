// tl0c: error 260 line 3. A state declared twice.
machine Phase {
    Idle, Building, Idle;
    Idle -> Building;
}
fn main() -> u64 {
    return 0;
}
@legacy;
