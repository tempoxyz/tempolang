// tl0c: error 262 line 13. Sealed from Idle: the place may still be Idle, which has no edge to Sealed.
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
var pp_phase: Phase;
fn pp_seal() -> u64 {
    if pp_phase == Phase.Sealed {
        return 1;
    }
    pp_phase = Phase.Sealed;
    return 0;
}
fn main() -> u64 {
    return pp_seal();
}
@legacy;
