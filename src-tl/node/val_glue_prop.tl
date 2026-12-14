@deterministic;
@span(parent, 32, out, 32) fn vgl_vt_node_propose(parent: u64, view: View, ts_ms: Millis, out: u64) -> u64 { return vt_node_propose(parent, view, ts_ms, out); }
// TL_PIPE_VERIFY is xe's (xe/xe_glue.tl): the old path verifies as before
@span(parent, 32, digest, 32) fn vgl_verify_want(parent: u64, digest: u64) -> u64 { return 0; }
@span(parent, 32, digest, 32) fn vgl_verify_root(parent: u64, digest: u64, r: u64) -> u64 { return r; }
// vg_sl_take: no keep runs asynchronously here (xe/xe_glue.tl's does)
@span(d, 32) fn vgl_keep_wait(d: u64) -> u64 { return 1; }
