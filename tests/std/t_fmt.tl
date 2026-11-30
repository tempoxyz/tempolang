// std::fmt unit test: prints its expected output (tests/std/t_fmt.out).
use std::fmt;

var b: [u8; 4] = "ab\n";

fn main() -> u64 {
    std_fmt_hex(255, 0);
    put(' ');
    std_fmt_hex(255, 4);
    put(' ');
    std_fmt_hex(18446744073709551615, 2);
    put(' ');
    std_fmt_hex(0, 0);
    put('|');
    std_fmt_dec(42, 5);
    put('|');
    std_fmt_dec(123456, 2);
    put('|');
    std_fmt_hexbytes(b, 3);
    put('|');
    std_fmt_bytes(b, 3);
    flush();
    return 0;
}
