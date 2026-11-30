// @stage_root before a var: a function attribute (60).
// Expected: tl0c: error 60 line 4
const Q = 4;
@stage_root("loop") var x: u64;

fn main() -> u64 {
    return x;
}
