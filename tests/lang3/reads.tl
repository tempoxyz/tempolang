// lang3: read obligations. 'reads n: s in ops when cond;' states that on
// every path of the listed ops on which cond holds at the op's entry the
// op reads state s, an SLOAD the reference charges gas for. The shape of
// #670 (tip403 get_policy_data): a default record's lookup reads the
// counter, builtin ids too; a spec that skips the counter for them
// (mutants/reads_builtin_skip.patch) is rejected (diag reads).
ledger reads;

const ZERO: address = 0;
const FIRST: u64 = 2;

state counter: u256;
state kind: map[u64] u256;
state admin: map[u64] address;
extern pre_t2: bool;

reads lookup: counter in set_admin, set_kind when !pre_t2 && kind[id] == 0 && admin[id] == ZERO;

op set_admin(sender: address, id: u64, a: address) {
    if !pre_t2 && kind[id] == 0 && admin[id] == ZERO {
        if id >= counter {
            require id < FIRST else PolicyNotFound;
        }
    }
    require admin[id] == sender else Unauthorized;
    admin[id] = a;
}

op set_kind(sender: address, id: u64, k: u256) {
    if !pre_t2 && kind[id] == 0 && admin[id] == ZERO {
        if id >= counter {
            require id < FIRST else PolicyNotFound;
        }
    }
    require admin[id] == sender else Unauthorized;
    require k <= 1 else BadKind;
    kind[id] = k;
}

op bump(x: u256) {
    require x > counter else Stale;
    counter = x;
}
