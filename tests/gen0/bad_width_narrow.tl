// gen0 rejects (width_narrow): credits is a field of 8 bytes alone in its
// word, and says nothing about the other 24: the reference reads the word as
// u64::from_word and reverts above u64::MAX (#673), so the cell must be
// narrow (or wrap, when the reference drops them).

ledger narrow;

state credits: map[u64] u256;

op set(k: u64, x: u64) {
    credits[k] = x;
}

node account t_acct;
node slot credits = 5 field 24 8;
node entry set;
