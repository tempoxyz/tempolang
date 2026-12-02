// Runs: exit 0. A comparison of a place with a state used as a value: kept
// in a let, returned, passed to a u64 parameter. It is the 0/1 the same
// compare of a u64 flag makes (gen.tl), and it narrows nothing: a decision
// on it later is on what the state was then, as with the flag.
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
var pp_phase: Phase;
var tab: [Phase; 4];
fn both(a: u64, b: u64) -> u64 {
    return a + b;
}
fn idle_and(x: u64) -> u64 {
    return pp_phase == Phase.Idle && x != 0;
}
fn main() -> u64 {
    let idle = pp_phase == Phase.Idle || tab[1] == Phase.Sealed;
    if idle == 0 {
        return 1;
    }
    if idle_and(3) != 1 {
        return 2;
    }
    if both(pp_phase != Phase.Idle, Phase.Idle == tab[2]) != 1 {
        return 3;
    }
    if pp_phase == Phase.Idle {
        pp_phase = Phase.Building;
    }
    if idle_and(3) != 0 || idle != 1 {
        return 4;
    }
    return 0;
}
@legacy;
