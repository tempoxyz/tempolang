// @input: a run-phase entry (beside @run or @run(report)) where bytes from
// outside the process enter. check0 says "input" after "run" on every
// function it reaches, and every runalloc and lazy line ends with the
// size class of what the site allocates per call: fixed for a constant
// expression or a size proven at most 2^32 (a const, a guard, a parameter
// under @pre, a wrapper only ever called with such sizes), input for any
// other (the request's own length here). scripts/meter.d/input_growth.sh
// counts the functions an @input entry reaches with a size-input site.
// Runs: exit 6.
var buf: u64;
var cap: u64;
var tot: u64;
const K = 64;

// a constant expression: fixed
fn konst() -> u64 {
    return arena_alloc(K * 8 + 16);
}

// a parameter under @pre: fixed
@pre(n <= 4096) fn bounded(n: u64) -> u64 {
    return arena_alloc(n);
}

// a guard before the site: fixed
fn guarded(n: u64) -> u64 {
    if n > 65536 {
        return 0;
    }
    return arena_alloc(n + 8);
}

// a wrapper every caller passes a constant: fixed
fn wrap(n: u64) -> u64 {
    return arena_alloc(n);
}

// the request's length with no bound: input
fn copy(n: u64) -> u64 {
    return arena_alloc(n * 2);
}

// a high-water buffer the request's length sizes (lazy, kind grow): input
@mem_grow("the high-water idiom under test, not its growth (215)") fn keep(n: u64) -> u64 {
    if buf == 0 || cap < n {
        buf = arena_alloc(n);
        cap = n;
    }
    return buf;
}

// a run-phase entry outside the input reach: no "input" on its line
@run(report) fn on_tick(n: u64) -> u64 {
    let p = wrap(32);
    store64(p, n);
    tot = tot + 1;
    return tot;
}

@run(report) @input fn on_req(n: u64) -> u64 {
    store64(konst(), n);
    if n <= 4096 {
        store64(bounded(n), n);
    }
    store64(guarded(n), n);
    store64(wrap(16), n);
    store64(copy(n), n);
    store64(keep(n + 8), n);
    tot = tot + 1;
    return tot;
}

fn main() -> u64 {
    let i = 0;
    while i < 3 fuel 3 {
        on_req(i + 1);
        on_tick(i);
        i = i + 1;
    }
    return tot;
}
@legacy;
