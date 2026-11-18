// Reject malformed opt-in NP-status input bindings (static candidate).
ledger bad_input_host;
extern factory: bool;
state pad: u256;
op touch(who: address) { if factory { pad = 1; } }
node account t_acct;
node slot pad = 4 field 30 1;
node input factory host t_factory metered;
node entry touch metered;
node abi_group bad_input_host;
