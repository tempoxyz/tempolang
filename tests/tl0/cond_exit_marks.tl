// expect: exit 0
// if a >= C || b >= D { return ...; } leaves a < C and b < D after it
// (gen.tl t0_or_exit_marks), with C a constant chain: a[a] needs no check.
const N = 8;
var t: [u64; 8];
fn get(a: u64, b: u64) -> u64 {
    if a >= N - 0 || b >= 2 + 2 {
        return 99;
    }
    return t[a] + b;
}
fn main() -> u64 {
    t[7] = 5;
    if get(7, 3) != 8 || get(8, 0) != 99 || get(0, 4) != 99 {
        return 1;
    }
    return 0;
}
