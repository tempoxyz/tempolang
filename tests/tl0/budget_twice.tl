// expect: error error 60
@budget(us_per_tx = 2, stage = s) @budget(us_per_tx = 3, stage = s) fn f() -> u64 { return 0; }
fn main() -> u64 { return 0; }
