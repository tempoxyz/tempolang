// Runs: exit 0. Byte-identical (src-tl/tests/units.run checks both ELFs'
// sha256) to ok_bytes_flag.tl, the same program with the phase as a u64
// flag: a machine is types only, its states the flag's numbers.
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
var pp_phase: Phase;
fn pp_begin() -> u64 {
    if pp_phase != Phase.Idle {
        return 1;
    }
    pp_phase = Phase.Building;
    return 0;
}
fn pp_seal(n: u64) -> u64 {
    if pp_phase == Phase.Building && n < 100 {
        pp_phase = Phase.Sealed;
        return 0;
    }
    if pp_phase == Phase.Building {
        pp_phase = Phase.Idle;
    }
    return 1;
}
fn pp_next() -> u64 {
    // its last arm is a plain else, as the flag's chain has it
    match pp_phase {
        Phase.Sealed => {
            pp_phase = Phase.Idle;
            return 2;
        }
        Phase.Building => {
            return 1;
        }
        Phase.Idle => {
            return 0;
        }
    }
}
fn main() -> u64 {
    if pp_begin() != 0 {
        return 1;
    }
    if pp_seal(7) != 0 {
        return 2;
    }
    if pp_next() != 2 {
        return 3;
    }
    return 0;
}
@legacy;
