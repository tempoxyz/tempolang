// xe/xe_bp_none.tl: xe's build's block-parts hooks (src-tl/xe/xe_bp_glue.tl
// xbp_*: xe_pipe.tl xg_propose1 and xe_x3.tl x3_hot call them) in every
// STATE_FILES=xe build without the validator's glue (node/sources.sh links
// it beside node/pr_bp_none.tl: the offline builder, the tools): no stream
// ever opens.

@deterministic;
@total fn xbp_open(view: View, ts_ms: Millis) -> u64 { return 0; }
@total fn xbp_hot(h: u64) -> u64 { return 0; }
@total fn xbp_hot_run(h: u64) -> u64 { return 0; }
@total fn xbp_rest() -> u64 { return 0; }
@total @span(out, 32) fn xbp_close(out: u64) -> u64 { return 0; }
@total fn xbp_abort() -> u64 { return 0; }
