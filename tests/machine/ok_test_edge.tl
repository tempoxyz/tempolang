// @test_only
// Runs: exit 0. A test-only edge (a line ending "test;") is legal in a
// file whose first line is "// @test_only" (scripts/testonly.sh's mark,
// which every node build refuses): a test driver resets a place the
// machine never takes back.
machine Role {
    None, Adm = 1, Work = 2;
    None -> Adm | Work;
    Adm -> Work;
    * -> None test;
}
var role: Role;
fn main() -> u64 {
    if role != Role.None {
        return 1;
    }
    role = Role.Adm;
    role = Role.Work;
    role = Role.None;
    if role != Role.None {
        return 1;
    }
    return 0;
}
@legacy;
