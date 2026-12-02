// xe/xe_pv_d3.tl: TL_PIPE_VERIFY's store side over disk3 (STATE_FILES=xe
// XE_COLD=disk3; docs/engine/pipe_verify.md): node/state_disk3_pipe.tl's
// deferred root, which TL_PIPE_VERIFY turns on at the store's open. The
// deferral posts r3's close of the open block without waiting, and the
// next block executes on its sealed slot while r3's workers root it (r3
// queues the next block's writes behind the close); the attach takes that
// root and keeps the slot as v2's next layer. xe/xe_pv_mem.tl is the
// in-memory state's.

@deterministic;

fn xpv_st_defer(num: u64) -> u64 {
    return pp_st_defer(num);
}

@span(out32, 32) fn xpv_st_attach(num: u64, out32: u64) -> u64 {
    return pp_st_attach(num, out32);
}

fn xpv_st_drop(num: u64) -> u64 {
    return pp_st_drop(num);
}
