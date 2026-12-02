// tl0c: error 263 line 16. A place passed to a parameter that is not of its machine's type: the callee holds a number, a copy that the next store makes stale (lending needs a parameter of the machine's type, never stored).
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
var pp_phase: Phase;
fn show(p: u64) -> u64 {
    if p == 0 {
        return 0;
    }
    return 1;
}
fn main() -> u64 {
    return show(pp_phase);
}
@legacy;
