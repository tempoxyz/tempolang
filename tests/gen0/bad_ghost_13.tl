// gen0 rejects it (tests/gen0/run.sh): thirteen ghost cells, one past gen0's
// twelve.

ledger bad_ghost_13;

state bal: map[address] u256;
state g0: u256;
state g1: u256;
state g2: u256;
state g3: u256;
state g4: u256;
state g5: u256;
state g6: u256;
state g7: u256;
state g8: u256;
state g9: u256;
state g10: u256;
state g11: u256;
state g12: u256;

op set(sender: address, v: u64) {
    g0 = 1;
    g1 = 2;
    g2 = 3;
    g3 = 4;
    g4 = 5;
    g5 = 6;
    g6 = 7;
    g7 = 8;
    g8 = 9;
    g9 = 10;
    g10 = v;
    g12 = 13;
    bal[sender] = v;
    if v == 7 {
        g11 = 0;
    } else {
        g11 = 1;
    }
}

node account t_acct;
node slot bal = 3;
node ghost g0;
node ghost g1;
node ghost g2;
node ghost g3;
node ghost g4;
node ghost g5;
node ghost g6;
node ghost g7;
node ghost g8;
node ghost g9;
node ghost g10;
node ghost g11;
node ghost g12;
node abi_group bad_ghost_13;
node abi set = 0x12121212 caller sender arg v uint64 mut returns g0 g1 g2 g3 g4 g5 g6 g7 g8 g9 g10 g11;
node event set = 0x4444444444444444444444444444444444444444444444444444444444444444 (sender) g11 when g11 1;
