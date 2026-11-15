// A @run function may pass a const syscall number (getpid, 39) after a
// block that shadowed the const with a let has closed, and before a later
// let shadows it: tl0's lets are block-scoped and sequential, so both uses
// name the const. The checker once treated any let of the name anywhere in
// the function as a shadow and rejected this with 61.
// Runs: exit 7.
var acc: u64;
const KN = 39;

@run fn tick(a: u64) -> u64 {
    acc = 0;
    if a > 3 {
        let KN = 12;
        if a > 5 {
            acc = KN;
        }
    }
    acc = acc ^ syscall6(KN, 0, 0, 0, 0, 0, 0);
    while acc > 0 fuel 1 {
        let KN = 5;
        acc = KN;
        break;
    }
    acc = acc ^ syscall6(KN, 0, 0, 0, 0, 0, 0);
    return a;
}

fn main() -> u64 {
    let i = 0;
    let r = 0;
    while i < 8 fuel 8 {
        r = tick(i);
        i = i + 1;
    }
    return r;
}
// Raw syscalls are unproven in checked code (65); @run applies either way.
@legacy;
