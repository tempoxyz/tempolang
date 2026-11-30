// u's address escapes (bufaddr), so a raw store can change a cell behind
// its indexed uses: u gets no summary, the zeroing loop proves nothing,
// and 10 - u[1] is not proven (it is 10 - 200): tl0c: error 65 line 14.
var u: [u8; 16];

fn acc() -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        u[i] = 0;
        i = i + 1;
    }
    let p = bufaddr(u);
    store8(p + 1, 200);
    return 10 - u[1];
}

fn main() -> u64 {
    return acc();
}
