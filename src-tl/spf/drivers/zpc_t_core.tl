// zpc core smoke driver: builds with the exec lists, runs a few storage ops.
fn main() -> u64 {
    exec_init();
    zpc_init();
    sx_reset();
    gas_set_fork(FORK_OSAKA, TEMPO_T12);
    zc_gas_begin(1000000, 0);
    let a = w_new();
    zc_addr3(a, 0x20C00000, 0, 1);
    let k = w_new();
    w_set64(k, 7);
    let v = w_new();
    w_set64(v, 42);
    let r = zs_sstore(a, k, v);
    put_num(r);
    put(' ');
    put_num(zc_gas_used());
    put(10);
    let o = w_new();
    r = zs_sload(a, k, o);
    put_num(r);
    put(' ');
    put_num(w_low64(o));
    put(' ');
    put_num(zc_gas_used());
    put(10);
    flush();
    return 0;
}

@legacy;
