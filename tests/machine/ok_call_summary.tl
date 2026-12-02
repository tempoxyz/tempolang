// Runs: exit 0. A call leaves the states a place may hold as they were,
// joined with the states the callee may store there, directly or through
// its callees (its stored-state summary): pp_note stores no place, so
// pp_phase stays Building past it; pp_wrap may store only Idle (through
// pp_abort), so past it pp_phase is Sealed or Idle, and both have an
// edge to Building.
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle | Building;
}
var pp_phase: Phase;
var pp_n: u64;
fn pp_note() -> u64 {
    pp_n = pp_n + 1;
    return 0;
}
fn pp_abort() -> u64 {
    if pp_phase == Phase.Building {
        pp_phase = Phase.Idle;
    }
    return 0;
}
fn pp_wrap(n: u64) -> u64 {
    if n == 0 {
        return pp_abort();
    }
    return pp_wrap(n - 1);
}
fn pp_run() -> u64 {
    if pp_phase != Phase.Building {
        return 1;
    }
    pp_note();
    pp_phase = Phase.Sealed;
    pp_wrap(3);
    pp_phase = Phase.Building;
    return 0;
}
fn main() -> u64 {
    if pp_phase == Phase.Idle {
        pp_phase = Phase.Building;
    }
    if pp_run() != 0 || pp_n != 1 || pp_phase != Phase.Building {
        return 1;
    }
    return 0;
}
@legacy;
