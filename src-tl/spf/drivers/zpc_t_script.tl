// zpc script driver: replays a script written by the Rust probe
// (/tmp/zpc_probe, bin inbox: see the lane result) and prints the same
// result lines: call results with their logs, and storage reads.
// Script lines: spec <G|Tn>, env <number> <timestamp> <millis> <chainid>,
// portal <addr20>, l1 <addr20> <slot32> <val32>, l1reset, inittempo <hash32> <number>,
// tx <hash32> <payer20>, call <label> <addr20> <caller20> <gas> <static> <hex|->,
// sload <addr20> <slot32>.
var zs_pos: u64;
var zs_buf: u64;      // scratch bytes (64 KB)
var zs_lg: u64;       // logs printed so far
var zs_l1: u64;       // L1 table: (addr20 pad 32, slot 32, val 32) entries
var zs_nl1: u64;

fn zs_skip() -> u64 {
    while at(zs_pos) == ' ' fuel 1048576 {
        zs_pos = zs_pos + 1;
    }
    return 0;
}

// Reads a token; returns its start (end at zs_pos).
fn zs_tok() -> u64 {
    zs_skip();
    let s = zs_pos;
    while at(zs_pos) != ' ' && at(zs_pos) != 10 && at(zs_pos) != 0 fuel 1048576 {
        zs_pos = zs_pos + 1;
    }
    return s;
}

fn zs_hv(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    return c - 'a' + 10;
}

// Hex token into dst; returns byte count ("-" = 0).
fn zs_hex(dst: u64) -> u64 {
    let s = zs_tok();
    if at(s) == '-' {
        return 0;
    }
    let n = (zs_pos - s) / 2;
    let i = 0;
    while i < n fuel 1048576 {
        store8(dst + i, zs_hv(at(s + 2 * i)) * 16 + zs_hv(at(s + 2 * i + 1)));
        i = i + 1;
    }
    return n;
}

fn zs_num() -> u64 {
    let s = zs_tok();
    let v = 0;
    let i = s;
    while i < zs_pos fuel 32 {
        v = v * 10 + (at(i) - '0');
        i = i + 1;
    }
    return v;
}

fn zs_eol() -> u64 {
    while at(zs_pos) != 10 && at(zs_pos) != 0 fuel 1048576 {
        zs_pos = zs_pos + 1;
    }
    if at(zs_pos) == 10 {
        zs_pos = zs_pos + 1;
    }
    return 0;
}

fn zs_word_is(s: u64, a: u64, b: u64) -> u64 {
    // compares token at s (length zs_pos - s) with packed chars a (<= 8 chars) + b
    let n = zs_pos - s;
    let i = 0;
    while i < n fuel 16 {
        let c = 0;
        if i < 8 {
            c = (a >> (8 * i)) & 255;
        } else {
            c = (b >> (8 * (i - 8))) & 255;
        }
        if c != at(s + i) {
            return 0;
        }
        i = i + 1;
    }
    if n < 8 {
        return ((a >> (8 * n)) & 255) == 0;
    }
    if n < 16 {
        return ((b >> (8 * (n - 8))) & 255) == 0;
    }
    return 1;
}

fn zs_pk(a: u64, b: u64, c: u64, d: u64, e: u64, f: u64, g: u64, h: u64) -> u64 {
    return a | (b << 8) | (c << 16) | (d << 24) | (e << 32) | (f << 40) | (g << 48) | (h << 56);
}

fn zs_puthex(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        let v = load8(p + i);
        let hi = v >> 4;
        let lo = v & 15;
        if hi < 10 { put('0' + hi); } else { put('a' + hi - 10); }
        if lo < 10 { put('0' + lo); } else { put('a' + lo - 10); }
        i = i + 1;
    }
    return 0;
}

fn zs_puts(s: u64, e: u64) -> u64 {
    let i = s;
    while i < e fuel 1024 {
        put(at(i));
        i = i + 1;
    }
    return 0;
}

fn zs_str(a: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        let c = (a >> (8 * i)) & 255;
        if c == 0 {
            return 0;
        }
        put(c);
        i = i + 1;
    }
    return 0;
}

