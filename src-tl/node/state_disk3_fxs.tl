// state_disk3_fxs.tl: the disk3 speculative build child's hooks for the
// disk3 builds without node/propose.tl (the store's tests and drivers):
// none. The validator builds link node/state_disk3_fx.tl in its place
// (scripts/node-devnet/build-validator.sh, scripts/node-build/build.sh).

@deterministic;

@total fn ovl_kid_pre(d32: u64) -> u64 { return 0; }
@total fn ovl_kid_claim() -> u64 { return 0; }
@total fn ovl_kid_post(pid: u64) -> u64 { return 0; }
@total fn ovl_kid_child(h: u64, parent: u64, view: View, ts_ms: Millis) -> u64 { return 0; }
@total fn ovl_kid_at(n: u64) -> u64 { return 0; }
@total fn ovl_kid_gone() -> u64 { return 0; }
@total fn ovl_kid_take(h: u64, parent: u64) -> u64 { return 0; }
@total fn ovl_kid_early() -> u64 { return 0; }
@total fn ovl_kid_stat(i: u64) -> u64 { return 0; }
@total fn ovl_kid_on() -> u64 { return 0; }
// and the persistent build worker's (TL_D3_PW): none here
@total fn ovl_pw_on() -> u64 { return 0; }
@total fn ovl_pw_live() -> u64 { return 0; }
@total fn ovl_pw_drop() -> u64 { return 0; }
@total fn ovl_pw_post(parent: u64, view: View, ts_ms: Millis) -> u64 { return 0; }
@total fn ovl_pw_wait(dl: u64) -> u64 { return 1; }
@total fn ovl_pw_done() -> u64 { return 0; }
@total fn ovl_pw_take(parent: u64) -> u64 { return 0; }
@total fn ovl_pw_failed() -> u64 { return 0; }
@total fn ovl_pw_stat(i: u64) -> u64 { return 0; }
@total fn ovl_pw_need() -> u64 { return 0; }
@total fn ovl_pw_tick() -> u64 { return 0; }
@total fn ovl_pw_feed() -> u64 { return 0; }
