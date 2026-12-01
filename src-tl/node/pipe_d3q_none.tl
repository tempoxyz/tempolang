// node/pipe.tl's build provider over disk3's build worker (pp_prov D3w,
// node/pipe_d3q.tl) as stubs, linked in every PIPE_PROPOSE=1 build but the
// disk3 ones (scripts/node-devnet/build-validator.sh,
// scripts/node-build/build.sh). d3q_pp_want is 0 here, so pp_prov never
// becomes D3w and none of the others runs.

@deterministic;

session Build {
    -> Selected by d3q_pp_begin;
    Selected -> by d3q_pp_build;
}
@total fn d3q_pp_want() -> u64 { return 0; }
@total fn d3q_pp_job() -> u64 { return 0; }
@span(parent, 32) fn d3q_pp_begin(parent: u64, view: View, ts_ms: Millis) -> Selected {
    return pr_begin(parent, view, ts_ms);   // (provider 0's: never reached here)
}
fn d3q_pp_build(b: Selected, view: View) -> PpErr { return PpErr.Exec; }
@total @span(out, 32) fn d3q_pp_arm(view: View, out: u64) -> u64 { return 0; }
