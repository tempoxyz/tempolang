// node/pr_bp_none.tl: the build's block parts hooks (node/pr_bp.tl) in
// every build without the validator's glue (node/sources.sh BP_HOOK: the
// offline builder, the voter and RPC drivers, the follower, the importer
// and the tests): no stream ever opens, so node/import.tl's loop never
// calls pb_tick (imp_bp_on stays 0), and no speculative build streams
// (pb_sp_*, pb_fx_*).

@total fn pb_open(view: u64, ts_ms: u64) -> u64 { return 0; }
@total fn pb_again(view: u64, ts_ms: u64) -> u64 { return 0; }
@total fn pb_abort() -> u64 { return 0; }
@total fn pb_tick(k: u64) -> u64 { return 0; }
@total fn pb_built(e: u64) -> u64 { return 0; }
@total @span(out, 32) fn pb_close(out: u64) -> u64 { return 0; }
@total fn pb_sp_begin(view: u64) -> u64 { return 0; }
@total fn pb_sp_end(kept: u64) -> u64 { return 0; }
@total fn pb_sp_used(view: u64) -> u64 { return 0; }
@total fn pb_fx_fork(view: u64) -> u64 { return 0; }
@total fn pb_fx_kid() -> u64 { return 0; }
@total fn pb_fx_pump() -> u64 { return 0; }
@total fn pb_fx_gone() -> u64 { return 0; }
@total fn pb_sp_skip(view: u64) -> u64 { return 0; }

// node/vt_sx.tl's streamed verify (the validator links it): none.
@total fn vt_sx_busy() -> u64 { return 0; }
@total fn vt_sx_want(s: u64) -> u64 { return 0; }
@total fn vt_sx_apply(s: u64, hdr: u64) -> u64 { return 1; }
@total fn vt_sx_check(c: u64, e: u64) -> u64 { return 0; }
@span(h, 64, out20, 32) fn vt_sx_jtake(h: u64, out20: u64) -> u64 { return 0; }
@span(d32, 32) fn vt_sx_mine(d32: u64) -> u64 { return 0; }
fn vsk_grow(t0: u64, k0: u64, k1: u64) -> u64 { return 0; }
fn vsx_cpu_us() -> u64 { return 0; }
fn vsx_minflt() -> u64 { return 0; }
fn vsx_tcpu_us() -> u64 { return 0; }
fn vsx_tflt() -> u64 { return 0; }
