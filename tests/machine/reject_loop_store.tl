// tl0c: error 262 line 15. A store in a loop: the second round starts in Sealed too (the first round's end comes back to the head), and only Building has an edge to Sealed.
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
var pp_phase: Phase;
fn pp_seal(n: u64) -> u64 {
    if pp_phase != Phase.Building {
        return 1;
    }
    let i = 0;
    while i < n fuel 8 {
        pp_phase = Phase.Sealed;
        i = i + 1;
    }
    return 0;
}
fn main() -> u64 {
    return pp_seal(2);
}
@legacy;
