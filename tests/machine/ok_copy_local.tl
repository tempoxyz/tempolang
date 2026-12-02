// Runs: exit 0. A place copied into a let: the local is a place of the
// same machine (read only as a place is: compared, matched, lent, moved
// whole) holding the states the source held there, so klast, Off, may take
// k2, On only (Off -> On), where a copy that may be Used would be 262.
machine Key {
    Off, On, Used;
    Off -> On;
    On -> Used;
    * -> Off;
}
var kon: Key;
var klast: Key;
fn take() -> u64 {
    let key = kon;
    kon = Key.Off;
    if key == Key.On {
        return 1;
    }
    return 0;
}
fn main() -> u64 {
    if take() != 0 {
        return 1;
    }
    if kon == Key.Off {
        kon = Key.On;
    }
    if take() != 1 || kon != Key.Off {
        return 2;
    }
    kon = Key.On;
    if kon == Key.On {
        let k2 = kon;
        let k3 = k2;
        if klast == Key.Off {
            klast = k3;
        }
    }
    if klast != Key.On {
        return 3;
    }
    return 0;
}
@legacy;
