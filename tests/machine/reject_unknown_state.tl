// tl0c: error 260 line 5. A line names a state the machine does not have.
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Seald;
}
fn main() -> u64 {
    return 0;
}
@legacy;
