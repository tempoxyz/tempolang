// std::ring: popping an empty ring halts with STD_RING_BAD. Exits: 72
use std::ring;

var r: [u64; 4];

fn main() -> u64 {
    std_ring_init(r, 4);
    return std_ring_pop(r, 4);
}
