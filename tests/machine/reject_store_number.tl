// tl0c: error 261 line 10. A machine place is given a number, not one of its states.
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
var pp_phase: Phase;
fn main() -> u64 {
    pp_phase = 1;
    return 0;
}
@legacy;
