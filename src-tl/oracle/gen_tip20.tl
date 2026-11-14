// tip20's generator for the live driver (oracle/live.tl's interface; the
// former Rust full::run_seed and full::gen_step). After NEW and UNIVERSE:
// CELLS (genesis), TIME (T0 + seed % 4096); then per step
//   - every 512th step: REGRANT, CELLS;
//   - one step in eight, a registry edit: [COUNTER], ENV (create a simple or
//     compound policy while the counter is below 10, else add or remove an
//     account of a simple policy), CELLS;
//   - otherwise an op drawn by weight with arguments over the universe and
//     amounts at the edges (amount): [TIME, the clock moves 0..39 s one op
//     in four], [PERMIT: the reference signs the next permit validly half the
//     time, else with a wrong key, nonce or deadline, a bad v or the other
//     parity; deadlines at the clock's edge half the time], EXTERNS, OP,
//     CELLS.
// It reads the state it needs (total_supply, supply_cap, balances,
// allowances, roles, the last EXTERNS) from the tl side right after a CELLS
// reply was loaded or compared, so it sees the reference's values. Names
// are in live.tl's lv_msgs and in g20_msgs.
//
// Draws aimed at checks a uniform draw rarely reaches: a recipient (to)
// the last EXTERNS marked reserved one time in five, and a burn_at or
// burn_blocked owner (from) marked protected one time in four, with a holder
// of the op's role as sender half the time; a mint of exactly
// max_u256 - total_supply (passes the overflow check, fails the cap) and
// half of those one more (fails the overflow check: Panic(0x11)); a
// reserved recipient of transfer_from(_with_memo) with amount 0 half the
// time (past the allowance check); and a transfer(_with_memo) sent by the
// token itself one time in ten, half of those paying out part of its own
// balance, so a later claim_rewards meets a pool smaller than the reward
// owed and pays the rest.

var lv_wop: [u64; LV_N_W];
var lv_wwt: [u64; LV_N_W];
var lv_wtotal: u64;
var lv_op_cap: u64;
var lv_op_mint: u64;
var lv_op_mintm: u64;
var lv_op_approve: u64;
var lv_op_tf: u64;
var lv_op_tfm: u64;
var lv_op_bb: u64;
var lv_op_ba: u64;
var lv_op_permit: u64;
var lv_st_bal: u64;
var lv_st_allow: u64;
var lv_st_supply: u64;
var lv_st_cap: u64;
var g20_op_t: u64;
var g20_op_tm: u64;
var g20_st_roles: u64;
var g20_st_reserved: u64;
var g20_st_protected: u64;
var g20_to_reserved: u64;
var g20_tok_sender: u64;

var g20_msgs: [u8; 43] = "toreserved_recipientprotectedfromrolesTOKEN";

