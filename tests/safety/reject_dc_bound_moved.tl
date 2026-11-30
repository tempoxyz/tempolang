// r shrinks in the body: j <= r does not hold at the head, so r - j may borrow.
// Expected: tl0c: error 65 line 12
@total @pre(n <= 64) fn f(n: u64) -> u64 {
    let acc = 0;
    let k = 0;
    let r = n;
    let j = r;
    while j > 0 && k < 64 fuel 64 {
        k = k + 1;
        j = j - 1;
        r = r / 4;
        acc = acc ^ (r - j);
    }
    return acc;
}

fn main() -> u64 {
    return f(40) & 1;
}
