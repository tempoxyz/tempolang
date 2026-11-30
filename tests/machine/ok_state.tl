// Runs: exit 0. @state(place, ...) on a function: its body starts with
// the place in those states only, and each call is checked to hold them
// (264 otherwise). A slot's state names the slot's index parameter.
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
var pp_phase: Phase;
var tab: [Phase; 8];
@state(pp_phase, Phase.Building)
fn pp_seal() -> u64 {
    pp_phase = Phase.Sealed;
    return 0;
}
@state(pp_phase, Phase.Building | Phase.Sealed)
fn pp_back() -> u64 {
    pp_phase = Phase.Idle;
    return 0;
}
@state(tab[k], Phase.Idle)
fn tab_open(k: u64) -> u64 {
    if k < 8 {
        tab[k] = Phase.Building;
    }
    return 0;
}
fn run(i: u64) -> u64 {
    if pp_phase == Phase.Idle {
        pp_phase = Phase.Building;
    }
    if pp_phase == Phase.Building {
        pp_seal();
    }
    if pp_phase != Phase.Idle {
        pp_back();
    }
    if i < 8 && tab[i] == Phase.Idle {
        tab_open(i);
    }
    return 0;
}
fn main() -> u64 {
    run(2);
    if pp_phase != Phase.Idle || tab[2] != Phase.Building {
        return 1;
    }
    return 0;
}
@legacy;
