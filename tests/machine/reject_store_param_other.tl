// tl0c: error 261 line 15. A place given a parameter of another machine: not one of its states.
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
fn role_set(x: Mode) -> u64 {
    if x == Mode.On {
        role = x;
    }
    return 0;
}
fn main() -> u64 {
    return role_set(Mode.On);
}
@legacy;
