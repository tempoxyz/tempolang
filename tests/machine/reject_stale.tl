// tl0c: error 263 line 10. A comparison kept in a let is a copy of the state: the store below makes it stale.
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
var pp_phase: Phase;
fn main() -> u64 {
    let building = pp_phase == Phase.Building;
    if pp_phase == Phase.Idle {
        pp_phase = Phase.Building;
    }
    if building {
        return 1;
    }
    return 0;
}
@legacy;
