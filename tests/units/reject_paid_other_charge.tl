// tl0c: error 218 line 27. A length paid for one charge (memory) passed
// where another charge's paid form goes (a precompile's input gas): paid
// memory is not paid input.
unit Unpaid;
unit Paid = charge of Unpaid;
unit InPaid = in_charge of Unpaid;
const NOPAY = 18446744073709551615;
var gas: u64;
fn charge(n: Unpaid) -> Paid {
    if gas < n {
        return NOPAY;
    }
    gas = gas - n;
    return n;
}
fn in_charge(n: Unpaid) -> InPaid {
    return n;
}
fn hash_input(n: InPaid) -> u64 {
    return n;
}
fn call_op(len: Unpaid) -> u64 {
    let p = charge(len);
    if p == NOPAY {
        return 1;
    }
    return hash_input(p);
}
fn main() -> u64 {
    gas = 100;
    return call_op(10) - 10;
}
@legacy;
