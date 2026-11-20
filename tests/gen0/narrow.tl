// gen0 unit test (tests/gen0/run.sh): a narrow cell. credits is a field of
// 8 bytes alone in its word, read as the reference's u64::from_word: a
// metered read of a word whose other 24 bytes are not zero reverts
// Panic(0x11) (#673), an unmetered read takes the low 8 bytes.

ledger narrow;

state credits: map[u64] u256;

op set(k: u64, x: u64) {
    credits[k] = x;
}

node account t_acct;
node slot credits = 5 field 24 8 narrow;
node entry set;
