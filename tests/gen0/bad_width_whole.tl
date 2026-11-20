// gen0 rejects (width_narrow): narrow names a whole-word cell, which has
// no other bytes to say anything about.

ledger narrow;

state total: map[u64] u256;

op set(k: u64, x: u64) {
    total[k] = x;
}

node account t_acct;
node slot total = 5 narrow;
node entry set;
