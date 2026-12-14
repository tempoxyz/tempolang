@deterministic;

// net/peers.tl's receiver hook np_rx_hx (TL_RXHX) for programs without
// the validator's glue (node/val_glue.tl defines its own): no hashes, so every
// channel-6 message reaches np_poll's side without them.
@total @span(m, ml, out, on) fn np_rx_hx(m: u64, ml: u64, out: u64, on: u64, at: u64) -> u64 {
    return 0;
}
