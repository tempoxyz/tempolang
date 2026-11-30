// tl0c: error 261 line 11. A cast Phase(x) is no state: the checker cannot tell which.
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
var pp_phase: Phase;
fn set(x: u64) -> u64 {
    if pp_phase == Phase.Idle {
        pp_phase = Phase(x);
    }
    return 0;
}
fn main() -> u64 {
    return set(1);
}
@legacy;
