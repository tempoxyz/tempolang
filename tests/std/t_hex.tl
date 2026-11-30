// std::hex unit test: exit 0, or the failing check's number.
use std::hex;

var hs: [u8; 16] = "00ff7Aa9";
var bad: [u8; 16] = "0g";
var dst: [u8; 16];
var enc: [u8; 16];

fn main() -> u64 {
    if std_hex_val('0') != 0 || std_hex_val('9') != 9 || std_hex_val('a') != 10 || std_hex_val('F') != 15 { return 1; }
    if std_hex_val('g') != 16 || std_hex_val('/') != 16 || std_hex_val(':') != 16 || std_hex_val('@') != 16 { return 2; }
    if std_hex_digit(0) != '0' || std_hex_digit(10) != 'a' || std_hex_digit(31) != 'f' { return 3; }
    if std_hex_decode(dst, 16, hs, 8) != 4 { return 4; }
    if dst[0] != 0 || dst[1] != 255 || dst[2] != 0x7a || dst[3] != 0xa9 { return 5; }
    if std_hex_decode(dst, 16, hs, 7) != STD_HEX_BAD { return 6; }
    if std_hex_decode(dst, 16, bad, 2) != STD_HEX_BAD { return 7; }
    if std_hex_decode(dst, 3, hs, 8) != STD_HEX_BAD { return 8; }
    if std_hex_encode(enc, 16, dst, 4) != 8 { return 9; }
    if enc[0] != '0' || enc[2] != 'f' || enc[4] != '7' || enc[5] != 'a' || enc[7] != '9' { return 10; }
    if std_hex_encode(enc, 7, dst, 4) != STD_HEX_BAD { return 11; }
    if std_hex_decode(dst, 16, hs, 0) != 0 { return 12; }
    return 0;
}
