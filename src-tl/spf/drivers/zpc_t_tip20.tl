// zpc TIP-20 scenario driver: the same steps as the Rust probe (/tmp/zpc_probe,
// see the lane result): init, mint, approve+transfer_from+burn, then external
// calls through zpc_call. Prints one line per step. Arg: spec (11, 12 or 13; default 13).
var zd_buf: [u8; 4096];
var zd_n: u64;
var zd_arg: [u8; 16];

fn zd_hexval(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    return c - 'a' + 10;
}

// Packs a hex string given as up to 8 u64 chunks of 8 chars... simpler: append bytes.
fn zd_b(v: u64) -> u64 {
    zd_buf[zd_n] = v;
    zd_n = zd_n + 1;
    return 0;
}

fn zd_sel(s: u64) -> u64 {
    zd_n = 0;
    zd_b((s >> 24) & 255);
    zd_b((s >> 16) & 255);
    zd_b((s >> 8) & 255);
    zd_b(s & 255);
    return 0;
}

// Appends a word: 12 zero bytes then 20 bytes of rep (an address of repeated byte), or a u64.
fn zd_addr_rep(b: u64) -> u64 {
    let i = 0;
    while i < 12 fuel 12 {
        zd_b(0);
        i = i + 1;
    }
    i = 0;
    while i < 20 fuel 20 {
        zd_b(b);
        i = i + 1;
    }
    return 0;
}

fn zd_u64w(v: u64) -> u64 {
    let i = 0;
    while i < 24 fuel 24 {
        zd_b(0);
        i = i + 1;
    }
    i = 0;
    while i < 8 fuel 8 {
        zd_b((v >> (56 - 8 * i)) & 255);
        i = i + 1;
    }
    return 0;
}

fn zd_w(w: u64) -> u64 {
    let t = zd_tmp;
    w_to_be(t, 0, w);
    let i = 0;
    while i < 32 fuel 32 {
        zd_b(load8(t + i));
        i = i + 1;
    }
    return 0;
}

var zd_tmp: u64;

fn zd_puts8(s: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        let c = (s >> (8 * i)) & 255;
        if c == 0 {
            return 0;
        }
        put(c);
        i = i + 1;
    }
    return 0;
}

fn zd_pack(a: u64, b: u64, c: u64, d: u64, e: u64, f: u64, g: u64, h: u64) -> u64 {
    return a | (b << 8) | (c << 16) | (d << 24) | (e << 32) | (f << 40) | (g << 48) | (h << 56);
}

