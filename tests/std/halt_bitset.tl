// std::bitset: a bit past 64 * n halts with STD_BITSET_BAD. Exits: 73
use std::bitset;

var b: [u64; 2];

fn main() -> u64 {
    std_bitset_set(b, 2, 128);
    return 0;
}
