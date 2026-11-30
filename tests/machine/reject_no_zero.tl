// tl0c: error 260 line 2. No state has value 0, the state of a zero-initialised place.
machine Phase {
    Idle = 1, Building = 2;
    Idle -> Building;
}
var pp_phase: Phase;
fn main() -> u64 {
    return 0;
}
@legacy;
