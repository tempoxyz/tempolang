// ztx test driver (zone EVM lane): one case per stdin line.
//   <hex tx or ->            prints the line /tmp/ztx_oracle prints for it
//                            (see its line()): decode, fields, recovery
//   S <chain_id> <to> <data or -> <expected hex>   ztx_encode_system: ok / BAD
// Build: tlc build0 $(tests/evm/files.sh) src-tl/crypto/webauthn.tl
//   src-tl/spf/ztx.tl src-tl/spf/drivers/zevm_ztx_test.tl -o /tmp/ztx_test

var zt_in: u64;
var zt_n: u64;
var zt_p: u64;
var zt_buf: u64;
var zt_aux: u64;
var zt_w: u64;
var zt_w2: u64;
var zt_b32: u64;

fn zt_hexval(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    return c - 'A' + 10;
}

fn zt_digit(v: u64) -> u64 {
    if v < 10 {
        return '0' + v;
    }
    return 'a' + v - 10;
}

// Reads a hex token at zt_p into dst; returns its byte length ('-' = 0).
fn zt_tok_hex(dst: u64) -> u64 {
    while zt_p < zt_n && load8(zt_in + zt_p) == ' ' fuel 1099511627776 {
        zt_p = zt_p + 1;
    }
    if zt_p < zt_n && load8(zt_in + zt_p) == '-' {
        zt_p = zt_p + 1;
        return 0;
    }
    let k = 0;
    while zt_p + 1 < zt_n fuel 1099511627776 {
        let c = load8(zt_in + zt_p);
        if c == ' ' || c == 10 {
            break;
        }
        store8(dst + k, zt_hexval(c) * 16 + zt_hexval(load8(zt_in + zt_p + 1)));
        k = k + 1;
        zt_p = zt_p + 2;
    }
    return k;
}

fn zt_tok_u64() -> u64 {
    while zt_p < zt_n && load8(zt_in + zt_p) == ' ' fuel 1099511627776 {
        zt_p = zt_p + 1;
    }
    let v = 0;
    while zt_p < zt_n fuel 64 {
        let c = load8(zt_in + zt_p);
        if c == ' ' || c == 10 {
            break;
        }
        v = (v << 4) | zt_hexval(c);
        zt_p = zt_p + 1;
    }
    return v;
}

fn zt_sp() -> u64 {
    put(' ');
    return 0;
}

fn zt_bytes(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        let b = load8(p + i);
        put(zt_digit(b >> 4));
        put(zt_digit(b & 15));
        i = i + 1;
    }
    return 0;
}

fn zt_hex64(v: u64) -> u64 {
    if v >= 16 {
        zt_hex64(v >> 4);
    }
    put(zt_digit(v & 15));
    return 0;
}

// A WORD as minimal hex ("0" for zero).
fn zt_word(w: u64) -> u64 {
    w_to_be(zt_b32, 0, w);
    let i = 0;
    while i < 31 fuel 32 {
        if load8(zt_b32 + i) != 0 {
            break;
        }
        i = i + 1;
    }
    let b = load8(zt_b32 + i);
    if b >= 16 {
        put(zt_digit(b >> 4));
    }
    put(zt_digit(b & 15));
    zt_bytes(zt_b32 + i + 1, 31 - i);
    return 0;
}

fn zt_addr(w: u64) -> u64 {
    w_to_be(zt_b32, 0, w);
    zt_bytes(zt_b32 + 12, 20);
    return 0;
}

fn zt_hash(p: u64, n: u64) -> u64 {
    keccak256(p, n, zt_b32);
    zt_bytes(zt_b32, 32);
    return 0;
}

fn zt_put_addr_at(o: u64, w: u64) -> u64 {
    w_to_be(zt_b32, 0, w);
    ztx_copy(zt_aux + o, zt_b32 + 12, 20);
    return o + 20;
}

fn zt_put_word_at(o: u64, w: u64) -> u64 {
    w_to_be(zt_aux, o, w);
    return o + 32;
}

