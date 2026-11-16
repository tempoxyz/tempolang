// The validator's stand-ins for node/import.tl's hand-back region
// (TL_PX_HAND: the follower's cross-block parallel import only), which
// scripts/node-devnet/build-validator.sh cuts out to stay under tl0c's
// token cap: nothing is ever handed back.

fn imp_px_hand(k: u64, w: u64, rrec: u64, env: u64) -> u64 {
    return IF_INVALID;
}

fn imp_px_hotk() -> u64 {
    return 0;
}

fn imp_px_ahead(k: u64) -> u64 {
    return 0;
}

fn imp_px_etake(k: u64, h: u64, env: u64) -> u64 {
    return IF_INVALID;
}

fn imp_px_edrain() -> u64 {
    return 0;
}
