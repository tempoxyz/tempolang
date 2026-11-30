// std::bitset unit test.
use std::bitset;

var b: [u64; 4];

fn main() -> u64 {
    std_bitset_set(b, 4, 0);
    std_bitset_set(b, 4, 63);
    std_bitset_set(b, 4, 64);
    std_bitset_set(b, 4, 255);
    if std_bitset_test(b, 4, 0) != 1 || std_bitset_test(b, 4, 1) != 0 || std_bitset_test(b, 4, 255) != 1 { return 1; }
    if std_bitset_count(b, 4) != 4 { return 2; }
    std_bitset_clear(b, 4, 63);
    if std_bitset_test(b, 4, 63) != 0 || std_bitset_count(b, 4) != 3 { return 3; }
    b[2] = 18446744073709551615;
    if std_bitset_count(b, 4) != 67 { return 4; }
    std_bitset_zero(b, 4);
    if std_bitset_count(b, 4) != 0 { return 5; }
    return 0;
}
