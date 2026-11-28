// state_disk3_fxs.tl: the disk3 speculative build child's hooks for the
// disk3 builds without node/propose.tl (the store's tests and drivers):
// none. The validator builds link node/state_disk3_fx.tl in its place
// (scripts/node-devnet/build-validator.sh, scripts/node-build/build.sh).

@total fn ovl_kid_fork(d32: u64) -> u64 { return 18446744073709551615; }
@total fn ovl_kid_child(h: u64, parent: u64, view: View, ts_ms: Millis) -> u64 { return 0; }
@total fn ovl_kid_at(n: u64) -> u64 { return 0; }
@total fn ovl_kid_gone() -> u64 { return 0; }
@total fn ovl_kid_take(h: u64, parent: u64) -> u64 { return 0; }
@total fn ovl_kid_early() -> u64 { return 0; }
@total fn ovl_kid_stat(i: u64) -> u64 { return 0; }
