// Runs: exit 0. A fork's child branch ("if pid == 0 { ... }", pid a
// fork's result, the block ending in a call that never returns, with no
// return, break or continue) stores the child's copy of a place: what it
// stores, itself or through a callee only it calls, is not in the
// function's stored-state summary, so the parent's known states after
// the call stay its own.
machine Role {
    None, Lead = 1, Work = 2;
    None -> Lead | Work;
}
var role: Role;
fn child_run() -> u64 {
    if role == Role.None {
        role = Role.Work;
    }
    return 0;
}
fn spawn(k: u64) -> u64 {
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        if role == Role.None {
            role = Role.Work;
        }
        child_run();
        exit(k);
    }
    return pid;
}
fn main() -> u64 {
    if role != Role.None {
        return 1;
    }
    let pid = spawn(0);
    // spawn leaves role None in the parent: None -> Lead
    role = Role.Lead;
    syscall6(61, pid, 0, 0, 0, 0, 0);
    return 0;
}
@legacy;
