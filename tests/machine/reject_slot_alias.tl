// tl0c: error 262 line 14. tab[j] may be tab[i]: after the store into tab[j] slot i may be Idle.
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
var tab: [Phase; 8];
fn seal(i: u64, j: u64) -> u64 {
    if i < 8 && j < 8 && tab[i] == Phase.Building {
        if tab[j] == Phase.Building {
            tab[j] = Phase.Idle;
        }
        tab[i] = Phase.Sealed;
    }
    return 0;
}
fn main() -> u64 {
    return seal(1, 1);
}
@legacy;
