// The fee_manager generator of the live driver (oracle/live.tl): a port of
// the former Rust recorder's fees::gen_op (oracle/src/fees.rs) and its
// session loop (proto_programs.rs record_program). Build after live.tl;
// gen_fee_manager_init, _start and _step are live.tl's generator interface.
//
// Session (docs/ARCHITECTURE.md, Oracle, fee_manager): after NEW and UNIVERSE,
// gen_fee_manager_start loads the ghost cells (fee_escrow, token_supply) with
// one CELLS and sets the compared list (every other own cell over the
// universe) with a second; then per step either
//   - outside a transaction, one step in sixteen: ENV blacklist (an actor,
//     or the fee manager one time in five; restrict one time in three) or
//     ENV pause (pathUSD, A or B; pause one time in three), CELLS;
//   - or an op drawn as fees::gen_op drew it: EXTERNS2 (the op's words, so
//     the price externs are the reference's for these arguments), OP (the
//     arguments, then the block's beneficiary as context), CELLS; a
//     collect_fee_pre_tx that succeeds opens a transaction (payer, token,
//     beneficiary, max), which a later collect_fee_post_tx settles with
//     actual + refund = max (one draw in three while it is open); when the
//     transaction ends (post_tx, or a failed pre_tx) ENV endtx, CELLS.
//
// The universe (UNIVERSE's reply for fee_manager): actors 0..3, zero, the
// receive-policy guard, pathUSD, A, B, E, FEE_MANAGER as addresses, and the
// 16 pool ids (x-major over the four tokens) as the bytes32 keys. Payer
// probes (the fee manager as mint / rebalance_swap sender or pre_tx payer,
// 1 in 24; as post_tx's payer, 1 in 8) are answered by the shim with the
// caller contract's reason (FeeManagerPays, FeeAccounting), which tl must
// match. The generator reads the state it needs from the tl side right after
// a CELLS reply, so it sees the reference's values.

const GF_R0 = 65548;
const GF_R1 = 65549;
const GF_R2 = 65550;
const GF_X = 65551;
const GF_T = 65552;
const GF_U = 65553;
const GF_ONE = 65554;
const GF_M = 65555;
const GF_V = 65556;
const GF_MSG_LEN = 284;
const GF_N_OPS = 8;
const GF_MAXH = 64;

var gf_msgs: [u8; GF_MSG_LEN] = "set_validator_tokenset_user_tokendistribute_feesmintburnrebalance_swapcollect_fee_pre_txcollect_fee_post_txbalancevalidator_tokensreserve_validatorreserve_userlp_balancelp_supplyfee_escrowtoken_supplyblacklistpauseendtxgen_fee_manager: the program lacks gen_fee_manager: bad universe\n";
var gf_op: [u64; GF_N_OPS];
var gf_ready: u64;
var gf_st_bal: u64;
var gf_st_vt: u64;
var gf_st_rv: u64;
var gf_st_ru: u64;
var gf_st_lpb: u64;
var gf_st_lps: u64;
var gf_st_esc: u64;
var gf_st_sup: u64;
var gf_tx: u64;
var gf_txw: u64;
var gf_ben: u64;
var gf_tok: u64;
var gf_fm: u64;
var gf_hold: [u64; GF_MAXH];
var gf_envs: u64;
var gf_endtx: u64;

