// tl0c: error 264 line 18. pp_seal needs pp_phase Building; past the guard's else it may be Idle or Sealed.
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
fn run() -> u64 {
    if pp_phase == Phase.Building {
        return pp_seal();
    }
    return pp_seal();
}
fn main() -> u64 {
    return run();
}
@legacy;
