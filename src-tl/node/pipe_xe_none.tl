// node/pipe_xe_none.tl: node/pipe.tl's build provider hooks (xe_pp_*) in
// every PIPE_PROPOSE=1 build without xe's (scripts/node-devnet/
// build-validator.sh and scripts/node-build/build.sh link it after
// node/pipe.tl unless PIPE_XE names xe's file in its place, as
// node/sources.sh BP_HOOK does node/pr_bp_none.tl). pp_prov stays 0
// without xe's glue, so none is called: each answers unavailable (node/pipe.tl
// "The build provider" gives each one's contract).

@deterministic;

// (xe's resolves the block's beneficiary on every path, as pr_begin's
// pr_at_parent does: pp_xbuild and the seals are @after(pr_fee_own))
@span(parent, 32) fn xe_pp_begin(parent: u64, view: View, ts_ms: Millis) -> Selected { pr_fee_own(ts_ms, 0); return 0; }
@total fn xe_pp_live() -> u64 { return 0; }
@total fn xe_pp_build(b: Selected, view: View) -> PpErr { return PpErr.Exec; }
@total fn xe_pp_seal(parent: u64, ts: Millis, view: View, out: u64) -> u64 { return 0; }
@total fn xe_pp_block(ts: Millis, view: View, sr32: u64, txr32: u64, rr32: u64, bloom: u64, gas: Gas) -> u64 { return PR_CAP + 1; }
@span(return, n) fn xe_pp_bytes(n: u64) -> u64 { return mem_sl(pr_bufm(), PR_CAP, 0, n); }
@total @span(d32, 32, out, 32) fn xe_pp_sealed(d32: u64, out: u64) -> u64 { return 0; }
@total @span(d32, 32) fn xe_pp_forget(d32: u64) -> u64 { return 0; }
@total fn xe_pp_unbuild() -> u64 { return 0; }
@total fn xe_pp_roots(rr32: u64, bloom: u64, txr32: u64) -> u64 { return 1; }
@span(parent, 32, out, 32) fn xe_pp_propose(parent: u64, view: View, ts_ms: Millis, out: u64) -> u64 { return vt_node_propose(parent, view, ts_ms, out); }
