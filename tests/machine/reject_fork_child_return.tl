// tl0c: error 262 line 26. A fork's child branch that can return to the caller is not the child's alone: the caller goes on in the child too, so its store is in spawn's summary and role may hold Work after the call.
machine Role {
    None, Lead = 1, Work = 2;
    None -> Lead | Work;
}
var role: Role;
fn spawn(k: u64) -> u64 {
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        if role == Role.None {
            role = Role.Work;
        }
        if k != 0 {
            return 0;
        }
        exit(k);
    }
    return pid;
}
fn main() -> u64 {
    if role != Role.None {
        return 1;
    }
    spawn(0);
    spawn(1);
    role = Role.Lead;
    return 0;
}
@legacy;
