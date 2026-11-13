// account_keychain's generator for the live driver (oracle/live.tl's
// interface). examples/precompiles/account_keychain.tl against
// AccountKeychain (oracle/src/precompiles/account_keychain.rs).
// After NEW and UNIVERSE: CELLS (genesis), TIME (T0 + seed % 4096); then per
// step
//   - one step in 300: ENV genesis (keys can be authorized once per account:
//     revoked rows never come back), CELLS;
//   - one in 40: ENV restrictions (the next authorize carries a duplicate
//     token limit, or a scope beside allow-any), CELLS;
//   - [TIME: the clock moves 0..30 s one step in three and jumps 1..26 h one
//     in 40, so keys expire and periods roll over];
//   - an op drawn by weight (authorize_key 6, authorize_key_with_witness 3,
//     set_transaction_key 2, set_tx_origin 2, apply_limit 5,
//     burn_key_authorization_witness 2, revoke_key 2, update_spending_limit
//     4, set_allowed_calls 3, remove_allowed_calls 2, authorize_transfer 7,
//     authorize_approve 4, refund_spending_limit 3). The key-management ops
//     are mostly preceded by set_tx_origin(sender) and set_transaction_key(0)
//     ops (the handler's transient writes) so they pass ensure_admin_caller;
//     the spending ops mostly run as the transaction's origin with an
//     authorized access key. Each op: EXTERNS2 (with the op's words: the
//     duplicate-token verdict depends on enforce), [WITNESS: limit_key and
//     next_end], OP, CELLS.
// UNIVERSE (account_keychain.rs): the actors, the zero address, keyA, keyB;
// bytes32 words 0, three witnesses, then the limit key of every (address,
// address) pair, address-major (word 4 + a * naddr + k); u64 ids the limit
// periods.

const GK_NOPS = 13;
const GK_MSG_LEN = 315;

var gk_msgs: [u8; GK_MSG_LEN] = "authorize_keyauthorize_key_with_witnessset_transaction_keyset_tx_originapply_limitburn_key_authorization_witnessrevoke_keyupdate_spending_limitset_allowed_callsremove_allowed_callsauthorize_transferauthorize_approverefund_spending_limitkey_expirykey_revokedtransaction_keytx_originlimit_remaininggenesisrestrictions";
var gk_op: [u64; GK_NOPS];
var gk_wt: [u64; GK_NOPS];
var gk_st_exp: u64;
var gk_st_rev: u64;
var gk_st_tk: u64;
var gk_st_or: u64;
var gk_st_rem: u64;
var gk_cand: [u64; LV_MAX_U];
var gk_tw: u64;

fn gk_name(w: u64, o: u64, n: u64) -> u64 {
    lv_wzero(w);
    let i = 0;
    while i < n fuel 32 {
        store8(w + i, gk_msgs[o + i]);
        i = i + 1;
    }
    return 0;
}

