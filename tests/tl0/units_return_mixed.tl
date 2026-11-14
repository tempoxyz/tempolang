// expect: error 113
unit Gas;
unit Timestamp;
fn deadline(t: Timestamp) -> Gas {
    return t + 12;
}
fn main() -> u64 {
    return deadline(1);
}
