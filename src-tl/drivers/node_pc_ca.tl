// ConfigurableAccount precompile check (node/pc_ca.tl at 0xAACC00..): reads
// a vector script on stdin and prints what the precompile did, for
// tests/node/ca/run.sh to compare with tests/node/ca/expected.txt. The node
// state is node/state_vec.tl (if_state_hf below T14, so an account never
// written has no commitment); tl-exec loads it lazily (tp_miss) and writes
// back through tempo.tl tp_write_back. Lines:
//   # ...                                    comment, echoed
//   F <tempo fork>                           new block and tx at that fork (gas.tl Fork)
//   A <addr> <nonce> <balance32> <code|-> <commitment32|->   node account
//   T <origin> <direct|-> <eligibility>      ca_seed (0 auth list, 1 not root, 2 root)
//   W <addr>                                 warm the account
//   C <caller> <static> <gas> <calldata>     call 0xAACC: "R <success> <gas used> <output|->",
//                                            then "L <topics...> <data|->" per log it added
//   P / V                                    journal snapshot / revert to it
//   X                                        end the tx (sx_tx_end) and write back (tp_write_back)
//   E <addr>                                 exec view: "E <code|-> <commitment>"
//   N <addr>                                 node view: "N <nonce> <code|-> <commitment>"
//   K <origin>                               keychain transient tx_origin (root-key context)
//   Z <addr> <caller> <static> <gas> <calldata>  C at any Tempo precompile
//   M <addr> <slot32> <value32>              set a storage slot of addr (node state)
//   G <addr> <slot32>                        "G <value32>": the slot as the tx sees it
//   U <addr>                                 the account's code as a lazy witness that left it
//                                            out has it: its code hash only (tempo.tl tp_cmiss)

var cd_env: u64;
var cd_in: u64;        // calldata (64 KiB)
var cd_a: u64;         // 32-byte scratch values
var cd_b: u64;
var cd_c: u64;
var cd_d: u64;
var cd_snap: u64;

fn cd_hex_or_dash(p: u64, n: u64) -> u64 {
    if n == 0 {
        put(45);
        return 0;
    }
    put_hex(p, n);
    return 0;
}

// A 20-byte address token into dst ("-" for none: returns 0).
fn cd_addr(dst: u64) -> u64 {
    skip_sp();
    if inb[ip] == 45 {
        ip = ip + 1;
        return 0;
    }
    get_hex(dst, 64);
    return dst;
}

fn cd_line_echo() -> u64 {
    while ip < in_len && inb[ip] != 10 fuel IN_CAP {
        put(inb[ip]);
        ip = ip + 1;
    }
    put(10);
    return 0;
}

fn cd_acct() -> u64 {
    let a = cd_a;
    get_hex(a, 64);
    let nonce = get_dec();
    get_hex(cd_b, 64);
    skip_sp();
    let code = cd_in;
    let clen = 0;
    if inb[ip] == 45 {
        ip = ip + 1;
    } else {
        clen = get_hex(code, 65536);
    }
    keccak256(code, clen, cd_c);
    state_set_account(a, nonce, cd_b, cd_c);
    state_set_code(a, code, clen);
    skip_sp();
    if inb[ip] == 45 {
        ip = ip + 1;
    } else {
        get_hex(cd_d, 64);
        state_set_config_commitment(a, cd_d);
    }
    return 0;
}

fn cd_call() -> u64 {
    return cd_call_at(ca_a);
}

// Z <addr> <caller> <static> <gas> <calldata>: cd_call at any precompile.
fn cd_call_any() -> u64 {
    get_hex(cd_d, 64);
    return cd_call_at(cd_d);
}

