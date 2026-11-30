// xe_dfr_canary_none.tl: the deferred root's canary seam in the node, a
// no-op (src-tl/xe/xe_dfr.tl, node/pipe_st_r3.tl). The canaries
// (TL_XE_DEFER_CANARY) live in src-tl/tests/xe_dfr_canary.tl, which only
// the offline builder links in this file's place (scripts/node-build/build.sh
// with XE_DFR_CANARY set to 1, tests/node/xe_dfr/run.sh).

@deterministic;

@total fn xdf_canary() -> u64 {
    return 0;
}
