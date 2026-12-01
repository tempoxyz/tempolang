// tl0c: error 262 line 14. A place given a parameter of its machine: x may hold None, and role (None on entry) has no edge to None, so the store is checked from every state x may hold.
machine Role {
    None, Adm = 1, Work = 2, Own = 3;
    None -> Adm | Work | Own;
    Adm -> None;
    Work -> None;
}
var role: Role;
@state(role, Role.None)
fn role_set(x: Role) -> u64 {
    if x == Role.Own {
        return 1;
    }
    role = x;
    return 0;
}
fn main() -> u64 {
    return role_set(Role.Adm);
}
@legacy;