fn cd_call_at(target: u64) -> u64 {
    let caller = cd_a;
    get_hex(caller, 64);
    let stat = get_dec();
    let gas = get_dec();
    let n = get_hex(cd_in, 65536);
    let l0 = lg_count();
    ev_pc_static = stat;
    let r = tempo_precompile_call(target, caller, cd_b, cd_in, n, gas, cd_env);
    ev_pc_static = 0;
    if r != IF_OK {
        put(82); put(32); put(85); put(32); put_num(np_uns_why); put(10);
        return 0;
    }
    if if_pc_success != 1 {
        // a reverted or halted call drops its journal entries (tp_precompile)
        jr_revert(cd_snap);
        lg_sync();
    }
    put(82); put(32); put_num(if_pc_success); put(32); put_num(if_pc_gas); put(32);
    cd_hex_or_dash(if_pc_out, if_pc_out_len);
    put(10);
    lg_sync();
    let k = l0;
    while k < lg_count() fuel 64 {
        put(76);
        let t = 0;
        while t < lg_ntop(k) fuel 4 {
            put(32);
            put_hex(lg_topic(k, t), 32);
            t = t + 1;
        }
        put(32);
        cd_hex_or_dash(lg_data(k), lg_dlen(k));
        put(10);
        k = k + 1;
    }
    return 0;
}

fn cd_exec_view() -> u64 {
    get_hex(cd_a, 64);
    let w = cd_b;
    w_from_be(w, cd_a, 0, 20);
    let i = sx_slot(w);
    put(69); put(32);
    cd_hex_or_dash(acct_code(i), acct_code_len(i));
    put(32);
    put_hex(tp_cc_ptr(i), 32);
    put(10);
    return 0;
}

fn cd_node_view() -> u64 {
    get_hex(cd_a, 64);
    state_account(cd_a, cd_b, cd_c);
    let nonce = if_nonce;
    state_code(cd_c);
    let st = state_config_commitment(cd_a, cd_d);
    put(78); put(32); put_num(nonce); put(32);
    cd_hex_or_dash(if_code, if_code_len);
    put(32);
    if st != IF_OK {
        put(63);
    } else {
        put_hex(cd_d, 32);
    }
    put(10);
    return 0;
}

@total fn cd_fork(t: u64) -> u64 {
    gas_set_fork(FORK_OSAKA, Fork(t));
    tx_set_tempo(Fork(t));
    if_state_hf = 0;
    tp_miss = 0;
    sx_reset();
    tp_miss = 1;
    lg_reset();
    sx_tx_begin();
    cd_snap = 0;
    return 0;
}


// ---- configurable-account transaction signatures ----------------------------
//   H <tx>                 the tx's signing hash: "H <hash>" (tx: the RLP string
//                          wrapping 0x76 || payload, as a block body carries it)
//   Q <tx> <paid>          sender recovery (the owner quorum, sighash.tl
//                          ca_verify): "Q <status> <sender>"; for a valid bare
//                          configurable signature then "G <verification gas>
//                          <role gas|invalid> <registers>" (pc_ca.tl ca_sig_vgas,
//                          ca_role_gas with creation_paid = paid) and, when it
//                          registers, the registration's logs (L lines)
var cd_tx: u64;

fn cd_dec_tx() -> u64 {
    let n = get_hex(cd_in, 65536);
    if pn == 0 {
        pn = 1;                      // slot 0 stands for none
    }
    let t = pool_alloc(1);
    if dec_field(DEC_DEP, K_TX, 0, t, cd_in, n) != 0 {
        return 0;
    }
    return t;
}

@grant(decode) fn cd_sighash() -> u64 {
    let t = cd_dec_tx();
    put(72); put(32);
    if t == 0 || tx_sighash(t, cd_c) != 0 {
        put(63); put(10);
        return 0;
    }
    put_hex(cd_c, 32);
    put(10);
    return 0;
}

