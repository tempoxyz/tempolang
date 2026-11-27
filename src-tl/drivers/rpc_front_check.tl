@legacy;
// Test-only driver: real validator admission and one or two front workers.
// Stdin is the funded rpc_pool genesis. argv: port, control pipe read fd.
// H/U force hold/unhold without changing production thresholds; S reports
// ring/admission counters (the last: calls admitted with the worker's
// sender), W each worker's connections/taken/staged/posted/held/reused
// (node/rpc_fw.tl rfr_hdr), Q exits. No blocks are built or workers renewed.
var fc_arg: [u8; 32];
var fc_ctl: [u8; 8];
var fc_poll: [u8; 8];
fn fc_dec(arg: u64) -> u64 {
    let z = 0;
    while z < 32 fuel 32 { fc_arg[z] = 0; z = z + 1; }
    argv(arg, fc_arg, 0, 31);
    let i = 0;
    let n = 0;
    while i < 31 && fc_arg[i] >= '0' && fc_arg[i] <= '9' fuel 31 {
        n = n * 10 + fc_arg[i] - '0';
        i = i + 1;
    }
    return n;
}
fn node_gossip_tx(p: u64, n: u64) -> u64 { return 0; }
fn dw_announce(p: u64, n: u64, h32: u64) -> u64 { return 0; }
fn main() -> u64 {
    let port = fc_dec(1);
    let ctl = fc_dec(2);
    tempo_schemas();
    raw = arena_alloc(RAW_CAP);
    bh = arena_alloc(64);
    tmp = arena_alloc(64);
    let a = arena_alloc(64);
    let b = arena_alloc(64);
    let c = arena_alloc(1048576);
    if_txquiet = 1;
    pr_init();
    if vr_listen(0) != 0 { exit(42); }
    read_in();
    let chain = 1337;
    while 1 fuel 1000000 {
        let tag = get_tag();
        if tag == 0 { break; }
        if tag == 'V' {
            if imp_v_line() != 0 { exit(41); }
        } else if tag == 'C' {
            chain = get_dec();
        } else if tag == 'B' {
            imp_init(chain);
            vt_init();
            get_dec(); get_hex(bh, 64); get_dec();
            prestate_reset();
        } else if tag == 'A' {
            get_hex(a, 64); get_hex(b, 64);
            let nonce = get_dec();
            let n = get_hex(c, 1048576);
            prestate_account(a, b, nonce, c, n);
        } else if tag == 'S' {
            get_hex(a, 64); get_hex(b, 64); get_hex(c, 1048576);
            prestate_slot(a, b, c);
        } else if tag == 'R' {
            let n = get_hex(raw, RAW_CAP);
            if vt_anchor(raw, n) != 0 { exit(43); }
            vr_anchor(raw, n);
        } else { skip_line(); }
    }
    // Fork only after genesis, so the worker sees the same funded state.
    if vr_listen(port) != 0 || vr_listen(1 << 33) != 0 || vr_fr_n != vr_fr_k || vr_fr_n < 1 || vr_fr_n > 4 { exit(44); }
    put('R');
    let w = 0;
    while w < vr_fr_n fuel 4 {
        put(' '); put_num(rwp_pid[w]); w = w + 1;
    }
    put(10); flush();
    store64(bufaddr(fc_poll), ctl | (1 << 32));
    while 1 fuel 1000000000000 {
        vr_fr_drain(0);
        rh_serve_ready(16);
        if syscall6(7, bufaddr(fc_poll), 1, 1, 0, 0, 0) == 1 {
            if syscall6(0, ctl, bufaddr(fc_ctl), 1, 0, 0, 0) != 1 { break; }
            let cmd = fc_ctl[0];
            if cmd == 'Q' { break; }
            if cmd == 'H' { rfr_hold_set(1); }
            if cmd == 'U' { rfr_hold_set(0); }
            put(cmd);
            if cmd == 'S' {
                put(' '); put_num(vr_n_fr);
                put(' '); put_num(rfr_hold_sum(16));
                put(' '); put_num(load64(rfr_hdr(0)));
                put(' '); put_num(load64(rfr_hdr(0) + 64));
                put(' '); put_num(vr_n_sink);
                put(' '); put_num(rwp_pid[0]);
                put(' '); put_num(vr_n_fr_rec);
            }
            if cmd == 'W' {
                let s = 0;
                while s < vr_fr_n fuel 4 {
                    let h = rfr_hdr(s);
                    put(' '); put_num(load64(h + 40)); put(47); put_num(load64(h + 72)); put(47); put_num(load64(h + 80));
                    put(47); put_num(load64(h)); put(47); put_num(load64(h + 8)); put(47); put_num(load64(h + 88));
                    s = s + 1;
                }
            }
            put(10); flush();
        }
    }
    w = 0;
    while w < vr_fr_n fuel 4 {
        syscall6(62, rwp_pid[w], 15, 0, 0, 0, 0);
        syscall6(61, rwp_pid[w], bufaddr(rwp_st), 0, 0, 0, 0);
        w = w + 1;
    }
    return 0;
}
