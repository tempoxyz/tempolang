// std::bytes: a 20-byte array passed where std_bytes_cp32 needs 32 bytes
// mapped does not compile in checked code. Rejects: error 65
use std::bytes;

var a: [u8; 32];
var b: [u8; 20];

fn main() -> u64 {
    std_bytes_cp32(a, b);
    return 0;
}
