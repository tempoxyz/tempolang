// std::ring unit test: FIFO order across the wrap, reject and evict policies.
use std::ring;

var r: [u64; 5];

fn main() -> u64 {
    std_ring_init(r, 5);
    if std_ring_push(r, 5, 1) != 1 || std_ring_push(r, 5, 2) != 1 || std_ring_push(r, 5, 3) != 1 { return 1; }
    if std_ring_push(r, 5, 4) != 0 { return 2; }
    if std_ring_len(r, 5) != 3 { return 3; }
    if std_ring_pop(r, 5) != 1 { return 4; }
    if std_ring_push(r, 5, 4) != 1 { return 5; }
    if std_ring_peek(r, 5, 0) != 2 || std_ring_peek(r, 5, 2) != 4 { return 6; }
    if std_ring_push_evict(r, 5, 5) != 1 { return 7; }
    if std_ring_pop(r, 5) != 3 || std_ring_pop(r, 5) != 4 || std_ring_pop(r, 5) != 5 { return 8; }
    if std_ring_len(r, 5) != 0 { return 9; }
    if std_ring_push_evict(r, 5, 6) != 0 { return 10; }
    let i = 0;
    while i < 100 fuel 100 {
        std_ring_push_evict(r, 5, i);
        i = i + 1;
    }
    if std_ring_peek(r, 5, 0) != 97 || std_ring_pop(r, 5) != 97 { return 11; }
    return 0;
}
