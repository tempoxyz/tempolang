// tl0c: error 263 line 10. A place returned from a function of type u64: the caller holds a number, a copy outside the machine (a function of the machine's type may return it: ok_return_place).
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
var pp_phase: Phase;
fn pp_get() -> u64 {
    return pp_phase;
}
fn main() -> u64 {
    return pp_get();
}
@legacy;
