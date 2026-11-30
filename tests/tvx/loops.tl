// tvx: sum ok
// tvx: counted strict
// tvx: brk ok
// tvx: nest ok
// tvx: find strict
// tvx: main ok
// While loops by induction (tvx/loop.tl): a counter with and without a
// fuel counter, break, continue, a store in the loop, nested loops, a
// return from the loop. Unchecked (@legacy). Mutants: every TVX_MUT=k
// flip of a jcc in sum, counted, brk, nest and find (the loop exits, the
// rotated bottom conditions, the fuel and bound checks) must be refuted:
// FAIL, or skip src-memory-bound for the flipped carry checks of a sum of
// loaded values.
var ga: [u64; 16];
var g: u64;

// a counter in a frame slot or register, the fuel counter, a bound check
fn sum(n: u64) -> u64 {
    let s = 7;
    let i = 0;
    while i < n fuel 100 {
        s = s + ga[i];
        i = i + 1;
    }
    return s;
}

// counted (no fuel counter: x < C, C <= fuel, x = x + 1 last)
fn counted() -> u64 {
    let s = 3;
    let i = 0;
    while i < 16 fuel 16 {
        s = wadd(s, ga[i]);
        i = i + 1;
    }
    return s;
}

// break and continue, a store
fn brk(n: u64, k: u64) -> u64 {
    let i = 1;
    let c = 5;
    while i < n fuel 1000 {
        i = i + 1;
        if i == k {
            break;
        }
        if i == 3 {
            continue;
        }
        c = wadd(c, i);
        g = c;
    }
    return c;
}

// nested loops
fn nest(n: u64) -> u64 {
    let t = 2;
    let i = 0;
    while i < n fuel 50 {
        let j = 1;
        while j < i fuel 50 {
            t = wadd(t, j);
            j = j + 1;
        }
        i = i + 1;
    }
    return t;
}

// a return from inside the loop
fn find(x: u64) -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        if ga[i] == x {
            return i;
        }
        i = i + 1;
    }
    return 99;
}

fn main() -> u64 {
    return sum(3) + counted() + brk(5, 4) + nest(4) + find(2);
}
@legacy;
