// TIP-20 core ledger: the balance, supply and allowance rules of Tempo's
// TIP-20 precompile (T8+, rewards inert), as a tl-ledger program.
//
// The operations:
//   transfer       -> debit the sender
//                     (InsufficientBalance), then credit the recipient. Sequential
//                     writes make from == to a no-op, which the checker
//                     proves conserves supply in that alias case too.
//   mint           -> supply + amount must
//                     stay <= supply_cap (SupplyCapExceeded).
//   burn           -> debit the sender, then
//                     reduce the supply.
//   approve        -> overwrite the allowance.
//   transfer_from  -> consume the allowance: an allowance of
//                     max_u256 is infinite and is not decremented; then the
//                     transfer.
//   set_supply_cap -> cap >= supply
//                     (InvalidSupplyCap) and cap <= max_u128.
//
// Recipient validation follows Tempo's Rust TIP-20 (crates/precompiles/src/
// tip20/mod.rs in tempoxyz/tempo at 123d4f71), the oracle's ground truth:
// Recipient::validate refuses a zero or TIP-20-prefixed target with
// InvalidRecipient before any allowance, balance or cap check, in transfer,
// transfer_from and mint. The predicate is extern input (it is a fixed
// function of the address, supplied by the caller as invalid_recipient[to]).
// A mint whose total_supply + amount passes 2^256 fails as the reference's
// checked_add does, with Panic(0x11) (UnderOverflow), ahead of the cap.
//
// Left out: roles, pause, TIP-403 policies, virtual addresses, memos,
// events, rewards.

ledger tip20_core;
state {
    balance: Map<Address, U256>,
    allowance: Map<Address, Map<Address, U256>>,
    total_supply: U256,
    supply_cap: U256,
}
// Recipient::validate: the target is zero or carries the TIP-20 prefix.
extern invalid_recipient: Map<Address, Bool>;

invariant cap_bound: supply_cap <= max_u128;
invariant supply_bound: total_supply <= supply_cap;
invariant conserve: sum(balance) == total_supply;

// Written in tl-ledger's Rust-style sugar (docs/HILLCLIMB.md, "Implemented:
// sugar"): tlc desugar prints the plain program. The #[facts] attributes
// ("Implemented: facts") state what the node's fast paths rely on, and tlc
// check proves them: every key is a function of calldata (depth 0), balances
// are deltas whose debit window is its guard, and every balance fits in 128
// bits (cap_bound, supply_bound and conserve bound every write).
// transfer: debit the sender, then credit the recipient.
#[facts {
    footprint depth 0: balance[from], balance[to], invalid_recipient[to];
    algebra balance[from] delta window amount;
    algebra balance[to] delta;
    cost sload 3, sstore 2, keccak 2;
    width balance u128;
}]
pub fn transfer(from: Address, to: Address, amount: U256) {
    require!(!invalid_recipient[to], InvalidRecipient);
    require!(amount <= balance[from], InsufficientBalance);
    balance[from] -= amount;
    balance[to] += amount;
}

// mint: raise the supply within the cap, then credit the recipient.
#[facts {
    footprint depth 0: balance[to], total_supply, supply_cap, invalid_recipient[to];
    algebra total_supply delta cap max_u256 - amount, cap supply_cap - amount;
    algebra supply_cap read;
    algebra balance[to] delta;
    cost sload 5, sstore 2, keccak 1;
    width balance u128;
    width total_supply u128;
}]
pub fn mint(to: Address, amount: U256) {
    require!(!invalid_recipient[to], InvalidRecipient);
    require!(amount <= max_u256 - total_supply, UnderOverflow);
    require!(amount <= supply_cap - total_supply, SupplyCapExceeded);
    total_supply += amount;
    balance[to] += amount;
}

// burn: debit the holder, then lower the supply.
#[facts {
    footprint depth 0: balance[from], total_supply;
    algebra balance[from] delta window amount;
    algebra total_supply delta;
    cost sload 3, sstore 2, keccak 1;
    width balance u128;
    width total_supply u128;
}]
pub fn burn(from: Address, amount: U256) {
    require!(amount <= balance[from], InsufficientBalance);
    balance[from] -= amount;
    total_supply -= amount;
}

pub fn approve(owner: Address, spender: Address, amount: U256) {
    allowance[owner][spender] = amount;
}

// transfer_from: consume the allowance (max_u256 is infinite), then transfer.
#[facts {
    footprint depth 0: allowance[from][spender], balance[from], balance[to], invalid_recipient[to];
    algebra allowance[from][spender] exact;
    algebra balance[from] delta window amount;
    algebra balance[to] delta;
    cost sload 6, sstore 3, keccak 4;
    width balance u128;
}]
pub fn transfer_from(spender: Address, from: Address, to: Address, amount: U256) {
    require!(!invalid_recipient[to], InvalidRecipient);
    require!(amount <= allowance[from][spender], InsufficientAllowance);
    require!(amount <= balance[from], InsufficientBalance);
    if allowance[from][spender] != max_u256 {
        allowance[from][spender] -= amount;
    }
    balance[from] -= amount;
    balance[to] += amount;
}

pub fn set_supply_cap(cap: U256) {
    require!(cap >= total_supply, InvalidSupplyCap);
    require!(cap <= max_u128, SupplyCapExceeded);
    supply_cap = cap;
}


// Node bindings (gen0 makes node/pc_lg_tip20_core.tl from them; the
// checker, interpreter and prover skip them): _transfer to a nonzero
// address, mint and burn (node/pc_tip20.tl np_t20_move, np_lg_mint,
// np_lg_burn) at every fork, before T8 with the rewards step run by the
// first store host (np_lg_rwstep), on the TIP-20 layout (total_supply 8, balances 9,
// allowances 10, supply_cap 13) of the token np_lg_ta (np_lg_init copies it). Balances and
// total_supply load and store through pc_tip20.tl's hosts, which hold the
// parallel executor's fee delta windows (exec/tempo.tl px_dval) around each
// access and keep a balance read until it is written, as the reference
// reads it once (np_lg_bld); mint's total_supply is the one validate_mint
// loaded (seed), stored in a capped window (np_lg_tsst); supply_cap's load
// keeps the cap for mint's window check (np_lg_capld). invalid_recipient
// reads false: the checks before the module refused those recipients
// (a distributeReward before T7 pays the token itself).
node checked;
node account np_lg_ta;
node slot total_supply = 8 host np_lg_bld np_lg_tsst;
node slot balance = 9 host np_lg_bld np_lg_bst;
node slot allowance = 10;
node slot supply_cap = 13 host np_lg_capld np_sstore;
node input invalid_recipient host np_lg_ir;
node entry transfer metered arg amount word;
node entry mint metered seed total_supply arg amount word;
node entry burn metered arg amount word;
node revert InsufficientBalance = 0x832f98b5 (balance from, amount, account);
node revert SupplyCapExceeded = 0xf58f733a;
node revert UnderOverflow = panic 0x11;
