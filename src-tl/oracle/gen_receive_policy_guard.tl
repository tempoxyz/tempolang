// receive_policy_guard's generator for the live driver (oracle/live.tl's
// interface). examples/precompiles/receive_policy_guard.tl against
// ReceivePolicyGuard (oracle/src/precompiles/receive_policy_guard.rs).
// After NEW and UNIVERSE: CELLS (genesis), TIME (T0 + seed % 4096: the
// block time stays there, receipts hash it); then per step
//   - when the nonce left the window (above GRP_WINDOW, below 2^64 - 2), or
//     sits at 2^64 - 1 (one step in four): ENV nonce (back into 0..=GRP_WINDOW,
//     or 2^64 - 2 / 2^64 - 1 one time in eight), CELLS;
//   - one step in 300: ENV genesis; one in 40: ENV pause (on a quarter of
//     the time); one in 30: ENV black (an actor on pathUSD's blacklist a
//     third of the time, else off); one in 20 (one in 4 in the first 100
//     steps): ENV akey (back to the main key a third of the time, else an
//     access key of an actor with a pathUSD limit of 0, 1, below 1000 or
//     2^64, so reroute claims by that actor as recovery authority meet
//     SpendingLimitExceeded); each followed by CELLS;
//   - an op drawn by weight (store_blocked 5, claim 5, burn_blocked_receipt
//     2). store_blocked: reason 1..2, kind 0..1, an amount (0, 1, small, 2^64,
//     2^95); its receipt must not be unclaimed already (the nonce went back),
//     else the step claims that receipt instead; EXTERNS2, WITNESS (key),
//     OP, CELLS. claim and burn_blocked_receipt: mostly a funded receipt, a
//     destination mostly among the actors; EXTERNS2 (priced on the receipt
//     and destination), then the claimer mostly among the receipt's recovery
//     authority (is_recovery_authority, now loaded), the burner mostly actor
//     1 (BURN_BLOCKED_ROLE); OP, CELLS;
//   - every third step, after its op: balance_of of a bytes32 word of the
//     universe in turn (no draw, so a seed draws the ops it drew before
//     balance_of was added); EXTERNS2 (receipt_invalid), OP, CELLS.
// UNIVERSE (receive_policy_guard.rs): actors 0..3, address(0), the guard, a
// registered and an unregistered virtual address, pathUSD; bytes32 words 0,
// a stray word, then the receipt key of every (nonce, reason, kind), nonces
// 1..=GRP_WINDOW and 2^64 - 2, reason-major then kind; u64 ids 0..=
// GRP_WINDOW + 1, 2^64 - 2, 2^64 - 1.

const GRP_WINDOW = 10;
const GRP_MSG_LEN = 103;

var grp_msgs: [u8; GRP_MSG_LEN] = "store_blockedclaimburn_blocked_receiptnoncebalancesgenesispauseblackis_recovery_authorityakeybalance_of";
var grp_op: [u64; 4];
var grp_wt: [u64; 3];
var grp_st_nonce: u64;
var grp_st_bal: u64;
var grp_st_auth: u64;
var grp_cand: [u64; LV_MAX_U];
var grp_kw: u64;

fn grp_name(w: u64, o: u64, n: u64) -> u64 {
    lv_wzero(w);
    let i = 0;
    while i < n fuel 32 {
        store8(w + i, grp_msgs[o + i]);
        i = i + 1;
    }
    return 0;
}

fn gen_receive_policy_guard_init() -> u64 {
    grp_name(rq_w, 0, 13);
    grp_op[0] = lv_need_op_w(rq_w);
    grp_wt[0] = 5;
    grp_name(rq_w, 13, 5);
    grp_op[1] = lv_need_op_w(rq_w);
    grp_wt[1] = 5;
    grp_name(rq_w, 18, 20);
    grp_op[2] = lv_need_op_w(rq_w);
    grp_wt[2] = 2;
    grp_name(rq_w, 93, 10);
    grp_op[3] = lv_need_op_w(rq_w);
    grp_name(rq_w, 38, 5);
    grp_st_nonce = lv_need_state_w(rq_w);
    grp_name(rq_w, 43, 8);
    grp_st_bal = lv_need_state_w(rq_w);
    grp_name(rq_w, 68, 21);
    grp_st_auth = lv_need_state_w(rq_w);
    grp_kw = arena_alloc(32);
    return 0;
}

