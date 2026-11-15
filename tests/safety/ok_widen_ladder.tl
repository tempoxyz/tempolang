// Loop widening with a ladder of body thresholds: t < 20, 40 and 60
// inside while t < 80 give the join six thresholds below the condition's
// (sha1's round loop). Early passes widen by every threshold, the late
// ones by the condition's only, so the ladder can't use up the passes and
// the masked adds keep their bounds. Checks clean with no @legacy.
// Runs: exit 0.
const M32 = 4294967295;
var w: [u64; 80];
var h: [u64; 2];
fn mix() -> u64 {
    let a = h[0] & M32;
    let b = h[1] & M32;
    let t = 0;
    while t < 80 fuel 80 {
        let k = 0;
        if t < 20 {
            k = 1518500249;
        } else if t < 40 {
            k = 1859775393;
        } else if t < 60 {
            k = 2400959708;
        } else {
            k = 3395469782;
        }
        let tmp = (a + b + k + (w[t] & M32)) & M32;
        b = a;
        a = tmp;
        t = t + 1;
    }
    h[0] = (h[0] & M32) + a + b;
    return 0;
}
fn main() -> u64 {
    return mix();
}