fn zt_ka() -> u64 {
    zt_hex64(ztx_ka_chain_id);
    put(',');
    zt_hex64(ztx_ka_key_type);
    put(',');
    zt_addr(ztx_ka_key_id);
    put(',');
    zt_hex64(ztx_ka_expiry);
    put(',');
    if ztx_ka_has_limits == 1 {
        zt_hex64(ztx_ka_limits_n);
    } else {
        put('-');
    }
    put(',');
    if ztx_ka_has_calls == 1 {
        zt_hex64(ztx_ka_calls_n);
    } else {
        put('-');
    }
    put(',');
    if ztx_ka_has_witness == 1 {
        w_to_be(zt_b32, 0, ztx_ka_witness);
        zt_bytes(zt_b32, 32);
    } else {
        put('-');
    }
    put(',');
    zt_hex64(ztx_ka_is_admin);
    put(',');
    if ztx_ka_has_account == 1 {
        zt_addr(ztx_ka_account);
    } else {
        put('-');
    }
    put(',');
    if ztx_ka_recover(zt_w) == 0 {
        zt_addr(zt_w);
    } else {
        put('x');
    }
    put(',');
    zt_hex64(ztx_ka_sig_kind);
    put(',');
    let o = 0;
    let i = 0;
    while i < ztx_ka_limits_n fuel 100000 {
        let per = ztx_ka_limit(i, zt_w, zt_w2);
        o = zt_put_addr_at(o, zt_w);
        o = zt_put_word_at(o, zt_w2);
        let k = 0;
        while k < 8 fuel 8 {
            store8(zt_aux + o + k, (per >> (8 * (7 - k))) & 255);
            k = k + 1;
        }
        o = o + 8;
        i = i + 1;
    }
    zt_hash(zt_aux, o);
    put(',');
    o = 0;
    i = 0;
    while i < ztx_ka_calls_n fuel 100000 {
        let nr = ztx_ka_call(i, zt_w);
        o = zt_put_addr_at(o, zt_w);
        store8(zt_aux + o, nr);
        o = o + 1;
        let j = 0;
        while j < nr fuel 100000 {
            let sel = ztx_ka_rule(i, j);
            store8(zt_aux + o, sel >> 24);
            store8(zt_aux + o + 1, (sel >> 16) & 255);
            store8(zt_aux + o + 2, (sel >> 8) & 255);
            store8(zt_aux + o + 3, sel & 255);
            let nrc = ztx_ka_rule_nrecip;
            store8(zt_aux + o + 4, nrc);
            o = o + 5;
            let k = 0;
            while k < nrc fuel 100000 {
                ztx_ka_recipient(i, j, k, zt_w);
                o = zt_put_addr_at(o, zt_w);
                k = k + 1;
            }
            j = j + 1;
        }
        i = i + 1;
    }
    zt_hash(zt_aux, o);
    return 0;
}

