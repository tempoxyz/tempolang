// tl0c: error 262 line 16. A copy in a let holds the states its place held there: kon may be Used, and Off has no edge to Used.
machine Key {
    Off, On, Used;
    Off -> On;
    On -> Used;
    * -> Off;
}
var kon: Key;
var klast: Key;
fn main() -> u64 {
    let k2 = kon;
    if klast != Key.Off {
        return 1;
    }
    if k2 != Key.Off {
        klast = k2;
    }
    return 0;
}
@legacy;
