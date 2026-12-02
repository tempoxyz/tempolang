// tl0c: error 263 line 20. A copy in a let is a place of its machine: passed to a u64 parameter it is read as a value, as the place itself would be.
machine Key {
    Off, On;
    Off -> On;
    * -> Off;
}
var kon: Key;
fn show(x: u64) -> u64 {
    if x == 0 {
        return 0;
    }
    return 1;
}
fn main() -> u64 {
    let k = kon;
    kon = Key.Off;
    if k == Key.On {
        return 2;
    }
    return show(k);
}
@legacy;
