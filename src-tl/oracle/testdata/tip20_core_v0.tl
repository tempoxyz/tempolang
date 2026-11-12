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
// Left out in v0: roles, pause, TIP-403 policies, recipient validation
// (zero or TIP-20 addresses), virtual addresses, memos, events, rewards.

ledger tip20_core;

state balance: map[address] u256;
state allowance: map[address][address] u256;
state total_supply: u256;
state supply_cap: u256;

invariant cap_bound: supply_cap <= max_u128;
invariant supply_bound: total_supply <= supply_cap;
invariant conserve: sum(balance) == total_supply;

op transfer(from: address, to: address, amount: u256) {
    require amount <= balance[from] else InsufficientBalance;
    balance[from] -= amount;
    balance[to] += amount;
}

op mint(to: address, amount: u256) {
    require amount <= supply_cap - total_supply else SupplyCapExceeded;
    total_supply += amount;
    balance[to] += amount;
}

op burn(from: address, amount: u256) {
    require amount <= balance[from] else InsufficientBalance;
    balance[from] -= amount;
    total_supply -= amount;
}

op approve(owner: address, spender: address, amount: u256) {
    allowance[owner][spender] = amount;
}

op transfer_from(spender: address, from: address, to: address, amount: u256) {
    require amount <= allowance[from][spender] else InsufficientAllowance;
    require amount <= balance[from] else InsufficientBalance;
    if allowance[from][spender] != max_u256 {
        allowance[from][spender] -= amount;
    }
    balance[from] -= amount;
    balance[to] += amount;
}

op set_supply_cap(cap: u256) {
    require cap >= total_supply else InvalidSupplyCap;
    require cap <= max_u128 else SupplyCapExceeded;
    supply_cap = cap;
}
