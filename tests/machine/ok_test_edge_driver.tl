// Runs: exit 0. A test-only edge is legal in a function that is
// @trusted("test driver..."), the reason the repository's test drivers
// give, though the file is not marked test-only.
machine Role {
    None, Adm = 1, Work = 2;
    None -> Adm | Work;
    Adm -> Work;
    * -> None test;
}
var role: Role;
@trusted("test driver: plays every role in one process") fn role_reset() -> u64 {
    role = Role.None;
    return 0;
}
fn main() -> u64 {
    if role != Role.None {
        return 1;
    }
    role = Role.Adm;
    role = Role.Work;
    role_reset();
    if role != Role.None {
        return 1;
    }
    return 0;
}
@legacy;
