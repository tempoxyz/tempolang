// xe/xe_pv_mem.tl: TL_PIPE_VERIFY's store side over the in-memory state
// (STATE_FILES=xe without XE_COLD; docs/engine/pipe_verify.md). The open
// block's root is taken at once and kept, and given back at the attach, as
// node/pipe_st_full.tl does for the pipelined propose's tests: the logic
// (the build on a block whose verdict waits, the compare before its seal,
// the drops) runs on the in-memory node with nothing of the root off the
// thread. Over disk3 xe/xe_pv_d3.tl takes its place (node/sources.sh).
//   xpv_st_defer(num) -> 0 deferred (the root kept), 1 refused (the
//     caller roots at once)
//   xpv_st_attach(num, out32) -> 0 with the root at out32, 1 none kept
//   xpv_st_drop(num) -> 0, the root forgotten

@deterministic;

var xps_root: [u8; 32];
var xps_num: u64;                  // the kept root's number + 1, 0 none

fn xpv_st_defer(num: u64) -> u64 {
    xps_num = 0;
    if state_root(bufaddr(xps_root)) != IfRes.Ok {
        return 1;
    }
    xps_num = wadd(num, 1);
    return 0;
}

@span(out32, 32) fn xpv_st_attach(num: u64, out32: u64) -> u64 {
    if xps_num == 0 || xps_num != wadd(num, 1) {
        return 1;
    }
    mem_copy(out32, bufaddr(xps_root), 32);
    xps_num = 0;
    return 0;
}

fn xpv_st_drop(num: u64) -> u64 {
    if xps_num == wadd(num, 1) {
        xps_num = 0;
    }
    return 0;
}
