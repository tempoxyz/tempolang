// tl0c: error 263 line 10. Arithmetic on a place: a number, not a state or a compare with one.
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
var pp_phase: Phase;
fn main() -> u64 {
    let n = pp_phase + 1;
    return n;
}
@legacy;
