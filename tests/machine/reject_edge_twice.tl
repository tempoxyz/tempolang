// tl0c: error 260 line 5. The same edge declared twice.
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle | Sealed;
}
fn main() -> u64 {
    return 0;
}
@legacy;
