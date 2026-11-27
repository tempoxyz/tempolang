// Stub precompile dispatch (node/iface.tl documents it). Replaced by the
// precompiles lane's adapter when it is in the tree.

fn tempo_precompile_call(addr20: u64, caller20: u64, value32: u64, inp: u64, in_len: u64, gas: u64, env: u64) -> u64 {
    return IF_UNAVAILABLE;
}

fn tempo_account_call(account20: u64, inp: u64, in_len: u64, gas: u64, env: u64) -> u64 {
    return IF_UNAVAILABLE;
}

// handler.tl warms the fee token's slots through the precompile layer
// (node/pc_sys.tl np_fee_warm); a stub build has nothing to warm.
@total fn np_fee_warm(tok20: u64, payer20: u64, coinbase20: u64) -> u64 {
    return 0;
}
@legacy;
