// expect: error 110
unit Gas;
unit Nonce;
var used: Gas;
fn main() -> u64 {
    let n: Nonce = 3;
    used = n;
    return 0;
}