fn gen_receive_policy_guard_start(seed: u64) -> u64 {
    lv_ask(T_CELLS, lv_list());
    lv_ts = LV_T0 + seed % 4096;
    lv_time();
    return 0;
}

// The tl side's nonce (the reference's, after the last CELLS).
fn grp_nonce() -> u64 {
    lv_get(LV_X, grp_st_nonce, lv_zw, lv_zw);
    return limb[LV_X * 4];
}

// The word index of the receipt key of (nonce n, reason r, kind k), or NIL.
fn grp_key_idx(n: u64, r: u64, k: u64) -> u64 {
    if n >= 1 && n <= GRP_WINDOW {
        return 2 + (n - 1) * 4 + (r - 1) * 2 + k;
    }
    if n == U64_MAX - 1 {
        return 2 + GRP_WINDOW * 4 + (r - 1) * 2 + k;
    }
    return NIL;
}

fn grp_funded(i: u64) -> u64 {
    lv_get(LV_X, grp_st_bal, lv_b32 + i * 32, lv_zw);
    return !u_is_zero(LV_X);
}

// A receipt key at w: mostly a funded one, else any word.
fn grp_key(w: u64) -> u64 {
    let n = 0;
    let i = 2;
    while i < lv_nb32 fuel LV_MAX_U {
        if grp_funded(i) {
            grp_cand[n] = i;
            n = n + 1;
        }
        i = i + 1;
    }
    if n > 0 && lv_below(6) != 0 {
        return lv_wcopy(w, lv_b32 + grp_cand[lv_below(n)] * 32);
    }
    return lv_wcopy(w, lv_b32 + lv_below(lv_nb32) * 32);
}

fn grp_amount(w: u64) -> u64 {
    lv_wzero(w);
    let r = lv_below(16);
    if r == 0 {
        return 0;
    }
    if r == 1 {
        store64(w + 8, 1);
        return 0;
    }
    if r == 2 {
        store64(w + 8, 2147483648);
        return 0;
    }
    if r == 3 {
        return lv_wsmall(w, 1);
    }
    return lv_wsmall(w, 1 + lv_below(1000000));
}

fn grp_env(o: u64, n: u64, a: u64, b: u64) -> u64 {
    grp_name(rq_w, o, n);
    lv_wsmall(rq_w + 32, a);
    lv_wsmall(rq_w + 64, b);
    lv_wzero(rq_w + 96);
    lv_env4();
    lv_cells();
    return 0;
}

// claim (k = 1) or burn_blocked_receipt (k = 2) of the key word at kw.
fn grp_release(k: u64, kw: u64) -> u64 {
    let j = 0;
    while j < 8 fuel 8 {
        lv_wzero(lv_arg(j));
        j = j + 1;
    }
    if k == 1 {
        let to = lv_below(lv_na);
        if lv_below(5) == 0 {
            to = lv_below(lv_naddr);
        }
        lv_wcopy(lv_arg(1), lv_addr + to * 32);
        lv_wcopy(lv_arg(2), kw);
    } else {
        lv_wcopy(lv_arg(1), kw);
    }
    lv_externs2(grp_op[k], 1);
    let s = lv_below(lv_naddr);
    if k == 1 && lv_below(5) != 0 {
        let n = 0;
        let i = 0;
        while i < lv_naddr fuel LV_MAX_U {
            lv_get(LV_X, grp_st_auth, lv_addr + i * 32, lv_zw);
            if !u_is_zero(LV_X) {
                grp_cand[n] = i;
                n = n + 1;
            }
            i = i + 1;
        }
        if n > 0 {
            s = grp_cand[lv_below(n)];
        }
    } else if k == 2 && lv_below(3) != 0 {
        s = 1;
    }
    lv_wcopy(lv_arg(0), lv_addr + s * 32);
    lv_op(grp_op[k], 0);
    lv_cells();
    return 0;
}

