// tl0c: error 260 line 2. An ordered machine whose states' values do not ascend in their order: a compare by value would not be one by position.
machine Stage ordered {
    Idle, Exec = 2, Read = 1;
    Idle -> Read;
    Read -> Exec | Idle;
    Exec -> Idle;
}
var st: Stage;
fn main() -> u64 {
    if st == Stage.Idle {
        return 0;
    }
    return 1;
}
@legacy;