fn g20_src_is(s: u64, e: u64, o: u64, n: u64) -> u64 {
    if e - s != n {
        return 0;
    }
    let i = 0;
    while i < n fuel 32 {
        if src[s + i] != g20_msgs[o + i] {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn g20_state(o: u64, n: u64) -> u64 {
    let i = 0;
    while i < n_states fuel MAX_STATES {
        if g20_src_is(st_s[i], st_e[i], o, n) {
            return i;
        }
        i = i + 1;
    }
    lv_put(179, 30);
    let j = 0;
    while j < n fuel 32 {
        put(g20_msgs[o + j]);
        j = j + 1;
    }
    put('\n');
    lv_die(2);
    return NIL;
}

// The universe address at w is the token itself (the constant TOKEN, which
// NEW's reply set).
fn g20_is_token(w: u64) -> u64 {
    let c = 0;
    while c < n_consts fuel MAX_CONSTS {
        if g20_src_is(cn_s[c], cn_e[c], 38, 5) {
            return slot_eq_word(CN_SLOT + c, w);
        }
        c = c + 1;
    }
    return 0;
}

// A universe address whose one-key bool extern s holds as last loaded,
// uniformly; NIL when none does (before the first EXTERNS).
fn g20_flagged(s: u64) -> u64 {
    let n = 0;
    let i = 0;
    while i < lv_naddr fuel LV_MAX_U {
        lv_get(LV_R1, s, lv_addr + i * 32, lv_zw);
        if !u_is_zero(LV_R1) {
            n = n + 1;
        }
        i = i + 1;
    }
    if n == 0 {
        return NIL;
    }
    let k = lv_below(n);
    i = 0;
    while i < lv_naddr fuel LV_MAX_U {
        lv_get(LV_R1, s, lv_addr + i * 32, lv_zw);
        if !u_is_zero(LV_R1) {
            if k == 0 {
                return lv_addr + i * 32;
            }
            k = k - 1;
        }
        i = i + 1;
    }
    return NIL;
}

// An actor holding the role whose id's top limb is top, uniformly; NIL when
// none does.
fn g20_holder(top: u64) -> u64 {
    let role = NIL;
    let r = 0;
    while r < lv_nrole fuel LV_MAX_U {
        if load64(lv_role + r * 32 + 24) == top {
            role = lv_role + r * 32;
        }
        r = r + 1;
    }
    if role == NIL {
        return NIL;
    }
    let n = 0;
    let i = 0;
    while i < lv_na fuel LV_MAX_U {
        lv_get(LV_R1, g20_st_roles, lv_addr + i * 32, role);
        if !u_is_zero(LV_R1) {
            n = n + 1;
        }
        i = i + 1;
    }
    if n == 0 {
        return NIL;
    }
    let k = lv_below(n);
    i = 0;
    while i < lv_na fuel LV_MAX_U {
        lv_get(LV_R1, g20_st_roles, lv_addr + i * 32, role);
        if !u_is_zero(LV_R1) {
            if k == 0 {
                return lv_addr + i * 32;
            }
            k = k - 1;
        }
        i = i + 1;
    }
    return NIL;
}

// The token's own address in the universe; NIL when absent.
fn g20_token() -> u64 {
    let i = 0;
    while i < lv_naddr fuel LV_MAX_U {
        if g20_is_token(lv_addr + i * 32) {
            return lv_addr + i * 32;
        }
        i = i + 1;
    }
    return NIL;
}

fn lv_wset(i: u64, o: u64, n: u64, wt: u64) -> u64 {
    let op = lv_find_op(o, n);
    if op == NIL {
        lv_put(152, 27);
        lv_put(o, n);
        put('\n');
        lv_die(2);
    }
    lv_wop[i] = op;
    lv_wwt[i] = wt;
    lv_wtotal = lv_wtotal + wt;
    return 0;
}

// Op weights by name (every op of tip20.tl), and the ops and states the
// generator treats specially.
fn gen_tip20_init() -> u64 {
    lv_wtotal = 0;
    lv_wset(0, 311, 8, 10);
    lv_wset(1, 319, 18, 4);
    lv_wset(2, 337, 13, 8);
    lv_wset(3, 350, 23, 4);
    lv_wset(4, 373, 7, 7);
    lv_wset(5, 380, 4, 9);
    lv_wset(6, 384, 14, 4);
    lv_wset(7, 398, 4, 4);
    lv_wset(8, 402, 14, 2);
    lv_wset(9, 416, 12, 4);
    lv_wset(10, 428, 7, 4);
    lv_wset(11, 435, 14, 3);
    lv_wset(12, 449, 5, 2);
    lv_wset(13, 454, 7, 3);
    lv_wset(14, 461, 25, 4);
    lv_wset(15, 486, 10, 6);
    lv_wset(16, 496, 11, 2);
    lv_wset(17, 507, 13, 1);
    lv_wset(18, 520, 14, 1);
    lv_wset(19, 534, 6, 6);
    lv_wset(20, 540, 12, 3);
    lv_wset(21, 552, 20, 3);
    lv_wset(22, 572, 27, 3);
    lv_wset(23, 599, 17, 2);
    lv_wset(24, 616, 20, 2);
    lv_wset(25, 636, 13, 4);
    lv_op_cap = lv_find_op(435, 14);
    lv_op_mint = lv_find_op(380, 4);
    lv_op_mintm = lv_find_op(384, 14);
    lv_op_approve = lv_find_op(373, 7);
    lv_op_tf = lv_find_op(337, 13);
    lv_op_tfm = lv_find_op(350, 23);
    lv_op_bb = lv_find_op(416, 12);
    lv_op_ba = lv_find_op(428, 7);
    lv_op_permit = lv_find_op(534, 6);
    lv_st_bal = lv_need_state(649, 7);
    lv_st_allow = lv_need_state(656, 9);
    lv_st_supply = lv_need_state(665, 12);
    lv_st_cap = lv_need_state(677, 10);
    g20_op_t = lv_find_op(311, 8);
    g20_op_tm = lv_find_op(319, 18);
    g20_st_roles = g20_state(33, 5);
    g20_st_reserved = g20_state(2, 18);
    g20_st_protected = g20_state(20, 9);
    return 0;
}

// Slot d = one of the nrel related values in LV_R0, LV_R1.
fn lv_pick(d: u64, nrel: u64) -> u64 {
    return u_copy(d, LV_R0 + lv_below(nrel));
}

// An amount at the edges (full.rs amount): with the supply in LV_SUP, the
// cap in LV_CAP and nrel related values in LV_R0..
fn lv_amount(d: u64, nrel: u64) -> u64 {
    u_set(LV_ONE, 1, 0, 0, 0);
    let k = lv_below(18);
    if k == 0 {
        u_zero(d);
    } else if k == 1 {
        u_set(d, 1, 0, 0, 0);
    } else if k == 2 {
        u_set(d, lv_below(1000), 0, 0, 0);
    } else if k == 3 || k == 4 {
        u_set(d, lv_next(), 0, 0, 0);
    } else if k == 5 || k == 6 {
        lv_pick(d, nrel);
    } else if k == 7 {
        lv_pick(d, nrel);
        lv_sat_add(d, d, LV_ONE);
    } else if k == 8 {
        lv_pick(d, nrel);
        lv_sat_sub(d, d, LV_ONE);
    } else if k == 9 {
        lv_max(d);
    } else if k == 10 {
        u_set(d, U64_MAX - 1, U64_MAX, U64_MAX, U64_MAX);
    } else if k == 11 {
        u_set(d, U64_MAX, U64_MAX, 0, 0);
    } else if k == 12 {
        u_set(d, 0, 0, 1, 0);
    } else if k == 13 {
        lv_sat_sub(d, LV_CAP, LV_SUP);
    } else if k == 14 {
        lv_sat_sub(d, LV_CAP, LV_SUP);
        u_add(d, d, LV_ONE);
    } else if k == 15 {
        let l0 = lv_next();
        let l1 = lv_next();
        let l2 = lv_next();
        let l3 = lv_next();
        u_set(d, l0, l1, l2, l3);
    } else if k == 16 {
        let hi = lv_next();
        let lo = lv_next();
        u_set(d, lo, hi, 0, 0);
    } else {
        u_copy(d, LV_SUP);
    }
    return 0;
}

// An address of the universe: an actor, or any address one time in eight.
fn lv_any_addr() -> u64 {
    if lv_below(8) == 0 {
        return lv_addr + lv_below(lv_naddr) * 32;
    }
    return lv_addr + lv_below(lv_na) * 32;
}

fn lv_param_is(q: u64, o: u64, n: u64) -> u64 {
    return lv_src_is(pa_s[q], pa_e[q], o, n);
}

// Draw an op and its arguments (lv_args); returns the op.
fn lv_gen_op() -> u64 {
    let x = lv_below(lv_wtotal);
    let op = lv_wop[0];
    let i = 0;
    while i < LV_N_W fuel LV_N_W {
        if x < lv_wwt[i] {
            op = lv_wop[i];
            break;
        }
        x = x - lv_wwt[i];
        i = i + 1;
    }
    let p0 = op_p0[op];
    let np = op_np[op];
    g20_to_reserved = 0;
    g20_tok_sender = 0;
    let p = 0;
    while p < np fuel MAX_PARAMS {
        let q = p0 + p;
        let ty = pa_ty[q];
        let w = lv_arg(p);
        lv_wzero(w);
        let special = NIL;
        if lv_param_is(q, 687, 6) && (op == g20_op_t || op == g20_op_tm) && lv_below(10) == 0 {
            // The token pays from its own balance (the reward pool).
            special = g20_token();
            g20_tok_sender = special != NIL;
        } else if lv_param_is(q, 687, 6) && op == lv_op_ba && lv_below(2) == 0 {
            special = g20_holder(0x39f6ee57cf2acaf8);
        } else if lv_param_is(q, 687, 6) && op == lv_op_bb && lv_below(2) == 0 {
            special = g20_holder(0x7408fdc0d31c7bcb);
        } else if ty == 0 && g20_src_is(pa_s[q], pa_e[q], 0, 2) && lv_below(5) == 0 {
            special = g20_flagged(g20_st_reserved);
            g20_to_reserved = special != NIL;
        } else if ty == 0 && (op == lv_op_ba || op == lv_op_bb) && g20_src_is(pa_s[q], pa_e[q], 29, 4) && lv_below(4) == 0 {
            special = g20_flagged(g20_st_protected);
        }
        if special != NIL {
            lv_wcopy(w, special);
        } else if lv_param_is(q, 687, 6) {
            // msg.sender: the admin a third of the time, so role-gated ops run.
            let r = lv_below(16);
            if r <= 4 {
                lv_wcopy(w, lv_addr);
            } else if r == 5 {
                lv_wcopy(w, lv_addr + lv_below(lv_naddr) * 32);
            } else {
                lv_wcopy(w, lv_addr + lv_below(lv_na) * 32);
            }
        } else if ty == 0 && lv_param_is(q, 693, 5) && lv_below(4) != 0 {
            // Quote token candidates: probes, this token, the other tokens.
            lv_wcopy(w, lv_addr + (lv_na + lv_below(lv_naddr - lv_na)) * 32);
        } else if ty == 3 && lv_param_is(q, 698, 3) {
            lv_wcopy(w, lv_uri + lv_below(lv_nuri) * 32);
        } else if ty == 0 {
            lv_wcopy(w, lv_any_addr());
        } else if ty == 3 {
            lv_wcopy(w, lv_role + lv_below(lv_nrole) * 32);
        } else if ty == 2 {
            lv_wcopy(w, lv_pol + lv_below(lv_npol) * 32);
        } else if lv_param_is(q, 701, 4) {
            store64(w, lv_next());
            store64(w + 8, lv_next());
            store64(w + 16, lv_next());
            store64(w + 24, lv_next());
        }
        p = p + 1;
    }
    lv_get(LV_SUP, lv_st_supply, lv_zw, lv_zw);
    lv_get(LV_CAP, lv_st_cap, lv_zw, lv_zw);
    p = 0;
    while p < np fuel MAX_PARAMS {
        let q = p0 + p;
        if pa_ty[q] == 1 && !lv_param_is(q, 701, 4) {
            let d = LV_X;
            if op == lv_op_cap {
                let r = lv_below(6);
                u_set(LV_ONE, 1, 0, 0, 0);
                if r == 0 {
                    u_copy(d, LV_SUP);
                } else if r == 1 {
                    lv_sat_sub(d, LV_SUP, LV_ONE);
                } else if r == 2 {
                    u_set(d, U64_MAX, U64_MAX, 0, 0);
                } else if r == 3 {
                    u_set(d, 0, 0, 1, 0);
                } else if r == 4 {
                    u_set(LV_R1, lv_next(), 0, 0, 0);
                    lv_sat_add(d, LV_SUP, LV_R1);
                } else {
                    u_copy(LV_R0, LV_SUP);
                    lv_amount(d, 1);
                }
            } else if op == lv_op_mint || op == lv_op_mintm {
                let r = lv_below(9);
                if r == 0 {
                    // max_u256 - total_supply: no overflow, over the cap;
                    // half the time one more, which overflows the supply
                    // (Panic(0x11)) once it is above zero.
                    lv_max(d);
                    u_sub(d, d, LV_SUP);
                    if lv_below(2) == 0 {
                        u_set(LV_ONE, 1, 0, 0, 0);
                        lv_sat_add(d, d, LV_ONE);
                    }
                } else if r <= 3 {
                    u_set(d, lv_next(), 0, 0, 0);
                } else {
                    lv_sat_sub(LV_R0, LV_CAP, LV_SUP);
                    lv_amount(d, 1);
                }
            } else if op == lv_op_approve {
                if lv_below(4) == 0 {
                    lv_max(d);
                } else {
                    lv_get(LV_R0, lv_st_bal, lv_arg(0), lv_zw);
                    lv_amount(d, 1);
                }
            } else if (op == lv_op_tf || op == lv_op_tfm) && g20_to_reserved && lv_below(2) == 0 {
                // Within any allowance, so the reserved check is reached.
                u_zero(d);
            } else if op == lv_op_tf || op == lv_op_tfm {
                lv_get(LV_R0, lv_st_allow, lv_arg(1), lv_arg(0));
                lv_get(LV_R1, lv_st_bal, lv_arg(1), lv_zw);
                lv_amount(d, 2);
            } else if g20_tok_sender && lv_below(2) == 0 {
                // Part of the pool: claims after it pay what is left.
                lv_get(LV_R0, lv_st_bal, lv_arg(0), lv_zw);
                let lo = limb[LV_R0 * 4];
                if limb[LV_R0 * 4 + 1] != 0 || limb[LV_R0 * 4 + 2] != 0 || limb[LV_R0 * 4 + 3] != 0 || lo == U64_MAX {
                    lo = U64_MAX - 1;
                }
                u_set(d, lv_below(lo + 1), 0, 0, 0);
            } else if op == lv_op_bb || op == lv_op_ba {
                lv_get(LV_R0, lv_st_bal, lv_arg(1), lv_zw);
                lv_amount(d, 1);
            } else {
                lv_get(LV_R0, lv_st_bal, lv_arg(0), lv_zw);
                lv_amount(d, 1);
            }
            lv_wslot(lv_arg(p), d);
        }
        p = p + 1;
    }
    return op;
}

// A registry edit as the policy admin.
fn lv_env() -> u64 {
    let k = lv_below(10);
    let counter = LV_MAX_CREATED;
    if k <= 1 {
        lv_ask(T_COUNTER, 0);
        counter = load64(rp_w);
    }
    if k == 0 && counter < LV_MAX_CREATED {
        let wl = lv_below(2) == 0;
        lv_name(rq_w, 705, 6);
        lv_wsmall(rq_w + 32, wl);
        lv_wzero(rq_w + 64);
        lv_wzero(rq_w + 96);
        if lv_ask(T_ENV, 4) == 0 && lv_nsimple < LV_MAX_U {
            lv_simple[lv_nsimple] = counter;
            lv_nsimple = lv_nsimple + 1;
        }
    } else if k == 1 && counter < LV_MAX_CREATED {
        let m = counter;
        if m < 2 {
            m = 2;
        }
        let a = lv_below(m);
        let b = lv_below(m);
        let c = lv_below(m);
        lv_name(rq_w, 711, 8);
        lv_wsmall(rq_w + 32, a);
        lv_wsmall(rq_w + 64, b);
        lv_wsmall(rq_w + 96, c);
        lv_ask(T_ENV, 4);
    } else {
        let policy = lv_simple[lv_below(lv_nsimple)];
        let acct = lv_below(lv_naddr);
        let set = lv_below(3) != 0;
        lv_name(rq_w, 719, 6);
        lv_wsmall(rq_w + 32, policy);
        lv_wcopy(rq_w + 64, lv_addr + acct * 32);
        lv_wsmall(rq_w + 96, set);
        lv_ask(T_ENV, 4);
    }
    lv_envs = lv_envs + 1;
    return 0;
}

// The PERMIT request for the permit in lv_args: deadlines at the clock's
// edge half the time, then how the reference signs it.
fn lv_permit() -> u64 {
    if lv_below(2) == 0 {
        let k = lv_below(4);
        let d = lv_ts + 3600;
        if k == 0 {
            d = lv_ts - 1;
        } else if k == 1 {
            d = lv_ts;
        } else if k == 2 {
            d = lv_ts + 1;
        }
        lv_wsmall(lv_arg(3), d);
    }
    let i = 0;
    while i < 4 fuel 4 {
        lv_wcopy(rq_w + i * 32, lv_arg(i));
        i = i + 1;
    }
    let m = lv_below(10);
    let v = 0;
    if m <= 4 {
        lv_name(rq_w + 128, 725, 5);
    } else if m == 5 {
        lv_name(rq_w + 128, 730, 9);
    } else if m == 6 {
        lv_name(rq_w + 128, 739, 11);
    } else if m == 7 {
        lv_name(rq_w + 128, 750, 14);
    } else if m == 8 {
        lv_name(rq_w + 128, 764, 5);
        let b = lv_below(3);
        v = 29;
        if b < 2 {
            v = b;
        }
    } else {
        lv_name(rq_w + 128, 769, 6);
    }
    lv_wsmall(rq_w + 160, v);
    lv_ask(T_PERMIT, 6);
    lv_permits = lv_permits + 1;
    return 0;
}

fn gen_tip20_step(step: u64) -> u64 {
    if step % 512 == 511 {
        lv_ask(T_REGRANT, 0);
        lv_ask(T_CELLS, 0);
    }
    if lv_below(8) == 0 {
        lv_env();
        lv_ask(T_CELLS, 0);
        return 0;
    }
    let op = lv_gen_op();
    // Time moves on (permit deadlines read it).
    if lv_below(4) == 0 {
        lv_ts = lv_ts + lv_below(40);
        lv_time();
    }
    if op == lv_op_permit {
        lv_permit();
    }
    lv_ask(T_EXTERNS, 0);
    lv_name_src(rq_w, op_s[op], op_e[op]);
    let p = 0;
    while p < op_np[op] fuel MAX_PARAMS {
        lv_wcopy(rq_w + (p + 1) * 32, lv_arg(p));
        p = p + 1;
    }
    if lv_ask(T_OP, op_np[op] + 1) == 0 {
        lv_ops_ok = lv_ops_ok + 1;
        if op == lv_op_permit {
            lv_pok = lv_pok + 1;
        }
    }
    lv_ask(T_CELLS, 0);
    return 0;
}

fn gen_tip20_start(seed: u64) -> u64 {
    lv_ask(T_CELLS, lv_list());
    lv_ts = LV_T0 + seed % 4096;
    lv_time();
    return 0;
}
@legacy;
