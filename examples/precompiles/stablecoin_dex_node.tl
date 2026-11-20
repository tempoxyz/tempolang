// Stablecoin DEX, node-bound (gen0): the selectors of Tempo's StablecoinDEX
// (crates/precompiles/src/stablecoin_dex/{mod,dispatch}.rs) that the node
// runs from this program, over the reference's real storage layout, one
// slice at a time; node/pc_dex.tl keeps the rest (node abi_group PA_DEX
// else np_dex_rest). examples/precompiles/stablecoin_dex.tl is the one-book
// model of the state-changing surface the oracle checks; this program binds
// storage, so its cells are the reference's fields:
//   slot 2 balances: Mapping<Address, Mapping<Address, u128>>
//   slot 3 next_order_id: u128
// Slice 1: the constant views (MIN_TICK .. MAX_PRICE), nextOrderId and
// balanceOf. A u128 field reads as u128::from_word (Panic(0x11) above it);
// a view returns its value as a full ABI word.
// Slice 2: withdraw(token, amount) (mod.rs withdraw, dispatch's mutate):
// preserve_storage_credits first (the host input kept), the balance read, its
// check, sub_balance's own read and write, then the TIP-20 transfer from
// the DEX to the user (node emit, after the write).
ledger stablecoin_dex_node;

// int16 ticks as ABI words: two's complement, sign-extended
const MIN_TICK_WORD: u256 = 115792089237316195423570985008687907853269984665640564039457584007913129637936;
const MAX_TICK: u256 = 2000;
const TICK_SPACING: u256 = 10;
const PRICE_SCALE: u256 = 100000;
const MIN_ORDER_AMOUNT: u256 = 100000000;
const MIN_PRICE: u256 = 98000;
const MAX_PRICE: u256 = 102000;

state balances: map[address][address] u256;
state next_order_id: u256;
// the call's return word (a ghost, not storage)
state out: u256;
// preserve_storage_credits ran: a host input, read first, whose host step
// sets the DEX's storage-credit mode and fails as it does (never false)
extern kept: bool;

op min_tick() {
    out = MIN_TICK_WORD;
}

op max_tick() {
    out = MAX_TICK;
}

op tick_spacing() {
    out = TICK_SPACING;
}

op price_scale() {
    out = PRICE_SCALE;
}

op min_order_amount() {
    out = MIN_ORDER_AMOUNT;
}

op min_price() {
    out = MIN_PRICE;
}

op max_price() {
    out = MAX_PRICE;
}

// next_order_id(): the stored id, at least 1 (mod.rs: read()?.max(1))
op get_next_order_id() {
    let id = next_order_id;
    if id == 0 {
        out = 1;
    } else {
        out = id;
    }
}

op balance_of(user: address, token: address) {
    out = balances[user][token];
}

op withdraw(user: address, token: address, amount: u256) {
    require kept else Unreachable;
    let bal = balances[user][token];
    require bal >= amount else InsufficientBalance;
    // sub_balance reads the balance again
    let cur = balances[user][token];
    balances[user][token] = cur - amount;
}

node account np_a_dex;
node slot balances = 2 checked 16;
node slot next_order_id = 3 checked 16;
node ghost out;
node input kept host np_dex_keep metered;
node revert Unreachable = 0xdead0001;
node revert InsufficientBalance = 0xf4d678b8;
node abi_group PA_DEX else np_dex_rest;
node abi min_tick = 0xa1634b14 returns out word;
node abi max_tick = 0x6882a888 returns out word;
node abi tick_spacing = 0x46ca626b returns out word;
node abi price_scale = 0xc33f59d3 returns out word;
node abi min_order_amount = 0x40bf2aa4 returns out word;
node abi min_price = 0xad9f20a6 returns out word;
node abi max_price = 0x01c11d96 returns out word;
node abi get_next_order_id = 0x2a58b330 returns out word;
node abi balance_of = 0xf7888aec returns out word;
node abi withdraw = 0x08fab167 caller user mut arg amount uint128;
node emit withdraw host np_dex_wd_send;
