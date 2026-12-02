// Runs: exit 0. A function of a machine's type returns a place of that
// machine (a global, a parameter): its callers compare the result, or bind
// or store it, and the result carries the states the returns give (each
// return's known states joined): lk_up_get returns lk only where it is Up,
// so lk_copy, Down, may take its result (Down -> Up), where a result that
// may be Down would be 262.
machine Link {
    Down, Up;
    Down -> Up;
    Up -> Down;
}
var lk: Link;
var lk_copy: Link;
fn lk_get() -> Link {
    return lk;
}
@state(lk, Link.Up)
fn lk_up_get() -> Link {
    return lk;
}
fn lk_or_down(x: u64) -> Link {
    if x == 0 {
        return Link.Down;
    }
    return lk;
}
fn pick(a: Link) -> Link {
    return a;
}
fn main() -> u64 {
    if lk_get() != Link.Down || pick(lk) != Link.Down {
        return 1;
    }
    if lk == Link.Down {
        lk = Link.Up;
    }
    if lk_get() != Link.Up {
        return 2;
    }
    if lk_copy == Link.Down {
        lk_copy = lk_up_get();
    }
    let r = lk_get();
    let r2: Link = lk_or_down(0);
    if r != Link.Up || r2 != Link.Down || lk_copy != Link.Up {
        return 3;
    }
    return 0;
}
@legacy;
