// A file that declares no wait is not read for raw waits: another module
// attribute (@legacy;) does not opt it in.
// Runs: exit 0
var pf: [u8; 8];

fn rd() -> u64 {
    return syscall6(7, bufaddr(pf), 0, 0, 0, 0, 0) & 0;
}

fn forever() -> u64 {
    return syscall6(7, bufaddr(pf), 0, 18446744073709551615, 0, 0, 0) & 0;
}

fn main() -> u64 {
    let r = rd();
    if r != 0 {
        return forever();
    }
    return 0;
}

@legacy;
