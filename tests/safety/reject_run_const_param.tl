// A parameter that shadows a const syscall number shadows it in the whole
// body: syscall6(KN, ...) below is whatever the caller passes (brk, 12),
// not getpid, and a @run function may not allocate, so the build fails
// with 61, and the parameter itself now fails first with 117.
var acc: u64;
const KN = 39;

@run fn tick(KN: u64) -> u64 {
    acc = acc ^ syscall6(KN, 0, 0, 0, 0, 0, 0);
    return acc;
}

fn main() -> u64 {
    return tick(12);
}
// Raw syscalls are unproven in checked code (65); @run applies either way.
@legacy;
