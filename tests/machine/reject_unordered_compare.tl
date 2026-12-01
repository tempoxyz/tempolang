// tl0c: error 263 line 10. A machine that is not ordered is compared only with == and !=: st < Stage.Exec reads the place as a number.
machine Stage {
    Idle, Read = 1, Exec = 2;
    Idle -> Read;
    Read -> Exec | Idle;
    Exec -> Idle;
}
var st: Stage;
fn main() -> u64 {
    if st < Stage.Exec {
        return 1;
    }
    return 0;
}
@legacy;