fn gf_src_is(s: u64, e: u64, o: u64, n: u64) -> u64 {
    if e - s != n {
        return 0;
    }
    let i = 0;
    while i < n fuel 64 {
        if src[s + i] != gf_msgs[o + i] {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn gf_lacks(o: u64, n: u64) -> u64 {
    let i = 0;
    while i < 35 fuel 64 {
        put(gf_msgs[219 + i]);
        i = i + 1;
    }
    i = 0;
    while i < n fuel 64 {
        put(gf_msgs[o + i]);
        i = i + 1;
    }
    put('\n');
    return lv_die(2);
}

fn gf_find_op(o: u64, n: u64) -> u64 {
    let i = 0;
    while i < n_ops fuel MAX_OPS {
        if gf_src_is(op_s[i], op_e[i], o, n) {
            return i;
        }
        i = i + 1;
    }
    gf_lacks(o, n);
    return NIL;
}

fn gf_find_state(o: u64, n: u64) -> u64 {
    let i = 0;
    while i < n_states fuel MAX_STATES {
        if gf_src_is(st_s[i], st_e[i], o, n) {
            return i;
        }
        i = i + 1;
    }
    gf_lacks(o, n);
    return NIL;
}

fn gf_name(w: u64, o: u64, n: u64) -> u64 {
    lv_wzero(w);
    let i = 0;
    while i < n fuel 32 {
        store8(w + i, gf_msgs[o + i]);
        i = i + 1;
    }
    return 0;
}

// The CELLS request at rq_w for the ghost states (ghost = 1) or every other
// own state (ghost = 0) over the universe; returns its word count.
fn gf_list(ghost: u64) -> u64 {
    let n = 0;
    let s = 0;
    while s < n_states fuel MAX_STATES {
        let g = s == gf_st_esc || s == gf_st_sup;
        if !st_ext[s] && g == ghost {
            let n0 = 1;
            if st_kind[s] >= 1 {
                n0 = lv_dom_n(st_k0ty[s]);
            }
            let n1 = 1;
            if st_kind[s] == 2 {
                n1 = lv_dom_n(st_k1ty[s]);
            }
            let i = 0;
            while i < n0 fuel LV_MAX_U {
                let j = 0;
                while j < n1 fuel LV_MAX_U {
                    let w = rq_w + n * 96;
                    lv_name_src(w, st_s[s], st_e[s]);
                    lv_wzero(w + 32);
                    lv_wzero(w + 64);
                    if st_kind[s] >= 1 {
                        lv_wcopy(w + 32, lv_dom(st_k0ty[s], i));
                    }
                    if st_kind[s] == 2 {
                        lv_wcopy(w + 64, lv_dom(st_k1ty[s], j));
                    }
                    n = n + 1;
                    j = j + 1;
                }
                i = i + 1;
            }
        }
        s = s + 1;
    }
    return n * 3;
}

fn gen_fee_manager_init() -> u64 {
    if !gf_ready {
        gf_op[0] = gf_find_op(0, 19);
        gf_op[1] = gf_find_op(19, 14);
        gf_op[2] = gf_find_op(33, 15);
        gf_op[3] = gf_find_op(48, 4);
        gf_op[4] = gf_find_op(52, 4);
        gf_op[5] = gf_find_op(56, 14);
        gf_op[6] = gf_find_op(70, 18);
        gf_op[7] = gf_find_op(88, 19);
        gf_st_bal = gf_find_state(107, 7);
        gf_st_vt = gf_find_state(114, 16);
        gf_st_rv = gf_find_state(130, 17);
        gf_st_ru = gf_find_state(147, 12);
        gf_st_lpb = gf_find_state(159, 10);
        gf_st_lps = gf_find_state(169, 9);
        gf_st_esc = gf_find_state(178, 10);
        gf_st_sup = gf_find_state(188, 12);
        gf_txw = arena_alloc(4 * 32);
        gf_ben = arena_alloc(32);
        gf_ready = 1;
    }
    return 0;
}

fn gen_fee_manager_start(seed: u64) -> u64 {
    // actors, zero, guard, four tokens, FEE_MANAGER; 16 pools.
    if lv_naddr != lv_na + 7 || lv_nrole != 16 || lv_na > GF_MAXH {
        let i = 0;
        while i < 30 fuel 64 {
            put(gf_msgs[254 + i]);
            i = i + 1;
        }
        lv_die(2);
    }
    gf_tok = lv_addr + (lv_na + 2) * 32;
    gf_fm = lv_addr + (lv_na + 6) * 32;
    gf_tx = 0;
    lv_ask(T_CELLS, gf_list(1));
    lv_ask(T_CELLS, gf_list(0));
    return 0;
}

// ---- draws ----

fn gf_iszero(a: u64) -> u64 {
    return (limb[a * 4] | limb[a * 4 + 1] | limb[a * 4 + 2] | limb[a * 4 + 3]) == 0;
}

// d = d << 1; returns the bit shifted out.
fn gf_shl1(d: u64) -> u64 {
    let c = 0;
    let i = 0;
    while i < 4 fuel 4 {
        let x = limb[d * 4 + i];
        limb[d * 4 + i] = ((x & 0x7fffffffffffffff) << 1) | c;
        c = x >> 63;
        i = i + 1;
    }
    return c;
}

// d = a * c mod 2^256 for c < 2^64.
fn gf_mul64(d: u64, a: u64, c: u64) -> u64 {
    let carry = 0;
    let i = 0;
    while i < 4 fuel 4 {
        let lo = mul64(limb[a * 4 + i], c);
        let hi = m_hi;
        limb[d * 4 + i] = add64(lo, carry, 0);
        carry = hi + u_carry;
        i = i + 1;
    }
    return 0;
}

// d = floor(a / k) for 0 < k < 2^32.
fn gf_div64(d: u64, a: u64, k: u64) -> u64 {
    u_divmod32(d, a, k);
    return 0;
}

// d = a mod m (m != 0; d is neither a nor m).
fn gf_mod(d: u64, a: u64, m: u64) -> u64 {
    u_zero(d);
    let i = 256;
    while i > 0 fuel 256 {
        i = i - 1;
        let c = gf_shl1(d);
        limb[d * 4] = limb[d * 4] | ((limb[a * 4 + i / 64] >> (i % 64)) & 1);
        if c || u_cmp(d, m) != 0 {
            u_sub(d, d, m);
        }
    }
    return 0;
}

// Slot d = the tl side's balance[tok][who] (words).
fn gf_bal(d: u64, tok: u64, who: u64) -> u64 {
    return lv_get(d, gf_st_bal, tok, who);
}

// An amount (fees::pick_amount) with nrel related values in GF_R0..
fn gf_pick(d: u64, nrel: u64) -> u64 {
    u_set(GF_ONE, 1, 0, 0, 0);
    if lv_below(2) == 0 && !gf_iszero(GF_R0) {
        // 1 + (a * b) % min(rel0, 2^128 - 1): fits the first bound.
        u_set(GF_M, U64_MAX, U64_MAX, 0, 0);
        if u_cmp(GF_R0, GF_M) == 0 {
            u_copy(GF_M, GF_R0);
        }
        u_set(GF_T, lv_next(), 0, 0, 0);
        gf_mul64(GF_T, GF_T, lv_next());
        gf_mod(d, GF_T, GF_M);
        u_add(d, d, GF_ONE);
        return 0;
    }
    let k = lv_below(14);
    if k == 0 {
        u_zero(d);
    } else if k == 1 {
        u_set(d, 1 + lv_below(3000), 0, 0, 0);
    } else if k <= 7 {
        let r = GF_R0 + lv_below(nrel);
        let j = lv_below(5);
        if j == 0 {
            lv_sat_sub(d, r, GF_ONE);
        } else if j == 1 {
            lv_sat_add(d, r, GF_ONE);
        } else if j == 2 {
            gf_div64(d, r, 1 + lv_below(9));
        } else {
            u_copy(d, r);
        }
    } else if k <= 9 {
        u_set(d, lv_below(4294967296), 0, 0, 0);
    } else if k == 10 {
        u_set(d, U64_MAX, U64_MAX, 0, 0);
    } else if k == 11 {
        u_set(d, 0, 0, 1, 0);
    } else if k == 12 {
        u_set(d, U64_MAX - lv_below(2), U64_MAX, U64_MAX, U64_MAX);
    } else {
        u_set(d, lv_next(), 0, 0, 0);
        let s = lv_below(160);
        let i = 0;
        while i < s fuel 160 {
            gf_shl1(d);
            i = i + 1;
        }
    }
    return 0;
}

fn gf_actor() -> u64 {
    return lv_addr + lv_below(lv_na) * 32;
}

// Any address of the universe but the fee manager one time in eight.
fn gf_holder() -> u64 {
    if lv_below(8) == 0 {
        return lv_addr + lv_below(lv_naddr - 1) * 32;
    }
    return gf_actor();
}

// A recipient: the fee manager about one time in eight.
fn gf_recip() -> u64 {
    if lv_below(8) == 0 {
        return gf_fm;
    }
    return gf_holder();
}

fn gf_token() -> u64 {
    if lv_below(16) == 0 {
        return gf_actor();
    }
    return gf_tok + lv_below(4) * 32;
}

fn gf_usd() -> u64 {
    if lv_below(10) == 0 {
        return gf_token();
    }
    return gf_tok + lv_below(3) * 32;
}

// The index of token word w among the four, or 4.
fn gf_tix(w: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        if lv_wsame(gf_tok + i * 32, w) {
            return i;
        }
        i = i + 1;
    }
    return 4;
}

// The pool id of (x, y) for two tokens, else the zero word.
fn gf_pid(x: u64, y: u64) -> u64 {
    let a = gf_tix(x);
    let b = gf_tix(y);
    if a < 4 && b < 4 {
        return lv_role + (a * 4 + b) * 32;
    }
    return lv_zw;
}

// A payer probe: the fee manager as the payer, one draw in 24.
fn gf_probe() -> u64 {
    return lv_below(24) == 0;
}

// The word at w = the validator token the handler resolves for the
// beneficiary word b (pathUSD when unset).
fn gf_vt(w: u64, b: u64) -> u64 {
    lv_get(GF_V, gf_st_vt, b, lv_zw);
    if gf_iszero(GF_V) {
        lv_wcopy(w, gf_tok);
    } else {
        lv_wslot(w, GF_V);
    }
    return 0;
}

// Draw an op (fees::gen_op): its arguments into lv_args, the beneficiary
// context word into gf_ben; returns the op.
fn gf_gen() -> u64 {
    lv_wzero(gf_ben);
    if gf_tx {
        if lv_below(3) == 0 {
            slot_from(GF_M, gf_txw + 96);
            u_set(GF_ONE, 1, 0, 0, 0);
            let k = lv_below(4);
            if k == 0 {
                u_zero(GF_X);
            } else if k == 1 {
                u_copy(GF_X, GF_M);
            } else if gf_iszero(GF_M) {
                u_zero(GF_X);
            } else {
                u_add(GF_T, GF_M, GF_ONE);
                u_set(GF_U, lv_next(), 0, 0, 0);
                gf_mod(GF_X, GF_U, GF_T);
            }
            u_sub(GF_U, GF_M, GF_X);
            gf_vt(lv_arg(2), gf_txw + 64);
            if lv_below(8) == 0 {
                lv_wcopy(lv_arg(0), gf_fm);
            } else {
                lv_wcopy(lv_arg(0), gf_txw);
            }
            lv_wcopy(lv_arg(1), gf_txw + 32);
            lv_wcopy(lv_arg(3), gf_txw + 64);
            lv_wslot(lv_arg(4), GF_X);
            lv_wslot(lv_arg(5), GF_U);
            lv_wcopy(gf_ben, gf_txw + 64);
            return gf_op[7];
        }
    } else if lv_below(3) == 0 {
        if gf_probe() {
            lv_wcopy(lv_arg(0), gf_fm);
        } else {
            lv_wcopy(lv_arg(0), gf_holder());
        }
        lv_wcopy(lv_arg(1), gf_usd());
        lv_wcopy(gf_ben, gf_actor());
        gf_vt(lv_arg(2), gf_ben);
        lv_get(GF_X, gf_st_rv, lv_arg(1), lv_arg(2));
        gf_bal(GF_R0, lv_arg(1), lv_arg(0));
        gf_mul64(GF_R1, GF_X, 10000);
        gf_div64(GF_R1, GF_R1, 9970);
        u_set(GF_R2, 1000000, 0, 0, 0);
        gf_pick(GF_X, 3);
        if lv_below(4) != 0 {
            gf_bal(GF_T, lv_arg(1), lv_arg(0));
            if u_cmp(GF_X, GF_T) == 2 {
                u_copy(GF_X, GF_T);
            }
        }
        lv_wslot(lv_arg(3), GF_X);
        lv_wsmall(lv_arg(4), lv_below(8) == 0);
        return gf_op[6];
    }
    let k = lv_below(20);
    if k <= 1 {
        let s = gf_actor();
        let b = s;
        if lv_below(4) == 0 {
            b = s;
        } else {
            b = gf_actor();
        }
        let t = 0;
        if lv_below(6) == 0 {
            t = gf_holder();
        } else {
            t = gf_token();
        }
        lv_wcopy(lv_arg(0), s);
        lv_wcopy(lv_arg(1), t);
        lv_wcopy(lv_arg(2), b);
        return gf_op[0];
    }
    if k <= 3 {
        lv_wcopy(lv_arg(0), gf_actor());
        lv_wcopy(lv_arg(1), gf_token());
        return gf_op[1];
    }
    if k <= 6 {
        lv_wcopy(lv_arg(0), gf_recip());
        lv_wcopy(lv_arg(1), gf_token());
        return gf_op[2];
    }
    if k <= 11 {
        if gf_probe() {
            lv_wcopy(lv_arg(0), gf_fm);
        } else {
            lv_wcopy(lv_arg(0), gf_actor());
        }
        gf_pair();
        lv_wcopy(lv_arg(3), gf_pid(lv_arg(1), lv_arg(2)));
        gf_bal(GF_R0, lv_arg(2), lv_arg(0));
        u_set(GF_R1, 2002, 0, 0, 0);
        lv_get(GF_R2, gf_st_rv, lv_arg(1), lv_arg(2));
        gf_pick(GF_X, 3);
        lv_wslot(lv_arg(4), GF_X);
        if lv_below(2) == 0 {
            lv_wcopy(lv_arg(5), lv_arg(0));
        } else {
            lv_wcopy(lv_arg(5), gf_recip());
        }
        return gf_op[3];
    }
    if k <= 15 {
        gf_pair();
        let p = gf_pid(lv_arg(1), lv_arg(2));
        lv_wcopy(lv_arg(3), p);
        // A sender holding LP in the pool, when there is one.
        let nh = 0;
        let i = 0;
        while i < lv_na fuel GF_MAXH {
            lv_get(GF_X, gf_st_lpb, p, lv_addr + i * 32);
            if !gf_iszero(GF_X) {
                gf_hold[nh] = i;
                nh = nh + 1;
            }
            i = i + 1;
        }
        if nh > 0 && lv_below(4) != 0 {
            lv_wcopy(lv_arg(0), lv_addr + gf_hold[lv_below(nh)] * 32);
        } else {
            lv_wcopy(lv_arg(0), gf_actor());
        }
        lv_get(GF_R0, gf_st_lpb, p, lv_arg(0));
        lv_get(GF_R1, gf_st_lps, p, lv_zw);
        gf_pick(GF_X, 2);
        lv_wslot(lv_arg(4), GF_X);
        lv_wcopy(lv_arg(5), gf_recip());
        return gf_op[4];
    }
    if gf_probe() {
        lv_wcopy(lv_arg(0), gf_fm);
    } else {
        lv_wcopy(lv_arg(0), gf_actor());
    }
    gf_pair();
    lv_get(GF_R0, gf_st_ru, lv_arg(1), lv_arg(2));
    gf_bal(GF_X, lv_arg(2), lv_arg(0));
    gf_mul64(GF_R1, GF_X, 10000);
    gf_div64(GF_R1, GF_R1, 9985);
    gf_pick(GF_X, 2);
    lv_wslot(lv_arg(3), GF_X);
    lv_wcopy(lv_arg(4), gf_recip());
    return gf_op[5];
}

// (user token, validator token) into args 1 and 2: the same token one time
// in twelve.
fn gf_pair() -> u64 {
    lv_wcopy(lv_arg(1), gf_usd());
    if lv_below(12) == 0 {
        lv_wcopy(lv_arg(2), lv_arg(1));
    } else {
        lv_wcopy(lv_arg(2), gf_usd());
    }
    return 0;
}

// The op's words (name, then its arguments) at rq_w; returns their count.
fn gf_words(op: u64) -> u64 {
    lv_name_src(rq_w, op_s[op], op_e[op]);
    let p = 0;
    while p < op_np[op] fuel MAX_PARAMS {
        lv_wcopy(rq_w + (p + 1) * 32, lv_arg(p));
        p = p + 1;
    }
    return op_np[op] + 1;
}

fn gf_env4(o: u64, n: u64, a: u64, b: u64) -> u64 {
    gf_name(rq_w, o, n);
    lv_wcopy(rq_w + 32, a);
    lv_wsmall(rq_w + 64, b);
    lv_wzero(rq_w + 96);
    lv_ask(T_ENV, 4);
    return 0;
}

fn gen_fee_manager_step(step: u64) -> u64 {
    if !gf_tx && lv_below(16) == 0 {
        if lv_below(2) == 0 {
            let a = lv_zw;
            if lv_below(5) == 0 {
                a = gf_fm;
            } else {
                a = gf_actor();
            }
            gf_env4(200, 9, a, lv_below(3) == 0);
        } else {
            let t = gf_tok + lv_below(3) * 32;
            gf_env4(209, 5, t, lv_below(3) == 0);
        }
        lv_envs = lv_envs + 1;
        gf_envs = gf_envs + 1;
        lv_ask(T_CELLS, 0);
        return 0;
    }
    let op = gf_gen();
    lv_ask(T_EXTERNS2, gf_words(op));
    let n = gf_words(op);
    lv_wcopy(rq_w + n * 32, gf_ben);
    let r = lv_ask(T_OP, n + 1);
    if r == 0 {
        lv_ops_ok = lv_ops_ok + 1;
    }
    lv_ask(T_CELLS, 0);
    let end = 0;
    if op == gf_op[6] {
        if r == 0 {
            gf_tx = 1;
            lv_wcopy(gf_txw, lv_arg(0));
            lv_wcopy(gf_txw + 32, lv_arg(1));
            lv_wcopy(gf_txw + 64, gf_ben);
            lv_wcopy(gf_txw + 96, lv_arg(3));
        } else {
            end = 1;
        }
    }
    if op == gf_op[7] {
        end = 1;
    }
    if end {
        gf_env4(214, 5, lv_zw, 0);
        gf_tx = 0;
        gf_endtx = gf_endtx + 1;
        lv_ask(T_CELLS, 0);
    }
    return 0;
}
