// tl0c: error 262 line 11. A slot given another place of its machine takes that place's states: pp_phase may hold any state here, and Idle has no edge to Idle.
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
