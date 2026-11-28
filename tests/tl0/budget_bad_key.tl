// expect: error error 60
@budget(ms_per_tx = 2, stage = s) fn f() -> u64 { return 0; }
fn main() -> u64 { return 0; }
