// rejected: * by a non-constant.
ledger bad;
state s: u256;
op f(x: u256, y: u256) {
    s = x * y;
}