fn zs_print_logs() -> u64 {
    lg_sync();
    let n = lg_count();
    while zs_lg < n fuel 100000 {
        let k = zs_lg;
        zs_str(zs_pk('l', 'o', 'g', ' ', 0, 0, 0, 0));
        zs_puthex(lg_addr(k), 20);
        put(' ');
        put_num(lg_ntop(k));
        let t = 0;
        while t < lg_ntop(k) fuel 4 {
            put(' ');
            zs_puthex(lg_topic(k, t), 32);
            t = t + 1;
        }
        put(' ');
        zs_puthex(lg_data(k), lg_dlen(k));
        put(10);
        zs_lg = zs_lg + 1;
    }
    if zs_lg > n {
        zs_lg = n;
    }
    return 0;
}

// tempo_db stand-in over the script's l1 lines (any block).
fn tdb_read_storage(account20: u64, slot32: u64, block: u64, out32: u64) -> u64 {
    let i = zs_nl1;
    while i > 0 fuel 4096 {
        i = i - 1;
        let e = zs_l1 + 96 * i;
        if zc_beq(e, account20, 20) && zc_beq(e + 32, slot32, 32) {
            zc_bcopy(out32, e + 64, 32);
            return 0;
        }
    }
    zc_bzero(out32, 32);
    return 0;
}

var zx_soft: u64;
var zx_first: u64;     // zevm_iface.tl's block error flag (zpc_l1_read_unmetered)

fn zx_has_code(i: u64) -> u64 {
    return sx_clen[i] != 0;
}

fn zs_spec(s: u64) -> u64 {
    if at(s) != 'T' {
        return Fork.T0;
    }
    let n = 0;
    let i = s + 1;
    while at(i) >= '0' && at(i) <= '9' fuel 3 {
        n = n * 10 + at(i) - '0';
        i = i + 1;
    }
    if n == 0 {
        return Fork.T0;
    }
    if n == 1 {
        if at(i) == 'A' { return Fork.T1A; }
        if at(i) == 'B' { return Fork.T1B; }
        if at(i) == 'C' { return Fork.T1C; }
        return Fork.T1;
    }
    return Fork.T2 + n - 2;
}

// Prints "hook <label> <rc> gas=<used>" for the handler hooks (label = last token).
fn zs_hook_end(rc: u64) -> u64 {
    let ls = zs_tok();
    let le = zs_pos;
    zs_str(zs_pk('h', 'o', 'o', 'k', ' ', 0, 0, 0));
    zs_puts(ls, le);
    put(' ');
    put_num(rc);
    zs_str(zs_pk(' ', 'g', 'a', 's', '=', 0, 0, 0));
    put_num(zc_gas_used());
    put(10);
    zs_print_logs();
    return 0;
}

