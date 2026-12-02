// The places-as-values forms (a compare kept in a let and returned, a
// function of a machine's type returning a place, a place stored into
// another, a copy into a let) cost nothing: this program builds to the
// same ELF as ok_bytes_value_flag.tl, the same program with u64 flags of
// the same values (scripts/test.sh compares them with cmp).
machine Mode {
    Off, On;
    Off -> On;
    * -> Off;
}
var md_a: Mode;
var md_b: Mode;
fn md_get() -> Mode {
    return md_a;
}
fn md_both(x: u64) -> u64 {
    return md_a == Mode.On && x != 0;
}
fn main() -> u64 {
    let was = md_b == Mode.On || md_a == Mode.Off;
    if md_a == Mode.Off {
        md_a = Mode.On;
    }
    if md_b == Mode.Off {
        md_b = md_a;
    }
    let k = md_b;
    md_b = Mode.Off;
    if k != Mode.On || md_get() != Mode.On || md_both(2) != 1 || was != 1 {
        return 1;
    }
    return 0;
}
@legacy;
