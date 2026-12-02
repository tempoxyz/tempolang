// tl0c: error 263 line 10. A place copied into a plain u64 let: the number escapes the machine (arithmetic, u64 parameters), so it is a read as a value. A copy keeps its machine only in an unannotated let or one of its type (ok_copy_local).
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
var pp_phase: Phase;
fn main() -> u64 {
    let p: u64 = pp_phase;
    if p == 0 {
        return 1;
    }
    return 0;
}
@legacy;
