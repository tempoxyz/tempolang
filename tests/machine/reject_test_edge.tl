// tl0c: error 262 line 15. A test-only edge outside test code: the file is not marked "// @test_only" and main is not @trusted("test driver..."), so Work has no edge to None.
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
    return 0;
}
@legacy;
