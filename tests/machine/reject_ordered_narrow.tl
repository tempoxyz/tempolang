// tl0c: error 262 line 13. An ordered compare narrows by value: past st > Stage.Read the place may hold Exec or Seal, and Exec has no edge to Exec.
machine Stage ordered {
    Idle, Read = 1, Exec = 2, Seal = 3;
    Idle -> Read;
    Read -> Exec | Idle;
    Exec -> Seal | Idle;
    Seal -> Idle;
}
var st: Stage;
fn main() -> u64 {
    if st > Stage.Read {
        // Exec or Seal
        st = Stage.Exec;
    }
    return 0;
}
@legacy;
