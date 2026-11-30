// std::span unit test.
use std::span;

var a: [u8; 64];
var b: [u8; 64];

fn main() -> u64 {
    std_span_fill(a, 64, 7);
    if a[0] != 7 || a[63] != 7 { return 1; }
    a[10] = 9;
    if std_span_find8(a, 64, 9) != 10 { return 2; }
    if std_span_find8(a, 64, 1) != 64 { return 3; }
    if std_span_copy(b, 16, a, 64) != 16 { return 4; }
    if b[10] != 9 || b[16] != 0 { return 5; }
    if std_span_eq(a, 16, b, 16) != 1 { return 6; }
    if std_span_eq(a, 17, b, 17) != 0 { return 7; }
    if std_span_eq(a, 16, b, 15) != 0 { return 8; }
    let r = std_span_split_at(a, 64, 10);
    if r != bufaddr(a) + 10 || a[10] != 9 { return 9; }
    if std_span_split_at(a, 64, 64) != bufaddr(a) + 64 { return 10; }
    return 0;
}
