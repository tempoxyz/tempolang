// tl0c: error 263 line 11. Places or-ed together: a number made from two states, not a value of either machine.
machine Has {
    No, Yes;
    No -> Yes;
    * -> No;
}
var h_num: Has;
var h_time: Has;
var h_any: u64;
fn main() -> u64 {
    h_any = h_num | h_time;
    return h_any;
}
@legacy;