// ENV akey: the main key again, or an actor's access key with a limit.
fn grp_akey() -> u64 {
    grp_name(rq_w, 89, 4);
    lv_wzero(rq_w + 32);
    lv_wzero(rq_w + 64);
    lv_wzero(rq_w + 96);
    if lv_below(3) != 0 {
        lv_wcopy(rq_w + 32, lv_addr + lv_below(lv_na) * 32);
        let r = lv_below(4);
        if r == 1 {
            lv_wsmall(rq_w + 64, 1);
        } else if r == 2 {
            lv_wsmall(rq_w + 64, lv_below(1000));
        } else if r == 3 {
            store64(rq_w + 72, 1);
        }
    }
    lv_env4();
    lv_cells();
    return 0;
}

fn grp_step(step: u64) -> u64 {
    let n = grp_nonce();
    if (n > GRP_WINDOW && n < U64_MAX - 1) || (n == U64_MAX && lv_below(4) == 0) {
        let to = lv_below(GRP_WINDOW + 1);
        if lv_below(8) == 0 {
            to = U64_MAX - 1 + lv_below(2);
        }
        grp_env(38, 5, to, 0);
    }
    if lv_below(300) == 0 {
        grp_env(51, 7, 0, 0);
    }
    if lv_below(40) == 0 {
        grp_env(58, 5, lv_below(4) == 0, 0);
    }
    if lv_below(30) == 0 {
        grp_name(rq_w, 63, 5);
        lv_wcopy(rq_w + 32, lv_addr + lv_below(lv_na) * 32);
        lv_wsmall(rq_w + 64, lv_below(3) == 0);
        lv_wzero(rq_w + 96);
        lv_env4();
        lv_cells();
    }
    let ak = 20;
    if step < 100 {
        ak = 4;
    }
    if lv_below(ak) == 0 {
        grp_akey();
    }
    let x = lv_below(grp_wt[0] + grp_wt[1] + grp_wt[2]);
    let k = 0;
    if x >= grp_wt[0] {
        k = 1;
        if x >= grp_wt[0] + grp_wt[1] {
            k = 2;
        }
    }
    if k == 0 {
        let r = 1 + lv_below(2);
        let kind = lv_below(2);
        n = grp_nonce();
        let m = n;
        if m == 0 {
            m = 1;
        }
        let ki = grp_key_idx(m, r, kind);
        if ki != NIL && grp_funded(ki) {
            // The nonce went back to an unclaimed receipt: claim it instead.
            return grp_release(1, lv_b32 + ki * 32);
        }
        let j = 0;
        while j < 8 fuel 8 {
            lv_wzero(lv_arg(j));
            j = j + 1;
        }
        grp_amount(lv_arg(1));
        lv_wsmall(lv_arg(2), r);
        lv_wsmall(lv_arg(3), kind);
        lv_externs2(grp_op[0], 1);
        lv_witness(grp_op[0]);
        lv_op(grp_op[0], 0);
        lv_cells();
        return 0;
    }
    grp_key(grp_kw);
    return grp_release(k, grp_kw);
}
// balance_of of the universe's bytes32 word (step / 3) mod lv_nb32, every
// third step.
fn grp_view(step: u64) -> u64 {
    if step % 3 != 2 || lv_nb32 == 0 {
        return 0;
    }
    let j = 0;
    while j < 8 fuel 8 {
        lv_wzero(lv_arg(j));
        j = j + 1;
    }
    lv_wcopy(lv_arg(0), lv_b32 + ((step / 3) % lv_nb32) * 32);
    lv_externs2(grp_op[3], 1);
    lv_op(grp_op[3], 0);
    lv_cells();
    return 0;
}

fn gen_receive_policy_guard_step(step: u64) -> u64 {
    grp_step(step);
    return grp_view(step);
}
@legacy;
