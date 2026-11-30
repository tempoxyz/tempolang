// tl0c: error 262 line 18. The guard is stale past a call that may store the place: pp_abort may have set it Idle.
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
var pp_phase: Phase;
fn pp_abort() -> u64 {
    if pp_phase == Phase.Building {
        pp_phase = Phase.Idle;
    }
    return 0;
}
fn pp_seal() -> u64 {
    if pp_phase == Phase.Building {
        pp_abort();
        pp_phase = Phase.Sealed;
    }
    return 0;
}
fn main() -> u64 {
    return pp_seal();
}
@legacy;
