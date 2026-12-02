// expect: exit 7
// @kinds in a build's first file: tl0c/enum.tl counts files from 0
// (en_file_at), so the marker is kept there rather than an internal error.
@kinds("a test: compares its K_ kinds as numbers");
enum Halt { None, Revert, }
const K_A = 1;
const K_B = 2;
const K_C = 3;
fn main() -> u64 {
    let k = K_B;
    if k == K_B {
        return 7;
    }
    return 0;
}
