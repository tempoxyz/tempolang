// std::u256 unit test: carries, borrows, comparison, aliasing.
use std::{u256, bytes};

var x: [u8; 32];
var y: [u8; 32];
var z: [u8; 32];

fn main() -> u64 {
    std_u256_set64(x, 18446744073709551615);
    std_u256_set64(y, 1);
    if std_u256_add(z, x, y) != 0 { return 1; }
    if load64(bufaddr(z)) != 0 || load64(bufaddr(z) + 8) != 1 { return 2; }
    // all ones + 1 = 0, carry 1
    let i = 0;
    while i < 32 fuel 32 {
        x[i] = 255;
        i = i + 1;
    }
    if std_u256_add(z, x, y) != 1 { return 3; }
    if std_bytes_is_zero32(z) != 1 { return 4; }
    // 0 - 1 = all ones, borrow 1
    if std_u256_sub(z, z, y) != 1 { return 5; }
    if std_bytes_eq32(z, x) != 1 { return 6; }
    // (a + b) - b == a with carry == borrow
    std_u256_set64(x, 12345);
    x[17] = 9;
    std_u256_set64(y, 999);
    y[31] = 200;
    let c = std_u256_add(z, x, y);
    let w = std_u256_sub(z, z, y);
    if c != w || std_bytes_eq32(z, x) != 1 { return 7; }
    if std_u256_cmp(x, y) != 0 || std_u256_cmp(y, x) != 2 || std_u256_cmp(x, x) != 1 { return 8; }
    // aliasing: d == a == b
    std_u256_set64(z, 7);
    std_u256_add(z, z, z);
    if load64(bufaddr(z)) != 14 { return 9; }
    return 0;
}
