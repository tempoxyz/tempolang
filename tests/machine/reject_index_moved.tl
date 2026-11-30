// tl0c: error 262 line 13. The index is reassigned between the guard and the store: tab[i] is another slot.
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
var tab: [Phase; 8];
fn seal(i: u64, j: u64) -> u64 {
    if i < 8 && tab[i] == Phase.Building {
        i = j;
        if i < 8 {
            tab[i] = Phase.Sealed;
        }
    }
    return 0;
}
fn main() -> u64 {
    return seal(1, 2);
}
@legacy;
