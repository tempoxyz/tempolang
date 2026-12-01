// Runs: exit 0. A place is given a parameter's or a local's state of its
// own machine: the store is legal when every state the source may hold
// there is reachable by an edge from every state the place may hold, and
// the place then holds the source's states.
machine Role {
    None, Adm = 1, Work = 2, Own = 3;
    None -> Adm | Work | Own;
    Adm -> None;
    Work -> None;
}
var role: Role;
var tab: [Role; 4];
@state(role, Role.None)
fn role_set(x: Role) -> u64 {
    if x == Role.None {
        return 1;
    }
    role = x;
    return 0;
}
fn role_back(i: u64, x: Role) -> u64 {
    if tab[i] != Role.None {
        return 1;
    }
    if x == Role.Adm || x == Role.Work {
        tab[i] = x;
        // tab[i] holds Adm or Work, both with an edge to None
        tab[i] = Role.None;
        let y: Role = x;
        tab[i] = y;
        return 0;
    }
    return 1;
}
fn main() -> u64 {
    if role != Role.None {
        return 1;
    }
    if role_set(Role.Work) != 0 || role != Role.Work {
        return 1;
    }
    if role_back(2, Role.Adm) != 0 || tab[2] != Role.Adm {
        return 1;
    }
    return 0;
}
@legacy;
