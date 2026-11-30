// std::bytes unit test (tests/std/run.sh): exit 0, or the failing check's number.
use std::bytes;

var a: [u8; 32];
var b: [u8; 32];
var c: [u8; 32];

fn main() -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        a[i] = i + 1;
        i = i + 1;
    }
    if std_bytes_is_zero32(b) != 1 { return 1; }
    if std_bytes_is_zero32(a) != 0 { return 2; }
    std_bytes_cp32(b, a);
    if std_bytes_eq32(a, b) != 1 { return 3; }
    b[31] = 0;
    if std_bytes_eq32(a, b) != 0 { return 4; }
    std_bytes_zero32(b);
    if std_bytes_is_zero32(b) != 1 { return 5; }
    std_bytes_cp20(c, a);
    if c[0] != 1 || c[19] != 20 || c[20] != 0 { return 6; }
    if std_bytes_be64(a) != 0x0102030405060708 { return 7; }
    if std_bytes_put_be64(c, 0x1122334455667788) != 8 { return 8; }
    if c[0] != 0x11 || c[7] != 0x88 || c[8] != 9 { return 9; }
    b[0] = 1;
    if std_bytes_is_zero32(b) != 0 { return 10; }
    return 0;
}
