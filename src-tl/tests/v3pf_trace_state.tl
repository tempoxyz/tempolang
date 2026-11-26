// v3pf_trace_state.tl: a test-only state front (tests/node/v3_pf_keys/run.sh
// builds the offline builder with STATE_API naming it, in place of
// node/state_api.tl): every node/iface.tl state call forwards to the
// backend's bk_state_* as there, and every read the executor makes of the
// state (an exec-table miss) is printed with the transaction it belongs to,
// "PFR <tx> A <addr>" or "PFR <tx> S <addr> <slot>" (tx 0: before the
// block's first transaction), after "PFX <tx> ..." naming each transaction
// when its first read comes: the keys node/state_disk3_pf.tl derives for it
// (v3k_*) as "PFK <tx> A <addr>" / "PFK <tx> S <addr> <slot>". Never linked
// into a node. @legacy like the backends it calls.

var pft_last: u64;
var pft_n: u64;
var pft_blk: u64;

fn pft_hex(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4096 {
        let b = load8(p + i);
        let h = b >> 4;
        let l = b & 15;
        if h < 10 { put(48 + h); } else { put(87 + h); }
        if l < 10 { put(48 + l); } else { put(87 + l); }
        i = i + 1;
    }
    return 0;
}

// The transaction the handler runs now: a new one gets its number and its
// derived keys printed.
fn pft_tx() -> u64 {
    if hd_ctx_tx == 0 {
        return 0;
    }
    if hd_ctx_tx != pft_last {
        if pft_last == 0 && hd_env != 0 {
            // the block's fee keys, once its beneficiary is known
            v3k_reset();
            v3k_block_fees(hd_env + BE_COINBASE, v3k_c20(0x20c00000, 0));
            pft_keys(0);
        }
        pft_last = hd_ctx_tx;
        pft_n = pft_n + 1;
        v3k_from_tx(hd_ctx_tx, hd_snd());
        pft_keys(pft_n);
    }
    return pft_n;
}

// The derived keys, "PFK <tx> ..."
fn pft_keys(t: u64) -> u64 {
    if 1 == 1 {
        let i = 0;
        while i < v3k_n fuel 4096 {
            put(80); put(70); put(75); put(32); put_num(t); put(32);
            let e = v3k_ep(i);
            if load64(e) == 1 {
                put(65); put(32); pft_hex(e + 8, 20);
            } else {
                put(83); put(32); pft_hex(e + 8, 20); put(32); pft_hex(e + 32, 32);
            }
            put(10);
            i = i + 1;
        }
    }
    return 0;
}

fn pft_a(c: u64, addr20: u64) -> u64 {
    let t = pft_tx();
    put(80); put(70); put(82); put(32); put_num(t); put(32); put(c); put(32); pft_hex(addr20, 20); put(10);
    return 0;
}

fn pft_s(addr20: u64, slot32: u64) -> u64 {
    let t = pft_tx();
    put(80); put(70); put(82); put(32); put_num(t); put(32); put(83); put(32); pft_hex(addr20, 20); put(32); pft_hex(slot32, 32); put(10);
    return 0;
}

var pft_zero: [u8; 32];
var pft_w: [u8; 64];

// The fields admission holds, from the decoded transaction (as
// node/handler.tl reads them): fee token, calls, the expiring nonce hash.
fn v3k_from_tx(tx: u64, snd: u64) -> u64 {
    v3k_reset();
    let ty = TxType(pool_o(tx));
    let s = pool_v(tx);
    let aa = ty == TxType.Tempo;
    let has = 0;
    let ftp = bufaddr(pft_zero);
    if aa {
        let ft = fld(s, T_FEE_TOKEN);
        if pool_p(ft) != 0 && pool_l(ft) == 20 {
            has = 1;
            ftp = pool_span(ft, 20);
        }
    }
    v3k_tx(snd, snd, ftp, has);
    hd_calls_of(tx);
    let k = 0;
    while k < hd_ncalls fuel 1024 {
        if hd_cto[k] != 0 {
            let l = hd_clen[k];
            v3k_call(snd, hd_cto_at(k), hd_cdata_at(k, l), l);
        }
        k = k + 1;
    }
    if aa {
        let nk = fld(s, 6);
        if pool_l(nk) == 32 {
            let p = pool_span(nk, 32);
            let ff = 1;
            let i = 0;
            while i < 32 fuel 32 {
                if load8(p + i) != 255 { ff = 0; }
                i = i + 1;
            }
            if ff == 1 {
                v3k_expiring(hd_chctx_get());
            }
        }
    }
    return 0;
}

fn state_begin_block(number: u64, parent_root32: u64) -> u64 {
    put(80); put(70); put(66); put(32); put_num(number); put(10);
    pft_last = 0;
    // the handler names the next transaction when it starts it: until
    // then, reads are the block's own (tx 0), not the last block's last
    hd_ctx_tx = 0;
    let r = bk_state_begin_block(number, parent_root32);
    // the block's own keys (tx 0): its accounts and the ring from the
    // pointer's value now (a read the trace does not print)
    let w = bufaddr(pft_w);
    hd_zero(w, 32);
    store8(w + 31, 3);
    bk_state_sload(v3k_nonce(), w, w + 32);
    v3k_reset();
    let ptr = 0;
    let j = 56;
    while j < 64 fuel 8 {
        ptr = (ptr << 8) | load8(w + j);
        j = j + 1;
    }
    v3k_block(ptr, 2100);
    pft_keys(0);
    return r;
}
fn state_commit() -> u64 { return bk_state_commit(); }
fn state_abort() -> u64 { return bk_state_abort(); }
fn state_account(addr20: u64, bal32: u64, codehash32: u64) -> u64 { pft_a(65, addr20); return bk_state_account(addr20, bal32, codehash32); }
fn state_set_account(addr20: u64, nonce: Nonce, bal32: u64, codehash32: u64) -> u64 { return bk_state_set_account(addr20, nonce, bal32, codehash32); }
fn state_sload(addr20: u64, slot32: u64, out32: u64) -> u64 { pft_s(addr20, slot32); return bk_state_sload(addr20, slot32, out32); }
fn state_sstore(addr20: u64, slot32: u64, val32: u64) -> u64 { return bk_state_sstore(addr20, slot32, val32); }
fn state_code(codehash32: u64) -> u64 { return bk_state_code(codehash32); }
fn state_set_code(addr20: u64, code: u64, code_len: u64) -> u64 { return bk_state_set_code(addr20, code, code_len); }
fn state_config_commitment(addr20: u64, out32: u64) -> u64 { pft_a(67, addr20); return bk_state_config_commitment(addr20, out32); }
fn state_set_config_commitment(addr20: u64, h32: u64) -> u64 { return bk_state_set_config_commitment(addr20, h32); }
fn state_exists(addr20: u64) -> u64 { pft_a(69, addr20); return bk_state_exists(addr20); }
fn state_has_storage(addr20: u64) -> u64 { pft_a(72, addr20); return bk_state_has_storage(addr20); }
fn state_destroy(addr20: u64) -> u64 { return bk_state_destroy(addr20); }
@legacy;
