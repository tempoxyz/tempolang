// Runs: exit 0. A block builder's phase as a machine (tl0c/machine.tl):
// a global flag, its guards (==, !=, a match, an early return), a call
// that may store it, and a reset from every state.
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
machine Conn {
    Free, Dialing, Live;
    Free -> Dialing;
    Dialing -> Live;
    Live -> Live;
    * -> Free;
}
var pp_phase: Phase;
var pp_n: u64;
fn pp_begin() -> u64 {
    if pp_phase != Phase.Idle {
        return 1;
    }
    pp_phase = Phase.Building;
    return 0;
}
fn pp_seal() -> u64 {
    if pp_phase == Phase.Building && pp_n < 100 {
        pp_phase = Phase.Sealed;
        return 0;
    }
    return 1;
}
fn pp_abort() -> u64 {
    match pp_phase {
        Phase.Idle => {
            return 0;
        }
        Phase.Building => {
            pp_phase = Phase.Idle;
        }
        Phase.Sealed => {
            pp_phase = Phase.Idle;
        }
    }
    return 1;
}
fn pp_step() -> u64 {
    if pp_phase == Phase.Sealed {
        pp_phase = Phase.Idle;
    } else if pp_phase == Phase.Idle {
        pp_phase = Phase.Building;
    }
    return 0;
}
fn pp_run() -> u64 {
    if pp_begin() != 0 {
        return 1;
    }
    // pp_begin may have stored pp_phase: every state again
    if pp_phase == Phase.Building {
        pp_phase = Phase.Sealed;
    }
    return 0;
}
// One machine per slot, guarded by the slot's index.
var cs: [Conn; 8];
fn c_dial(i: u64) -> u64 {
    if i >= 8 {
        return 1;
    }
    if cs[i] != Conn.Free {
        return 1;
    }
    cs[i] = Conn.Dialing;
    return 0;
}
fn c_up(i: u64) -> u64 {
    if i < 8 && cs[i] == Conn.Dialing {
        cs[i] = Conn.Live;
        cs[i] = Conn.Live;
    }
    return 0;
}
fn c_drop_all() -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        cs[i] = Conn.Free;
        i = i + 1;
    }
    return 0;
}
// A local machine.
fn local_walk(n: u64) -> u64 {
    let s: Conn = Conn.Free;
    s = Conn.Dialing;
    if n > 3 {
        s = Conn.Live;
    }
    // Dialing or Live here: both may go back to Free
    s = Conn.Free;
    if s == Conn.Free {
        return 0;
    }
    return 1;
}
fn main() -> u64 {
    if pp_begin() != 0 || pp_seal() != 0 {
        return 2;
    }
    pp_abort();
    pp_run();
    pp_step();
    c_dial(3);
    c_up(3);
    if cs[3] != Conn.Live {
        return 3;
    }
    c_drop_all();
    if local_walk(5) != 0 {
        return 4;
    }
    return 0;
}
@legacy;
