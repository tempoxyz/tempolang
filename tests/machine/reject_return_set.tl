// tl0c: error 262 line 17. A call's result carries the states its function's returns give: lk_get returns lk, which may be Down, and Down has no edge to Down.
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
fn main() -> u64 {
    if lk == Link.Down {
        lk = Link.Up;
    }
    if lk_copy == Link.Down {
        lk_copy = lk_get();
    }
    return 0;
}
@legacy;