fn cd_recover() -> u64 {
    let t = cd_dec_tx();
    let paid = get_dec();
    put(81); put(32);
    if t == 0 {
        put(63); put(10);
        return 0;
    }
    hd_zero(cd_d, 32);
    let e = recover_sender(t, cd_d);
    put_num(e); put(32); put_hex(cd_d, 20); put(10);
    if e != 0 {
        return 0;
    }
    let f = fld(pv[t], T_SIG);
    if sig_parse(DEC_DEP, po[f], pl[f], SIGM_TEMPO) != 0 || sg_prim != SG_CONFIG || sg_user != 0 {
        return 0;
    }
    let c = sg_ca;
    let vg = ca_sig_vgas(c);
    let w = cd_b;
    w_from_be(w, cd_d, 0, 20);
    let si = sx_slot(w);
    hd_zero(cd_b, 64);
    let g = ca_role_gas(c, si, paid);
    put(71); put(32); put_num(vg); put(32);
    if g == TP_MAX {
        put(45);
    } else {
        put_num(g);
    }
    put(32); put_num(ca_reg); put(10);
    if g != TP_MAX && ca_reg == 1 {
        let l0 = lg_count();
        ca_register(c, si);
        lg_sync();
        let k = l0;
        while k < lg_count() fuel 64 {
            put(76);
            let q = 0;
            while q < lg_ntop(k) fuel 4 {
                put(32);
                put_hex(lg_topic(k, q), 32);
                q = q + 1;
            }
            put(32);
            cd_hex_or_dash(lg_data(k), lg_dlen(k));
            put(10);
            k = k + 1;
        }
    }
    return 0;
}


//   J <tx>                         the whole transaction through the handler (exec_tx)
//                                  in a block of its own at the F fork (base fee 0,
//                                  gas limit 30M): "T <status> <gas used|-> <sender>"
//                                  (status: 0 ok, else the IF_* code and, unavailable,
//                                  "U <reason>"; "I <code>" for hd_inv's last code), then
//                                  "S <success> <its receipt logs, RLP>"
fn cd_tx() -> u64 {
    let t = cd_dec_tx();
    put(84); put(32);
    if t == 0 {
        put(63); put(10);
        return 0;
    }
    hd_init();
    hd_zero(cd_d, 32);
    let e = recover_sender(t, cd_d);
    if e != 0 {
        put(81); put(32); put_num(e); put(10);
        return 0;
    }
    store64(cd_env + BE_NUMBER, 1);
    store64(cd_env + BE_GAS_LIMIT, 30000000);
    store64(cd_env + BE_BASE_FEE, 0);
    store64(cd_env + BE_HARDFORK, gas_tempo);
    exec_block_begin(cd_env);
    hd_inv_last = 0;
    if_txquiet = 1;
    let r = exec_tx(t, cd_d, cd_env);
    put_num(r); put(32);
    if r == IF_OK {
        put_num(if_gas_used);
    } else {
        put(45);
    }
    put(32); put_hex(cd_d, 20);
    if r == IF_UNAVAILABLE {
        put(32); put(85); put(32); put_num(hd_aa_unsup);
    }
    if r == IF_INVALID {
        put(32); put(73); put(32); put_num(hd_inv_last);
    }
    put(10);
    if r != IF_OK {
        return 0;
    }
    put(83); put(32); put_num(if_success); put(32);
    put_hex(if_logs, if_logs_len);
    put(10);
    return 0;
}

//   S <account> <gas> <calldata|->  the [0xef] account shim in account's frame: an R line
//   Y <addr> <gas> <calldata>      any Tempo precompile, caller 0x80..08: an R line
fn cd_r_line(r: u64) -> u64 {
    if r != IF_OK {
        put(82); put(32); put(85); put(32); put_num(np_uns_why); put(10);
        return 0;
    }
    put(82); put(32); put_num(if_pc_success); put(32); put_num(if_pc_gas); put(32);
    cd_hex_or_dash(if_pc_out, if_pc_out_len);
    put(10);
    return 0;
}

fn cd_shim() -> u64 {
    get_hex(cd_a, 64);
    let gas = get_dec();
    skip_sp();
    let n = 0;
    if inb[ip] == 45 {
        ip = ip + 1;
    } else {
        n = get_hex(cd_in, 65536);
    }
    return cd_r_line(tempo_account_call(cd_a, cd_in, n, gas, cd_env));
}

fn cd_any() -> u64 {
    get_hex(cd_a, 64);
    let gas = get_dec();
    let n = get_hex(cd_in, 65536);
    hd_zero(cd_c, 32);
    store8(cd_c, 0x80);
    store8(cd_c + 19, 8);
    hd_zero(cd_b, 64);
    return cd_r_line(tempo_precompile_call(cd_a, cd_c, cd_b, cd_in, n, gas, cd_env));
}

