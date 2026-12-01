// sched_yield (24) returns 0 and changes no memory: only when the process
// runs again changes, so a spin that yields is deterministic.
@deterministic;
var flag: u64;
fn wait_flag() -> u64 {
    let i = 0;
    while flag == 0 && i < 8 fuel 8 {
        syscall6(24, 0, 0, 0, 0, 0, 0);
        i = i + 1;
    }
    return i;
}
fn main() -> u64 { flag = 1; return wait_flag() & 0; }
@legacy;