fn gen_account_keychain_init() -> u64 {
    gk_name(rq_w, 0, 13);
    gk_op[0] = lv_need_op_w(rq_w);
    gk_wt[0] = 6;
    gk_name(rq_w, 13, 26);
    gk_op[1] = lv_need_op_w(rq_w);
    gk_wt[1] = 3;
    gk_name(rq_w, 39, 19);
    gk_op[2] = lv_need_op_w(rq_w);
    gk_wt[2] = 2;
    gk_name(rq_w, 58, 13);
    gk_op[3] = lv_need_op_w(rq_w);
    gk_wt[3] = 2;
    gk_name(rq_w, 71, 11);
    gk_op[4] = lv_need_op_w(rq_w);
    gk_wt[4] = 5;
    gk_name(rq_w, 82, 30);
    gk_op[5] = lv_need_op_w(rq_w);
    gk_wt[5] = 2;
    gk_name(rq_w, 112, 10);
    gk_op[6] = lv_need_op_w(rq_w);
    gk_wt[6] = 2;
    gk_name(rq_w, 122, 21);
    gk_op[7] = lv_need_op_w(rq_w);
    gk_wt[7] = 4;
    gk_name(rq_w, 143, 17);
    gk_op[8] = lv_need_op_w(rq_w);
    gk_wt[8] = 3;
    gk_name(rq_w, 160, 20);
    gk_op[9] = lv_need_op_w(rq_w);
    gk_wt[9] = 2;
    gk_name(rq_w, 180, 18);
    gk_op[10] = lv_need_op_w(rq_w);
    gk_wt[10] = 7;
    gk_name(rq_w, 198, 17);
    gk_op[11] = lv_need_op_w(rq_w);
    gk_wt[11] = 4;
    gk_name(rq_w, 215, 21);
    gk_op[12] = lv_need_op_w(rq_w);
    gk_wt[12] = 3;
    gk_name(rq_w, 236, 10);
    gk_st_exp = lv_need_state_w(rq_w);
    gk_name(rq_w, 246, 11);
    gk_st_rev = lv_need_state_w(rq_w);
    gk_name(rq_w, 257, 15);
    gk_st_tk = lv_need_state_w(rq_w);
    gk_name(rq_w, 272, 9);
    gk_st_or = lv_need_state_w(rq_w);
    gk_name(rq_w, 281, 15);
    gk_st_rem = lv_need_state_w(rq_w);
    gk_tw = arena_alloc(32);
    return 0;
}

fn gen_account_keychain_start(seed: u64) -> u64 {
    lv_ask(T_CELLS, lv_list());
    lv_ts = LV_T0 + seed % 4096;
    lv_time();
    return 0;
}

fn gk_addr(i: u64) -> u64 {
    return lv_addr + i * 32;
}

// The universe index of the address word w (lv_naddr when outside).
fn gk_index(w: u64) -> u64 {
    let i = 0;
    while i < lv_naddr fuel LV_MAX_U {
        if lv_wsame(gk_addr(i), w) {
            return i;
        }
        i = i + 1;
    }
    return lv_naddr;
}

// The transient cell s (transaction_key or tx_origin) as an address index.
fn gk_tx(s: u64, w: u64) -> u64 {
    lv_get(LV_X, s, lv_zw, lv_zw);
    lv_wslot(w, LV_X);
    return gk_index(w);
}

// Whether keys[a][k] is a live row (expiry != 0, not revoked).
fn gk_live(a: u64, k: u64) -> u64 {
    lv_get(LV_X, gk_st_exp, gk_addr(a), gk_addr(k));
    if u_is_zero(LV_X) {
        return 0;
    }
    lv_get(LV_X, gk_st_rev, gk_addr(a), gk_addr(k));
    return u_is_zero(LV_X);
}

// A key of account a: mostly one of its live rows, else any but zero mostly.
fn gk_key_of(a: u64) -> u64 {
    let n = 0;
    let k = 0;
    while k < lv_naddr fuel LV_MAX_U {
        if k != 4 && gk_live(a, k) {
            gk_cand[n] = k;
            n = n + 1;
        }
        k = k + 1;
    }
    if n > 0 && lv_below(4) != 0 {
        return gk_cand[lv_below(n)];
    }
    return gk_fresh_key();
}

// A key id to authorize: keyA/keyB half the time, an actor 3/8, zero 1/8.
fn gk_fresh_key() -> u64 {
    let r = lv_below(8);
    if r < 4 {
        return lv_naddr - 2 + lv_below(2);
    }
    if r == 7 {
        return 4;
    }
    return lv_below(lv_na);
}

// An amount at w: 0, small, around the limits, or at the u128 / u256 edges.
fn gk_amount(w: u64, small: u64) -> u64 {
    lv_wzero(w);
    let r = lv_below(16);
    if r == 0 {
        return 0;
    }
    if r == 1 {
        store64(w, U64_MAX);
        store64(w + 8, U64_MAX);
        return 0;
    }
    if r == 2 {
        store64(w + 16, 1);
        return 0;
    }
    if r == 3 {
        store64(w, U64_MAX);
        store64(w + 8, U64_MAX);
        store64(w + 16, U64_MAX);
        store64(w + 24, U64_MAX);
        return 0;
    }
    return lv_wsmall(w, 1 + lv_below(small));
}

