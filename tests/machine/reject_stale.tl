// tl0c: error 262 line 12. A comparison kept in a let is a 0/1 number: it narrows nothing, so a store made on it later is checked from every state the place may hold (Building and Sealed have no edge to Building).
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
var pp_phase: Phase;
fn main() -> u64 {
    let idle = pp_phase == Phase.Idle;
    if idle == 1 {
        pp_phase = Phase.Building;
    }
    return 0;
}
@legacy;
