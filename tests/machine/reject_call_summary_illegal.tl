// tl0c: error 262 line 23. pp_close stores Sealed through pp_seal, so past it pp_phase may be Sealed, which has no edge to Sealed.
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
var pp_phase: Phase;
@state(pp_phase, Phase.Building)
fn pp_seal() -> u64 {
    pp_phase = Phase.Sealed;
    return 0;
}
fn pp_close() -> u64 {
    if pp_phase == Phase.Building {
        pp_seal();
    }
    return 0;
}
fn pp_run() -> u64 {
    if pp_phase == Phase.Building {
        pp_close();
        pp_phase = Phase.Sealed;
    }
    return 0;
}
fn main() -> u64 {
    return pp_run();
}
@legacy;
