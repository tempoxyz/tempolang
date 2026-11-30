// tl0c: error 261 line 11. A slot is given another place's state: a copy, not one of the machine's states.
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
var pp_phase: Phase;
var tab: [Phase; 8];
fn main() -> u64 {
    tab[0] = pp_phase;
    return 0;
}
@legacy;
