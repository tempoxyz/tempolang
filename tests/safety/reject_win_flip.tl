// ok_loop_steps.tl's win with the comparison the wrong way round: "m - off
// > len" false leaves len >= m - off, which bounds nothing, so b + off need
// not have len bytes (error 65 line 9).
@span(b, m, return, len) fn win(b: u64, m: u64, off: u64, len: u64) -> u64 {
    if off > m || m - off > len {
        exit(3);
        return 0;
    }
    return b + off;
}

var xa: [u8; 32];

fn main() -> u64 {
    return load8(win(bufaddr(xa), 32, 30, 8)) + 42;
}