fn zd_hex(p: u64, n: u64) -> u64 {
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

fn zd_call(n1: u64, n2: u64, caller: u64, direct: u64, gas: u64) -> u64 {
    let inp = zd_tmp + 64;
    let i = 0;
    while i < zd_n fuel 4096 {
        store8(inp + i, zd_buf[i]);
        i = i + 1;
    }
    let st = zpc_call(zd_tok, caller, inp, zd_n, gas, 0, direct);
    zd_puts8(zd_pack('c', 'a', 'l', 'l', ' ', 0, 0, 0));
    zd_puts8(n1);
    zd_puts8(n2);
    put(' ');
    let gu = zpc_gas_used;
    if st == 0 {
        zd_puts8(zd_pack('o', 'k', 0, 0, 0, 0, 0, 0));
    } else if st == 1 {
        zd_puts8(zd_pack('r', 'e', 'v', 'e', 'r', 't', 0, 0));
    } else if st == 2 {
        zd_puts8(zd_pack('h', 'a', 'l', 't', 0, 0, 0, 0));
        gu = 0;
    } else {
        zd_puts8(zd_pack('f', 'a', 't', 'a', 'l', 0, 0, 0));
        put(' ');
        put_num(zpc_fatal);
        put(10);
        return 0;
    }
    zd_puts8(zd_pack(' ', 'g', 'a', 's', '=', 0, 0, 0));
    put_num(gu);
    zd_puts8(zd_pack(' ', 'r', 'e', 'f', 'u', 'n', 'd', '='));
    put_num(zpc_refund);
    zd_puts8(zd_pack(' ', 'o', 'u', 't', '=', 0, 0, 0));
    zd_hex(zpc_out, zpc_out_len);
    put(10);
    return 0;
}

var zd_tok: u64;

fn zd_step(name: u64, r: u64) -> u64 {
    zd_puts8(name);
    put(' ');
    put_num(r);
    zd_puts8(zd_pack(' ', 'g', 'a', 's', '=', 0, 0, 0));
    put_num(zc_gas_used());
    zd_puts8(zd_pack(' ', 'r', 'e', 'f', 'u', 'n', 'd', '='));
    put_num(zc_refund);
    put(10);
    return 0;
}

// "G" (Genesis = gas.tl TEMPO_T0), "T0", "T1", "T1A", "T1B", "T1C", "T2" .. "T13".
fn zd_spec_arg() -> u64 {
    if zd_arg[0] != 'T' {
        return TEMPO_T0;
    }
    let n = 0;
    let i = 1;
    while zd_arg[i] >= '0' && zd_arg[i] <= '9' fuel 3 {
        n = n * 10 + zd_arg[i] - '0';
        i = i + 1;
    }
    if n == 0 {
        return TEMPO_T0;
    }
    if n == 1 {
        if zd_arg[i] == 'A' { return TEMPO_T1A; }
        if zd_arg[i] == 'B' { return TEMPO_T1B; }
        if zd_arg[i] == 'C' { return TEMPO_T1C; }
        return TEMPO_T1;
    }
    return TEMPO_T2 + n - 2;
}

fn main() -> u64 {
    exec_init();
    zpc_init();
    sx_reset();
    let spec = TEMPO_T13;
    if argc() > 1 {
        argv(1, zd_arg, 0, 16);
        spec = zd_spec_arg();
    }
    gas_set_fork(FORK_OSAKA, spec);
    w_set64(ev_env + 32 * ENV_CHAINID, 1);
    zd_tmp = arena_alloc(8192);
    zd_tok = w_new();
    zc_addr3(zd_tok, 0x20C00000, 0, 1);
    let pusd = w_new();
    zc_addr3(pusd, 0x20C00000, 0, 0);
    let inbox = w_new();
    zc_addr3(inbox, 0x1c000000, 0, 1);
    let outbox = w_new();
    zc_addr3(outbox, 0x1c000000, 0, 2);
    let user = w_new();
    zc_addr3(user, 0x11111111, 0x1111111111111111, 0x1111111111111111);
    let other = w_new();
    zc_addr3(other, 0x22222222, 0x2222222222222222, 0x2222222222222222);
    let nm = zd_tmp + 4096;
    store64(nm, zd_pack('Z', 'o', 'n', 'e', ' ', 'U', 'S', 'D'));
    let sy = nm + 16;
    store64(sy, zd_pack('Z', 'U', 'S', 'D', 0, 0, 0, 0));
    let cu = nm + 32;
    store64(cu, zd_pack('U', 'S', 'D', 0, 0, 0, 0, 0));
    // init (unbounded gas)
    zc_gas_begin(ZC_MAX, 0);
    let r = zt_initialize(zd_tok, inbox, nm, 8, sy, 4, cu, 3, pusd, inbox);
    if r == 0 {
        r = zt_grant_role(zd_tok, inbox, zt_issuer);
    }
    if r == 0 {
        r = zt_grant_role(zd_tok, outbox, zt_issuer);
    }
    zd_step(zd_pack('i', 'n', 'i', 't', 0, 0, 0, 0), r);
    zc_gas_begin(1000000, 0);
    let amt = w_new();
    w_set64(amt, 1000);
    r = zt_mint(zd_tok, inbox, user, amt);
    zd_step(zd_pack('m', 'i', 'n', 't', 0, 0, 0, 0), r);
    zc_gas_begin(1000000, 0);
    w_set64(amt, 500);
    // approve(user -> outbox, 500) internals: keychain check + allowance write + event
    let s = w_new();
    zt_allow_slot(s, user, outbox);
    let old = w_new();
    r = zs_sload(zd_tok, s, old);
    if r == 0 {
        r = zk_authorize_approve(user, zd_tok, old, amt);
    }
    if r == 0 {
        zt_allow_slot(s, user, outbox);
        r = zs_sstore(zd_tok, s, amt);
    }
    if r == 0 {
        r = zt_emit_approval(zd_tok, user, outbox, amt);
    }
    if r == 0 {
        w_set64(amt, 300);
        r = zt_transfer_from(zd_tok, outbox, user, outbox, amt);
    }
    if r == 0 {
        w_set64(amt, 300);
        r = zt_burn(zd_tok, outbox, amt);
    }
    zd_step(zd_pack('x', 'f', 'e', 'r', '_', 'b', 'r', 'n'), r);
    let G = 1000000;
    zd_sel(0x70a08231); zd_addr_rep(0x11);
    zd_call(zd_pack('b', 'a', 'l', 'a', 'n', 'c', 'e', 'O'), zd_pack('f', '_', 's', 'e', 'l', 'f', 0, 0), user, 1, G);
    zd_sel(0x70a08231); zd_addr_rep(0x11);
    zd_call(zd_pack('b', 'a', 'l', 'a', 'n', 'c', 'e', 'O'), zd_pack('f', '_', 'o', 't', 'h', 'e', 'r', 0), other, 1, G);
    zd_sel(0x06fdde03);
    zd_call(zd_pack('n', 'a', 'm', 'e', 0, 0, 0, 0), 0, other, 1, G);
    zd_sel(0x95d89b41);
    zd_call(zd_pack('s', 'y', 'm', 'b', 'o', 'l', 0, 0), 0, other, 1, G);
    zd_sel(0x313ce567);
    zd_call(zd_pack('d', 'e', 'c', 'i', 'm', 'a', 'l', 's'), 0, other, 1, G);
    zd_sel(0x18160ddd);
    zd_call(zd_pack('t', 'o', 't', 'a', 'l', 'S', 'u', 'p'), zd_pack('p', 'l', 'y', 0, 0, 0, 0, 0), other, 1, G);
    zd_sel(0x9c4bad29);
    zd_call(zd_pack('t', 'r', 'a', 'n', 's', 'f', 'e', 'r'), zd_pack('P', 'o', 'l', 'i', 'c', 'y', 'I', 'd'), other, 1, G);
    zd_sel(0x7d0819b7);
    zd_call(zd_pack('n', 'e', 'x', 't', 'Q', 'u', 'o', 't'), zd_pack('e', 0, 0, 0, 0, 0, 0, 0), other, 1, G);
    zd_sel(0x095ea7b3); zd_addr_rep(0x22); zd_u64w(1000);
    zd_call(zd_pack('a', 'p', 'p', 'r', 'o', 'v', 'e', 0), 0, user, 1, G);
    zd_sel(0xdd62ed3e); zd_addr_rep(0x11); zd_addr_rep(0x22);
    zd_call(zd_pack('a', 'l', 'l', 'o', 'w', 'a', 'n', 'c'), zd_pack('e', 0, 0, 0, 0, 0, 0, 0), other, 1, G);
    zd_sel(0xa9059cbb); zd_addr_rep(0x22); zd_u64w(1);
    zd_call(zd_pack('t', 'r', 'a', 'n', 's', 'f', 'e', 'r'), 0, user, 1, G);
    zd_sel(0x40c10f19); zd_addr_rep(0x22); zd_u64w(1);
    zd_call(zd_pack('m', 'i', 'n', 't', 0, 0, 0, 0), 0, user, 1, G);
    zd_sel(0xdeadbeef);
    zd_call(zd_pack('u', 'n', 'k', 'n', 'o', 'w', 'n', 0), 0, user, 1, G);
    zd_n = 2;
    zd_buf[0] = 0xde;
    zd_buf[1] = 0xad;
    zd_call(zd_pack('s', 'h', 'o', 'r', 't', 0, 0, 0), 0, user, 1, G);
    zd_sel(0xac4ab3fb); zd_w(inbox); zd_w(zt_issuer);
    zd_call(zd_pack('h', 'a', 's', 'R', 'o', 'l', 'e', 0), 0, user, 1, G);
    zd_sel(0x18160ddd);
    zd_call(zd_pack('d', 'e', 'l', 'e', 'g', 'a', 't', 'e'), 0, user, 0, G);
    zd_sel(0x70a08231); zd_addr_rep(0x11);
    zd_buf[4] = 0xff;
    zd_call(zd_pack('d', 'i', 'r', 't', 'y', '_', 'a', 'd'), zd_pack('d', 'r', 0, 0, 0, 0, 0, 0), user, 1, G);
    zd_sel(0x06fdde03);
    zd_call(zd_pack('l', 'o', 'w', 'g', 'a', 's', '_', 'n'), zd_pack('a', 'm', 'e', 0, 0, 0, 0, 0), other, 1, 2200);
    flush();
    return 0;
}

@legacy;