fn gk_token(w: u64) -> u64 {
    if lv_below(6) == 0 {
        return lv_wcopy(w, gk_addr(lv_below(lv_naddr)));
    }
    return lv_wcopy(w, gk_addr(lv_below(2)));
}

fn gk_lk(w: u64, a: u64, k: u64) -> u64 {
    return lv_wcopy(w, lv_b32 + (4 + a * lv_naddr + k) * 32);
}

// One op with lv_args: EXTERNS2 (with its words), [WITNESS], OP, CELLS.
fn gk_run(k: u64, wit: u64) -> u64 {
    lv_externs2(gk_op[k], 1);
    if wit {
        lv_witness(gk_op[k]);
    }
    let t = lv_op(gk_op[k], 0);
    lv_cells();
    return t;
}

fn gk_clear_args() -> u64 {
    let j = 0;
    while j < 8 fuel 8 {
        lv_wzero(lv_arg(j));
        j = j + 1;
    }
    return 0;
}

// set_tx_origin(a) / set_transaction_key(a) as ops.
fn gk_set(k: u64, a: u64) -> u64 {
    gk_clear_args();
    lv_wcopy(lv_arg(0), gk_addr(a));
    return gk_run(k, 0);
}

fn gen_account_keychain_step(step: u64) -> u64 {
    if lv_below(300) == 0 {
        gk_name(rq_w, 296, 7);
        lv_wzero(rq_w + 32);
        lv_wzero(rq_w + 64);
        lv_wzero(rq_w + 96);
        lv_env4();
        lv_cells();
    }
    if lv_below(40) == 0 {
        gk_name(rq_w, 303, 12);
        lv_wsmall(rq_w + 32, lv_below(2));
        lv_wsmall(rq_w + 64, lv_below(3) == 0);
        lv_wzero(rq_w + 96);
        lv_env4();
        lv_cells();
    }
    let ts = lv_ts;
    if lv_below(3) == 0 {
        lv_ts = lv_ts + lv_below(31);
    }
    if lv_below(40) == 0 {
        lv_ts = lv_ts + 3600 + lv_below(90000);
    }
    if lv_ts != ts {
        lv_time();
    }
    let now = lv_ts;
    let total = 0;
    let i = 0;
    while i < GK_NOPS fuel GK_NOPS {
        total = total + gk_wt[i];
        i = i + 1;
    }
    let x = lv_below(total);
    let k = 0;
    while k < GK_NOPS fuel GK_NOPS {
        if x < gk_wt[k] {
            break;
        }
        x = x - gk_wt[k];
        k = k + 1;
    }
    let s = lv_below(lv_na);
    let tw = gk_tw;
    let origin = gk_tx(gk_st_or, tw);
    let tk = gk_tx(gk_st_tk, tw);
    let admin = k <= 1 || (k >= 4 && k <= 9);
    if admin && lv_below(5) != 0 {
        // The handler's transient words for a root-key transaction by s.
        if origin != s {
            gk_set(3, s);
        }
        if lv_below(8) == 0 {
            gk_set(2, s);
        } else if tk != 4 {
            gk_set(2, 4);
        }
    }
    if k >= 10 && lv_below(2) == 0 && origin < lv_na {
        // An access-key transaction of the origin.
        let key = gk_key_of(origin);
        if key != tk {
            gk_set(2, key);
        }
    }
    origin = gk_tx(gk_st_or, tw);
    tk = gk_tx(gk_st_tk, tw);
    gk_clear_args();
    let wit = 0;
    if k == 0 || k == 1 {
        // authorize_key[_with_witness](sender, key_id, sig_type, expiry, enforce[, witness])
        lv_wcopy(lv_arg(0), gk_addr(s));
        lv_wcopy(lv_arg(1), gk_addr(gk_fresh_key()));
        let r = lv_below(10);
        let sig = 0;
        if r == 6 {
            sig = 1;
        } else if r == 7 {
            sig = 2;
        } else if r == 8 {
            sig = 3;
        } else if r == 9 {
            sig = 4 + lv_below(300);
        }
        lv_wsmall(lv_arg(2), sig);
        let e = lv_below(10);
        let exp = now + 1 + lv_below(200000);
        if e == 0 {
            exp = now;
        } else if e == 1 {
            exp = 0;
        } else if e == 2 {
            exp = now - 1;
        } else if e == 3 {
            exp = U64_MAX;
        } else if e == 4 {
            exp = now + 1;
        }
        lv_wsmall(lv_arg(3), exp);
        lv_wsmall(lv_arg(4), lv_below(3));
        if k == 1 {
            lv_wcopy(lv_arg(5), lv_b32 + lv_below(4) * 32);
        }
    } else if k == 2 {
        // set_transaction_key(key): zero, the origin, or a key of the origin.
        let r = lv_below(4);
        let key = 4;
        if r == 1 && origin < lv_naddr {
            key = origin;
        } else if r >= 2 {
            key = lv_below(lv_naddr);
            if origin < lv_na {
                key = gk_key_of(origin);
            }
        }
        lv_wcopy(lv_arg(0), gk_addr(key));
    } else if k == 3 {
        // set_tx_origin(origin): mostly an actor.
        let a = lv_below(lv_na);
        if lv_below(8) == 0 {
            a = lv_below(lv_naddr);
        }
        lv_wcopy(lv_arg(0), gk_addr(a));
    } else if k == 4 {
        // apply_limit(limit_key, token, amount, period): mostly a live key's
        // limit key (never the root key 0: no authorize writes its limits).
        let a = s;
        let key = gk_key_of(s);
        if key == 4 {
            key = lv_naddr - 1;
        }
        gk_lk(lv_arg(0), a, key);
        gk_token(lv_arg(1));
        gk_amount(lv_arg(2), 3000);
        lv_wcopy(lv_arg(3), lv_pol + lv_below(lv_npol) * 32);
    } else if k == 5 {
        // burn_key_authorization_witness(sender, witness)
        lv_wcopy(lv_arg(0), gk_addr(s));
        lv_wcopy(lv_arg(1), lv_b32 + lv_below(4) * 32);
    } else if k == 6 {
        // revoke_key(sender, key)
        lv_wcopy(lv_arg(0), gk_addr(s));
        lv_wcopy(lv_arg(1), gk_addr(gk_key_of(s)));
    } else if k == 7 {
        // update_spending_limit(sender, key, limit_key W, token, new_limit)
        lv_wcopy(lv_arg(0), gk_addr(s));
        lv_wcopy(lv_arg(1), gk_addr(gk_key_of(s)));
        gk_token(lv_arg(3));
        gk_amount(lv_arg(4), 3000);
        wit = 1;
    } else if k == 8 || k == 9 {
        // set_allowed_calls / remove_allowed_calls(sender, key, limit_key W, target)
        lv_wcopy(lv_arg(0), gk_addr(s));
        lv_wcopy(lv_arg(1), gk_addr(gk_key_of(s)));
        lv_wcopy(lv_arg(3), gk_addr(lv_below(lv_naddr)));
        wit = 1;
    } else {
        // The spending path: account mostly the origin.
        let a = origin;
        if a >= lv_naddr || lv_below(4) == 0 {
            a = lv_below(lv_naddr);
        }
        lv_wcopy(lv_arg(0), gk_addr(a));
        gk_token(lv_arg(2));
        if k == 10 {
            // authorize_transfer(account, limit_key W, token, amount, next_end W)
            gk_amount(lv_arg(3), 1500);
        } else if k == 11 {
            // authorize_approve(account, limit_key W, token, old, new, next_end W)
            gk_amount(lv_arg(3), 1500);
            gk_amount(lv_arg(4), 3000);
        } else {
            // refund_spending_limit(account, limit_key W, token, amount)
            gk_amount(lv_arg(3), 1500);
        }
        wit = 1;
    }
    gk_run(k, wit);
    return 0;
}
