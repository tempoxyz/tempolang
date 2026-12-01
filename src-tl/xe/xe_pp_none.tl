// xe_pp_none.tl: xe's glue hooks for node/pipe.tl in a build without it
// (PIPE_PROPOSE unset: src-tl/xe/xe_pp.tl and node/pipe.tl are not
// linked, node/sources.sh drops this file when they are): every proposal
// through xe's sequential pipeline (xe_pipe.tl xg_propose).

@deterministic;

@span(parent, 32, out, 32) fn xe_pp_glue(parent: u64, view: View, ts_ms: Millis, out: u64, xok: u64) -> u64 {
    return xg_propose(parent, view, ts_ms, out);
}
@total fn xe_pp_want() -> u64 {
    return 0;
}
@total fn xe_pp_inbuf() -> u64 {
    return 0;
}
@total fn xe_pp_result() -> u64 {
    return 0;
}
@total fn xe_pp_xp() -> u64 {
    return 0;
}
