// node/pipe.tl's build provider for xe (pp_prov 1) as stubs, linked in every
// PIPE_PROPOSE=1 build (scripts/node-devnet/build-validator.sh,
// scripts/node-build/build.sh) whose PIPE_XE names no other file: a
// STATE_FILES=xe build links src-tl/xe/xe_pp.tl in its place
// (node/sources.sh). pp_prov stays 0 here, so none of them runs.

@deterministic;

@span(parent, 32) fn xe_pp_begin(parent: u64, view: View, ts_ms: Millis) -> Selected {
    pr_fee_own(ts_ms, 0);           // (pp_xbuild's @after: on every path)
    return 0;
}
fn xe_pp_live() -> u64 { return 0; }
fn xe_pp_build(b: Selected, view: View) -> PpErr { return PpErr.Exec; }
fn xe_pp_seal(parent: u64, ts: Millis, view: View, out: u64) -> u64 { return 0; }
fn xe_pp_block(ts: Millis, view: View, sr32: u64, txr32: u64, rr32: u64, bloom: u64, gas: Gas) -> u64 { return PR_CAP + 1; }
@span(return, n) fn xe_pp_bytes(n: u64) -> u64 { return mem_sl(pr_bufm(), PR_CAP, 0, n); }
@span(d32_prov, 32, out, 32) fn xe_pp_sealed(d32_prov: u64, out: u64) -> u64 { return 0; }
@span(d32, 32) fn xe_pp_forget(d32: u64) -> u64 { return 0; }
fn xe_pp_unbuild() -> u64 { return 0; }
fn xe_pp_roots(rr32: u64, bloom: u64, txr32: u64) -> u64 { return 1; }
@span(parent, 32, out, 32) fn xe_pp_propose(parent: u64, view: View, ts_ms: Millis, out: u64) -> u64 { return vt_node_propose(parent, view, ts_ms, out); }
