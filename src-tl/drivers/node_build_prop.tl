// drivers/node_build.tl's proposal and summary hooks in the default build
// (scripts/node-build/build.sh; drivers/node_build_pipe.tl with
// PIPE_PROPOSE=1).
@span(parent, 32, out, 32) fn nb_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 { return vt_node_propose(parent, view, ts_ms, out); }
@total fn nb_prop_summary() -> u64 { return 0; }

// TL_NB_XFEED: xe's pipeline only (drivers/node_build_xe.tl).
fn nb_xf_start(feed: u64) -> u64 {
    return 0;
}

fn nb_xf_wait() -> u64 {
    return 0;
}

fn nb_xf_left() -> u64 {
    return 0;
}

@span(return, NB_TXB) fn nb_txb_new() -> u64 {
    return nd_alloc(NB_TXB);
}
