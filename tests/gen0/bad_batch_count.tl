// Current loop checking enters the body from arbitrary invariant-admitted
// state: resetting a scalar before the loop is not a bound on each entry.
// Keep this rejected rather than silently adding a saturating counter.
ledger batch_count;
state count: u256;
op batch(xs: address[524288]) {
    count = 0;
    for x in xs {
        count += 1;
    }
}
node account t_acct;
node ghost count;
node abi_group batch_count;
node abi batch = 0x55555555 returns count;
