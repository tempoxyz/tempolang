// Runs: exit 0. ok_bytes_machine.tl with its machine written as the
// implicit u64 flag it stands for (0 idle, 1 building, 2 sealed): the two
// ELFs are byte-identical (src-tl/tests/units.run).
var pp_phase: u64;
fn pp_begin() -> u64 {
    if pp_phase != 0 {
        return 1;
    }
    pp_phase = 1;
    return 0;
}
fn pp_seal(n: u64) -> u64 {
    if pp_phase == 1 && n < 100 {
        pp_phase = 2;
        return 0;
    }
    if pp_phase == 1 {
        pp_phase = 0;
    }
    return 1;
}
fn pp_next() -> u64 {
    if pp_phase == 2 {
        pp_phase = 0;
        return 2;
    } else if pp_phase == 1 {
        return 1;
    } else {
        return 0;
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