@grant(rawstate) fn main() -> u64 {
    hash_use_jit();
    tempo_schemas();
    na_init();
    np_init();
    ca_init();
    cd_env = arena_alloc(BE_SIZE);
    hd_zero(cd_env, BE_SIZE);
    store64(cd_env + BE_TIMESTAMP, 1800000000);
    store64(cd_env + BE_CHAIN_ID, 4217);
    cd_in = arena_alloc(65536);
    cd_a = arena_alloc(64);
    cd_b = arena_alloc(64);
    cd_c = arena_alloc(64);
    cd_d = arena_alloc(64);
    hd_zero(cd_b, 64);
    read_in();
    while 1 fuel 1048576 {
        let c = get_tag();
        if c == 0 {
            break;
        }
        if c == 35 {
            put(35);
            cd_line_echo();
        } else if c == 70 {
            cd_fork(get_dec());
        } else if c == 65 {
            cd_acct();
        } else if c == 84 {
            let o = cd_addr(cd_a);
            let d = cd_addr(cd_c);
            ca_seed(o, d, get_dec());
        } else if c == 87 {
            get_hex(cd_a, 64);
            let w = cd_b;
            w_from_be(w, cd_a, 0, 20);
            sx_warm_acct(sx_slot(w));
            hd_zero(cd_b, 64);
        } else if c == 67 {
            cd_snap = jr_n;
            cd_call();
            hd_zero(cd_b, 64);
        } else if c == 80 {
            cd_snap = jr_n;
        } else if c == 86 {
            jr_revert(cd_snap);
            lg_sync();
        } else if c == 88 {
            lg_sync();
            sx_tx_end();
            let r = tp_write_back();
            put(88); put(32); put_num(r); put(10);
            sx_tx_begin();
        } else if c == 69 {
            cd_exec_view();
        } else if c == 78 {
            cd_node_view();
        } else if c == 72 {
            cd_sighash();
        } else if c == 81 {
            cd_recover();
        } else if c == 83 {
            cd_shim();
        } else if c == 89 {
            cd_any();
        } else if c == 90 {
            cd_snap = jr_n;
            cd_call_any();
            hd_zero(cd_b, 64);
        } else if c == 74 {
            cd_tx();
        } else if c == 77 {
            get_hex(cd_a, 64);
            get_hex(cd_c, 64);
            get_hex(cd_d, 64);
            state_sstore(cd_a, cd_c, cd_d);
        } else if c == 71 {
            get_hex(cd_a, 64);
            get_hex(cd_c, 64);
            w_to_be(cd_d, 0, sx_ent(hd_ent(cd_a, cd_c)) + 40);
            put(71); put(32); put_hex(cd_d, 32); put(10);
        } else if c == 85 {
            // U <addr>: as tempo.tl tp_miss_acct leaves an account whose
            // code the iface could not give (tp_load_failed): no code, its
            // hash in tp_cmiss_h
            get_hex(cd_a, 64);
            w_from_be(cd_b, cd_a, 0, 20);
            let ui = sx_slot(cd_b);
            if tp_cmiss_h == 0 {
                tp_cmiss_h = arena_alloc(2097152);   // 32 * SX_MAXA
            }
            keccak256(acct_code(ui), acct_code_len(ui), tp_cmiss_h + 32 * ui);
            tp_cmiss[ui] = 1;
            sx_code[ui] = 0;
            sx_clen[ui] = 0;
            hd_zero(cd_b, 64);
        } else if c == 75 {
            // K <origin>: the keychain's transient tx_origin (slot 5;
            // transaction_key, slot 4, stays zero: the root key)
            get_hex(cd_a, 64);
            w_from_be(cd_b, np_a_kc, 0, 20);
            let ki = sx_slot(cd_b);
            w_set64(cd_c, 5);
            w_from_be(cd_d, cd_a, 0, 20);
            sx_t_write(sx_sfind(1, ki, cd_c, 1) - 1, cd_d);
            hd_zero(cd_b, 64);
        } else {
            put(63); put(10);
            skip_line();
        }
    }
    flush();
    return 0;
}
@legacy;
