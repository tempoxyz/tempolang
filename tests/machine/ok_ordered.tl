// Runs: exit 0. An ordered machine's states' values ascend in their
// order, so a place may be compared with < <= > >= against a state: the
// compare narrows its known states by value, and compiles to the one
// compare a u64 flag would.
machine Stage ordered {
    Idle, Read = 1, Exec = 2, Seal = 3;
    Idle -> Read;
    Read -> Exec | Idle;
    Exec -> Seal | Idle;
    Seal -> Idle;
}
var st: Stage;
fn advance() -> u64 {
    if st >= Stage.Exec {
        // Exec or Seal: both have an edge to Idle
        st = Stage.Idle;
        return 1;
    }
    if Stage.Idle < st {
        // Read
        st = Stage.Exec;
        return 2;
    }
    st = Stage.Read;
    return 3;
}
fn main() -> u64 {
    if st != Stage.Idle {
        return 1;
    }
    if advance() != 3 || advance() != 2 || advance() != 1 || st != Stage.Idle {
        return 1;
    }
    return 0;
}
@legacy;
