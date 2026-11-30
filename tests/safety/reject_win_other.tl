// ok_loop_steps.tl's cpf with its guard on the source's window only: o and
// n are checked against sn, not cap, so buf + o need not have n bytes
// (error 65 line 17).
@span(dst, n, src, n) fn cpy(dst: u64, src: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 64 {
        store8(dst + i, load8(src + i));
        i = i + 1;
    }
    return 0;
}

@span(buf, cap, src, sn) fn cpf(buf: u64, cap: u64, o: u64, src: u64, sn: u64, n: u64) -> u64 {
    if o > sn || n > sn - o {
        exit(3);
    }
    return cpy(buf + o, src + o, n);
}

var xa: [u8; 8];
var xb: [u8; 32];

fn main() -> u64 {
    return cpf(bufaddr(xa), 8, 4, bufaddr(xb), 32, 8) + 42;
}
