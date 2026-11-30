// std::mem, std::rlp and std::io are existing shared files (src-tl/std/MODULES):
// one use links lib/mem.tl, rlp.tl and sys.tl.
use std::{mem, rlp, io};

var w: [u8; 16];

fn main() -> u64 {
    mem_put_be64(w, 0x0102030405060708);
    if mem_get_be64(w) != 0x0102030405060708 { return 1; }
    if rlp_be_len(256) != 2 { return 2; }
    if sys_close(1000000) == 0 { return 3; }
    return 0;
}
