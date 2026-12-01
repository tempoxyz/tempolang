// tests/suggest: tlc facts --suggest offers each op without a facts clause
// the clause tlc facts derives for it; scripts/suggest.sh --ledger --apply
// inserts them, and tlc check passes and tlc gen's code is the same bytes
// (tests/suggest/run.sh).
ledger suggest_ledger;

state total: u256;
state bal: map[address] u256;

invariant cap: total <= 1000000;
invariant conserve: sum(bal) == total;

op deposit(a: address, amount: u256)
{
    require amount <= 1000000 - total else Full;
    total += amount;
    bal[a] += amount;
}

op withdraw(a: address, amount: u256)
{
    require amount <= bal[a] else Short;
    bal[a] -= amount;
    total -= amount;
}