fn zt_case(len: u64) -> u64 {
    let r = ztx_decode(zt_buf, len);
    if r != 0 {
        zt_hex64(r);
        return 0;
    }
    put('0');
    zt_sp();
    zt_hex64(ztx_type);
    zt_sp();
    if ztx_chain_id_set == 1 {
        zt_hex64(ztx_chain_id);
    } else {
        put('-');
    }
    zt_sp();
    zt_hex64(ztx_nonce);
    zt_sp();
    zt_hex64(ztx_gas_limit);
    zt_sp();
    zt_word(ztx_gas_price);
    zt_sp();
    zt_word(ztx_max_fee);
    zt_sp();
    if ztx_has_prio == 1 {
        zt_word(ztx_max_priority);
    } else {
        put('-');
    }
    zt_sp();
    if ztx_is_create == 1 {
        put('-');
    } else {
        zt_addr(ztx_to);
    }
    zt_sp();
    zt_word(ztx_value);
    zt_sp();
    zt_hash(ztx_input, ztx_input_len);
    zt_sp();
    zt_hex64(ztx_nal);
    zt_sp();
    zt_hex64(ztx_al_keys_total);
    zt_sp();
    let o = 0;
    let i = 0;
    while i < ztx_nal fuel 1099511627776 {
        o = zt_put_addr_at(o, ztx_al_addr(i));
        let k = 0;
        while k < ztx_al_nkeys(i) fuel 1099511627776 {
            o = zt_put_word_at(o, ztx_al_key(i, k));
            k = k + 1;
        }
        i = i + 1;
    }
    zt_hash(zt_aux, o);
    zt_sp();
    zt_hex64(ztx_auth_n);
    zt_sp();
    if ztx_auth_n == 0 {
        put('-');
    }
    i = 0;
    while i < ztx_auth_n fuel 1099511627776 {
        if i > 0 {
            put(',');
        }
        if ztx_auth_recover(i, zt_w) == 0 {
            zt_addr(zt_w);
        } else {
            put('x');
        }
        i = i + 1;
    }
    zt_sp();
    zt_bytes(ztx_hash, 32);
    zt_sp();
    zt_bytes(ztx_sig_hash, 32);
    if ztx_type == 0x76 {
        zt_sp();
        zt_hex64(ztx_ncalls);
        zt_sp();
        o = 0;
        i = 0;
        while i < ztx_ncalls fuel 1099511627776 {
            if ztx_call_create(i) == 1 {
                store8(zt_aux + o, 0);
                o = o + 1;
            } else {
                store8(zt_aux + o, 1);
                o = zt_put_addr_at(o + 1, ztx_call_to(i));
            }
            o = zt_put_word_at(o, ztx_call_value(i));
            o = o + ztx_copy(zt_aux + o, ztx_call_input(i), ztx_call_input_len(i));
            i = i + 1;
        }
        zt_hash(zt_aux, o);
        zt_sp();
        zt_word(ztx_nonce_key);
        zt_sp();
        zt_hex64(ztx_valid_before);
        zt_sp();
        zt_hex64(ztx_valid_after);
        zt_sp();
        if ztx_fee_token_set == 1 {
            zt_addr(ztx_fee_token);
        } else {
            put('-');
        }
        zt_sp();
        zt_hex64(ztx_has_fee_payer_sig);
        zt_sp();
        zt_hex64(ztx_tauth_n);
        zt_sp();
        if ztx_tauth_n == 0 {
            put('-');
        }
        i = 0;
        while i < ztx_tauth_n fuel 1099511627776 {
            if i > 0 {
                put(',');
            }
            if ztx_tauth_recover(i, zt_w) == 0 {
                zt_addr(zt_w);
            } else {
                put('x');
            }
            i = i + 1;
        }
        zt_sp();
        if ztx_has_key_auth == 1 {
            zt_ka();
        } else {
            put('-');
        }
        zt_sp();
        zt_hex64(ztx_sig_kind);
        zt_sp();
        zt_hex64(ztx_sig_gas);
        zt_sp();
        zt_hex64(ztx_sig_raw_len);
        zt_sp();
        if ztx_sig_kind >= 3 {
            zt_addr(ztx_sig_user);
        } else {
            put('-');
        }
    } else {
        i = 0;
        while i < 14 fuel 14 {
            zt_sp();
            put('-');
            i = i + 1;
        }
    }
    zt_sp();
    if ztx_recover() != 0 {
        put('1');
        return 0;
    }
    put('0');
    zt_sp();
    zt_addr(ztx_sender);
    zt_sp();
    zt_hex64(ztx_fee_payer_state);
    zt_sp();
    if ztx_fee_payer_state == 2 {
        put('-');
    } else {
        zt_addr(ztx_fee_payer);
    }
    zt_sp();
    zt_bytes(ztx_unique_id, 32);
    zt_sp();
    if ztx_key_id_ok == 1 {
        zt_addr(ztx_key_id);
    } else {
        put('-');
    }
    return 0;
}

fn zt_sys() -> u64 {
    zt_p = zt_p + 1;
    let cid = zt_tok_u64();
    let tl = zt_tok_hex(zt_aux);
    w_from_be(zt_w, zt_aux, 0, tl);
    let dl = zt_tok_hex(zt_aux + 64);
    let el = zt_tok_hex(zt_aux + 100000);
    let n = ztx_encode_system(cid, zt_w, zt_aux + 64, dl, zt_buf);
    let ok = 1;
    if n != el {
        ok = 0;
    } else {
        let i = 0;
        while i < n fuel 1099511627776 {
            if load8(zt_buf + i) != load8(zt_aux + 100000 + i) {
                ok = 0;
            }
            i = i + 1;
        }
    }
    if ok == 1 {
        put('o');
        put('k');
    } else {
        put('B');
        put('A');
        put('D');
        put(' ');
        zt_bytes(zt_buf, n);
    }
    return 0;
}

fn main() -> u64 {
    let cap = 268435456;
    zt_in = arena_alloc(cap);
    while 1 fuel 268435457 {
        let r = syscall6(0, 0, zt_in + zt_n, cap - zt_n, 0, 0, 0);
        if r == 0 || r > cap {
            break;
        }
        zt_n = zt_n + r;
    }
    zt_buf = arena_alloc(16777216);
    zt_aux = arena_alloc(16777216);
    zt_w = w_new();
    zt_w2 = w_new();
    zt_b32 = arena_alloc(32);
    ztx_init();
    while zt_p < zt_n fuel 1099511627776 {
        if load8(zt_in + zt_p) == 'S' {
            zt_sys();
        } else {
            let len = zt_tok_hex(zt_buf);
            zt_case(len);
        }
        put(10);
        while zt_p < zt_n && load8(zt_in + zt_p) != 10 fuel 1099511627776 {
            zt_p = zt_p + 1;
        }
        zt_p = zt_p + 1;
    }
    flush();
    return 0;
}
@legacy;
