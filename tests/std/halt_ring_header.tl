// std::ring: a header written by something else (count past the capacity)
// halts with STD_RING_BAD rather than reaching past the block. Exits: 72
use std::ring;

var r: [u64; 4];

fn main() -> u64 {
    std_ring_init(r, 4);
    r[1] = 3;
    return std_ring_peek(r, 4, 0);
}
