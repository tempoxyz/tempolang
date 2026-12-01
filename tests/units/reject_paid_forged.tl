// tl0c: error 219 line 21. A plain length (the operand's low word, read
// raw) passed to the copy: nobody charged for it, and only charge makes
// the Paid the copy takes.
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
fn copy_op(raw: u64) -> u64 {
    copy(raw & 4294967295);
    return 0;
}
fn main() -> u64 {
    gas = 100;
    return copy_op(10);
}
@legacy;
