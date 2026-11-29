// node/vt_sx_nokid.tl: a backend without a forked child for the streamed
// verify (node/vt_sx.tl; disk3 links node/vt_sx_d3.tl): every stream is
// verified as before.
@span(p32, 32) fn vsk_fork(p32: u64) -> u64 { return 0; }
fn vsk_done() -> u64 { return 0; }
@total fn vsk_ws_ok() -> u64 { return 0; }
fn vsk_dump(out: u64, cap: u64) -> u64 { return 18446744073709551615; }

fn vsk_diag(i: u64) -> u64 {
    return 0;
}

@insns(11) fn vsk_pdiag(i: u64) -> u64 {
    return 0;
}

fn vsx_cpu_us() -> u64 {
    return 0;
}

fn vsx_minflt() -> u64 {
    return 0;
}

fn vsx_tcpu_us() -> u64 {
    return 0;
}

fn vsx_tflt() -> u64 {
    return 0;
}

fn vsk_grow(t0: u64, k0: u64, k1: u64) -> u64 {
    return 0;
}
