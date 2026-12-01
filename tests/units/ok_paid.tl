// The paid-length shape (exec/evm.tl's Paid): a length from untrusted
// input is an Unpaid; only charge, which takes its gas first, makes the
// Paid that the copy takes. A Paid goes where an Unpaid does (a second
// charge, here the copy's own), and compares and adds with one as plain.
// Runs: exit 0.
unit Unpaid;
unit Paid = charge of Unpaid;
const NOPAY = 18446744073709551615;
var gas: u64;
var copied: u64;
// The length n once its 3 gas a byte is paid, else NOPAY.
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
fn again(n: Unpaid) -> u64 {
    return n;
}
fn copy_op(len: Unpaid) -> u64 {
    let p = charge(len);
    if p == NOPAY {
        return 1;
    }
    copy(p);
    if p != len {
        return 1;
    }
    return again(p) + p - len - len;
}
fn main() -> u64 {
    gas = 100;
    if copy_op(10) != 0 || copied != 10 {
        return 1;
    }
    if copy_op(40) != 1 || copied != 10 {
        return 1;
    }
    return 0;
}
@legacy;
