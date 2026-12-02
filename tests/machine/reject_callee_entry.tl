// tl0c: error 262 line 10. A callee's own stores are checked from its entry set (every state, without @state), not from what its one caller knows: pp_seal stores Sealed with pp_phase in any state.
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
var pp_phase: Phase;
fn pp_seal() -> u64 {
    pp_phase = Phase.Sealed;
    return 0;
}
fn main() -> u64 {
    if pp_phase == Phase.Building {
        pp_seal();
    }
    return 0;
}
@legacy;
