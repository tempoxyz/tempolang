// K is a parameter that may exceed i's lower bound.
// Expected: tl0c: error 65 line 6 (the load8)
@total @span(src, n) @pre(n <= 4096 && k <= 16) fn sum(src: u64, n: u64, k: u64) -> u64 {
    let s = 0; let i = 8;
    while i <= n fuel 4096 {
        s = s ^ load8(src + i - k);
        i = i + 8;
    }
    return s;
}

fn main() -> u64 { return 0; }
