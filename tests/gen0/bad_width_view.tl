// gen0 rejects (width_view): a view returns a uint64, and total is a whole
// word: the call would drop its high bytes.

ledger narrow;

state total: map[address] u256;

op set(a: address, x: u64) {
    total[a] = x;
}

node account t_acct;
node slot total = 5;
node entry set;
node view total = 0x70a08231;
