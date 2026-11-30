// std::ring: std_ring_push is @must, so dropping its full answer does not
// compile. Rejects: error 64
use std::ring;

var r: [u64; 4];

fn main() -> u64 {
    std_ring_init(r, 4);
    std_ring_push(r, 4, 1);
    return 0;
}
