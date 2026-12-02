// tl0c: error 261 line 18. A place given a place of another machine: not one of its states (stored values keep their machine).
machine Role {
    None, Adm;
    None -> Adm;
    Adm -> None;
}
machine Mode {
    Off, On;
    Off -> On;
    On -> Off;
}
var role: Role;
var mode: Mode;
fn main() -> u64 {
    if role != Role.None {
        return 1;
    }
    role = mode;
    return 0;
}
@legacy;