@grant(rawstate) fn main() -> u64 {
    exec_init();
    zpc_init();
    sx_reset();
    read_all();
    zs_buf = arena_alloc(65536);
    zks_init();
    zs_l1 = arena_alloc(96 * 4096);
    let w1 = w_new();
    let w2 = w_new();
    let w3 = w_new();
    while zs_pos < len fuel MAX_SRC {
        let c = zs_tok();
        if zs_word_is(c, zs_pk('s', 'p', 'e', 'c', 0, 0, 0, 0), 0) {
            let s = zs_tok();
            gas_set_fork(FORK_OSAKA, Fork(zs_spec(s)));
        } else if zs_word_is(c, zs_pk('e', 'n', 'v', 0, 0, 0, 0, 0), 0) {
            w_set64(ev_env + 32 * ENV_NUMBER, zs_num());
            w_set64(ev_env + 32 * ENV_TIMESTAMP, zs_num());
            zpc_set_millis(zs_num());
            w_set64(ev_env + 32 * ENV_CHAINID, zs_num());
        } else if zs_word_is(c, zs_pk('p', 'o', 'r', 't', 'a', 'l', 0, 0), 0) {
            zs_hex(zs_buf);
            zpc_l1_set_portal(zs_buf);
        } else if zs_word_is(c, zs_pk('l', '1', 'r', 'e', 's', 'e', 't', 0), 0) {
            zpc_l1_reset();
        } else if zs_word_is(c, zs_pk('l', '1', 0, 0, 0, 0, 0, 0), 0) {
            let e = zs_l1 + 96 * zs_nl1;
            zs_hex(e);
            zs_hex(e + 32);
            zs_hex(e + 64);
            zs_nl1 = zs_nl1 + 1;
        } else if zs_word_is(c, zs_pk('i', 'n', 'i', 't', 't', 'e', 'm', 'p'), zs_pk('o', 0, 0, 0, 0, 0, 0, 0)) {
            zs_hex(zs_buf);
            w_from_be(w1, zs_buf, 0, 32);
            let nb = zs_num();
            zc_gas_begin(ZC_MAX, 0);
            let a = w_new();
            zc_addr3(a, 0x1c000000, 0, 0);
            zs_initialize(a);
            zts_write(w1, nb);
        } else if zs_word_is(c, zs_pk('z', 's', 't', 'o', 'r', 'e', 0, 0), 0) {
            zs_hex(zs_buf);
            zc_addr_load(w1, zs_buf);
            zs_hex(zs_buf);
            w_from_be(w2, zs_buf, 0, 32);
            zs_hex(zs_buf);
            w_from_be(w3, zs_buf, 0, 32);
            sto_set(sx_slot(w1), w2, w3);
        } else if zs_word_is(c, zs_pk('n', 'o', 'n', 'c', 'e', 'i', 'n', 'c'), 0) {
            zs_hex(zs_buf);
            zc_addr_load(w1, zs_buf);
            zs_hex(zs_buf);
            w_from_be(w2, zs_buf, 0, 32);
            let rc = zpc_nonce_increment(w1, w2);
            if rc != 0 {
                rc = 1;
            }
            zs_hook_end(rc);
        } else if zs_word_is(c, zs_pk('e', 'x', 'p', 'n', 'o', 'n', 'c', 'e'), 0) {
            zs_hex(zs_buf);
            let vb = zs_num();
            let rc2 = zpc_expiring_nonce_check(zs_buf, vb);
            if rc2 != 0 {
                rc2 = 1;
            }
            zs_hook_end(rc2);
        } else if zs_word_is(c, zs_pk('f', 'e', 'e', 'p', 'r', 'e', 0, 0), 0) {
            zs_hex(zs_buf);
            zc_addr_load(w1, zs_buf);
            zs_hex(zs_buf);
            zc_addr_load(w2, zs_buf);
            zs_hex(zs_buf);
            w_from_be(w3, zs_buf, 0, 32);
            zs_hex(zs_buf);
            let wb = w_new();
            zc_addr_load(wb, zs_buf);
            let rc3 = zpc_fm_collect_pre(w1, w2, w3, wb);
            zs_hook_end(rc3);
        } else if zs_word_is(c, zs_pk('f', 'e', 'e', 'p', 'o', 's', 't', 0), 0) {
            zs_hex(zs_buf);
            zc_addr_load(w1, zs_buf);
            zs_hex(zs_buf);
            w_from_be(w2, zs_buf, 0, 32);
            zs_hex(zs_buf);
            w_from_be(w3, zs_buf, 0, 32);
            zs_hex(zs_buf);
            let wt = w_new();
            zc_addr_load(wt, zs_buf);
            zs_hex(zs_buf);
            let wb2 = w_new();
            zc_addr_load(wb2, zs_buf);
            let rc4 = zpc_fm_collect_post(w1, w2, w3, wt, wb2);
            zs_hook_end(rc4);
        } else if zs_word_is(c, zs_pk('k', 'c', 'o', 'r', 'i', 'g', 'i', 'n'), 0) {
            zs_hex(zs_buf);
            zc_addr_load(w1, zs_buf);
            zpc_keychain_set_tx_origin(w1);
            zc_gas_begin(ZC_MAX, 0);
            zc_use(100);                 // the reference's t_write (a metered TSTORE)
            zs_hook_end(0);
        } else if zs_word_is(c, zs_pk('k', 'c', 't', 'x', 'k', 'e', 'y', 0), 0) {
            zs_hex(zs_buf);
            zc_addr_load(w1, zs_buf);
            zpc_keychain_set_tx_key(w1);
            zc_gas_begin(ZC_MAX, 0);
            zc_use(100);
            zs_hook_end(0);
        } else if zs_word_is(c, zs_pk('k', 'c', 'a', 'u', 't', 'h', 0, 0), 0) {
            // kcauth <sender> <key> <type> <expiry> <has_limits> <n> (<token> <amount32> <period>)* <has_calls> <is_admin> <has_witness> <witness32> <gas> <label>
            zs_hex(zs_buf);
            zc_addr_load(w1, zs_buf);
            zs_hex(zs_buf);
            zc_addr_load(ztx_ka_key_id, zs_buf);
            ztx_ka_key_type = zs_num();
            ztx_ka_expiry = zs_num();
            ztx_ka_has_limits = zs_num();
            ztx_ka_limits_n = zs_num();
            let li = 0;
            while li < ztx_ka_limits_n fuel 64 {
                let e = zks_lim + 72 * li;
                zs_hex(zs_buf);
                zc_addr_load(e, zs_buf);
                zs_hex(zs_buf);
                w_from_be(e + 32, zs_buf, 0, 32);
                store64(e + 64, zs_num());
                li = li + 1;
            }
            ztx_ka_has_calls = zs_num();
            ztx_ka_calls_n = 0;
            ztx_ka_is_admin = zs_num();
            ztx_ka_has_witness = zs_num();
            zs_hex(zs_buf);
            w_from_be(ztx_ka_witness, zs_buf, 0, 32);
            let g = zs_num();
            let rc5 = zpc_keychain_authorize(w1, g);
            if rc5 != 0 {
                rc5 = 1;
            }
            zs_hook_end(rc5);
        } else if zs_word_is(c, zs_pk('t', 'x', 0, 0, 0, 0, 0, 0), 0) {
            zs_hex(zs_buf);
            zs_hex(zs_buf + 32);
            zpc_set_tx(zs_buf, zs_buf + 32);
        } else if zs_word_is(c, zs_pk('c', 'a', 'l', 'l', 0, 0, 0, 0), 0) {
            let ls = zs_tok();
            let le = zs_pos;
            zs_hex(zs_buf);
            zc_addr_load(w1, zs_buf);
            zs_hex(zs_buf);
            zc_addr_load(w2, zs_buf);
            let gas = zs_num();
            let st = zs_num();
            let n = zs_hex(zs_buf);
            let r = zpc_call(w1, w2, zs_buf, n, gas, st, 1);
            zs_str(zs_pk('c', 'a', 'l', 'l', ' ', 0, 0, 0));
            zs_puts(ls, le);
            put(' ');
            if r == 3 {
                zs_str(zs_pk('f', 'a', 't', 'a', 'l', 0, 0, 0));
                put(10);
            } else {
                let gu = zpc_gas_used;
                if r == 0 {
                    zs_str(zs_pk('o', 'k', 0, 0, 0, 0, 0, 0));
                } else if r == 1 {
                    zs_str(zs_pk('r', 'e', 'v', 'e', 'r', 't', 0, 0));
                } else {
                    zs_str(zs_pk('h', 'a', 'l', 't', 0, 0, 0, 0));
                    gu = 0;
                }
                zs_str(zs_pk(' ', 'g', 'a', 's', '=', 0, 0, 0));
                put_num(gu);
                zs_str(zs_pk(' ', 'r', 'e', 'f', 'u', 'n', 'd', '='));
                put_num(zpc_refund);
                zs_str(zs_pk(' ', 'o', 'u', 't', '=', 0, 0, 0));
                zs_puthex(zpc_out, zpc_out_len);
                put(10);
            }
            zs_print_logs();
        } else if zs_word_is(c, zs_pk('s', 'l', 'o', 'a', 'd', 0, 0, 0), 0) {
            zs_hex(zs_buf);
            zc_addr_load(w1, zs_buf);
            zs_hex(zs_buf + 32);
            w_from_be(w2, zs_buf + 32, 0, 32);
            sto_get(sx_slot(w1), w2, w3);
            zs_str(zs_pk('s', 'l', 'o', 'a', 'd', ' ', 0, 0));
            zs_puthex(zs_buf, 20);
            put(' ');
            zs_puthex(zs_buf + 32, 32);
            put(' ');
            w_to_be(zs_buf + 64, 0, w3);
            zs_puthex(zs_buf + 64, 32);
            put(10);
        }
        zs_eol();
    }
    flush();
    return 0;
}
@legacy;
