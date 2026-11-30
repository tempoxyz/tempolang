// tl0c: error 263 line 16. A place passed to a function: the callee holds a copy, not the place.
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
var pp_phase: Phase;
fn show(p: Phase) -> u64 {
    if p == Phase.Idle {
        return 0;
    }
    return 1;
}
fn main() -> u64 {
    return show(pp_phase);
}
@legacy;
