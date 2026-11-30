// xe_dfr_canary.tl (test-only): the deferred root's canaries for
// tests/node/xe_dfr/run.sh, linked by scripts/node-build/build.sh with
// XE_DFR_CANARY=1 in src-tl/xe/xe_dfr_canary_none.tl's place.
// TL_XE_DEFER_CANARY=1: the third root taken is the one taken before it
// (node/pipe_st_r3.tl); 2: the next block's EIP-2935 slot rewritten after
// its root's post (src-tl/xe/xe_dfr.tl). Each must change the chain.

var xdfc_k: [u8; 24] = "TL_XE_DEFER_CANARY=";
var xdfc_v: u64;
var xdfc_r: u64;

fn xdf_canary() -> u64 {
    if xdfc_r == 0 {
        xdfc_r = 1;
        xdfc_v = imp_env(bufaddr(xdfc_k), 19, 0);
    }
    return xdfc_v;
}
