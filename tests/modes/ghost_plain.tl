// Runs: exit 0
// tests/modes/ok_ghost.tl without its ghosts: the same bytes.
// d's first n bytes get v; cap bounds n for the proofs only.
fn fill(d: u64, n: u64, v: u64) -> u64 {
    let i = 0;
    while i < n fuel 4096 {
        store8(d + i, v);
        i = i + 1;
    }
    return n;
}

fn main() -> u64 {
    let b = arena_alloc(64);
    let n = 16;
    fill(b, n, 7);
    fill(b + 16, 8, 1);
    if load8(b + 15) != 7 || load8(b + 16) != 1 {
        return 1;
    }
    return 0;
}
@legacy;
