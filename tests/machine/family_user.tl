// The second file of a two-file build after shared_once.tl (scripts/test.sh,
// tests/machine): runs to exit 0. A machine does not turn on the
// kind-family check (160), so this file's DL_ family, compared with ==,
// builds as it would without the shared machine.
const DL_A = 1;
const DL_B = 2;
const DL_C = 3;
fn fu_kind(k: u64) -> u64 {
    if k == DL_B {
        return 1;
    }
    return 0;
}
fn main() -> u64 {
    rt_once = Once.Ready;
    if rt_once != Once.Ready {
        return 1;
    }
    if fu_kind(DL_B) != 1 || fu_kind(DL_C) != 0 {
        return 2;
    }
    return 0;
}
@legacy;
