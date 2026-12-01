// tl0c: error 218 line 22. A copy of a length from untrusted input run
// before its charge: the Unpaid length reaches the copy, which takes only
// the Paid its charge returns (exec/evm.tl's CALLDATACOPY with its copy
// moved above ev_copy_cost).
unit Unpaid;
unit Paid = charge of Unpaid;
const NOPAY = 18446744073709551615;
var gas: u64;
var copied: u64;
fn charge(n: Unpaid) -> Paid {
    if gas < 3 * n {
        return NOPAY;
    }
    gas = gas - 3 * n;
    return n;
}
fn copy(n: Paid) -> u64 {
    copied = copied + n;
    return 0;
}
fn copy_op(len: Unpaid) -> u64 {
    copy(len);
    let p = charge(len);
    if p == NOPAY {
        return 1;
    }
    return 0;
}
fn main() -> u64 {
    gas = 100;
    return copy_op(10);
}
@legacy;
