// wb's for-in rules (src-tl/wb/lang/tl0.ds): every range form wb
// desugars, with continue (stepping the variable) and break, nested, and
// compound assignments. tests/wb/run.sh compiles wb's desugaring and
// tl0c's own reading of this file, which must be the same ELF.
// Runs: exit 0.
const N = 6;
const K = 3;
var g: u64;
fn sum(n: u64) -> u64 {
    let s = 0;
    for i in 0..n fuel 64 {
        s += i;
    }
    return s;
}
fn main() -> u64 {
    let t = 0;
    for i in 0..N {
        if i == 2 {
            continue;
        }
        if i == 5 {
            break;
        }
        t += i;
        for j in 1..=K {
            if j == 2 {
                continue;
            }
            g += j;
        }
    }
    for k in 2..5 fuel 3 {
        t += k;
    }
    for m in 0..4 {
        t <<= 1;
    }
    let w = 0;
    for v in 1..=4 {
        let x = 0;
        while x < 2 fuel 2 {
            x += 1;
            if x == 1 {
                continue;
            }
            w += v;
        }
    }
    if t != 272 || g != 16 || sum(4) != 6 || w != 10 {
        return 1;
    }
    return 0;
}
#![legacy]
