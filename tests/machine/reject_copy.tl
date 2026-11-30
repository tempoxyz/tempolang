// tl0c: error 263 line 10. A place copied into a let: a decision made on it later reads a stale state.
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
var pp_phase: Phase;
fn main() -> u64 {
    let p = pp_phase;
    if p == Phase.Idle {
        return 1;
    }
    return 0;
}
@legacy;
