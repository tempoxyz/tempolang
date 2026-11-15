// A let that shadows a const: the loop steps i by the local K = 1000, not
// the const K = 1, so the fuel cap (3 passes) bounds i by 3000, and a[i]
// is out of range (the add itself is unproven too). The step's constant is read where it is used, so the
// shadowing local counts.
// Expected: tl0c: error 65 line 13
const K = 1;
var a: [u64; 8];
fn f() -> u64 {
let K = 1000;
let i = 0;
let s = 0;
while s < 3 fuel 3 {
i = i + K;
s = s + 1;
}
return a[i];
}
@trusted("harness") fn main() -> u64 {
return f();
}
