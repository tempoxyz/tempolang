// node handler_ft.tl: the transaction handler's fast lanes (docs/ENGINE.md
// section 3 item 4, workstream W5), checked. Each lane does one step of
// node/handler.tl's hd_aa for the shape txgen's tip20 preset sends (a 0x76
// transfer of a TIP-20 token on an expiring nonce, its fee in the
// validator's token) with the same reads, writes, warm marks, gas and logs
// as the generic code it stands in for, but each slot looked up once and
// its key derived directly, not through the generic layers (the gen0
// program's cell reads, the dispatcher, the mapping memo). Globals and
// helpers stay in handler.tl, which is built first.
//
// HD_FT = 0 builds the generic path only: node/sources.sh writes that copy
// of this file when HD_FT=0 is set, which tests/node/ft/run.sh uses to
// check blocks the lanes built against an importer without them.
const HD_FT = 1;

// 256 bytes of scratch: a mapping preimage (0..64), its digest (64..96), a
// value's 32 bytes (96..128) and two words (128..160, 160..192).
const HD_FT_BYTES = 256;
var hd_ft_b: u64;

@span(return, HD_FT_BYTES) fn hd_ftb() -> u64 {
    if hd_ft_b == 0 {
        hd_ft_b = nd_alloc(HD_FT_BYTES);
    }
    if hd_ft_b == 0 { exit(99); }
    return hd_ft_b;
}

// ---- the expiring nonce ---------------------------------------------------

// The NonceManager slot k32's state.tl entry, read as hd_sload reads it
// (looked up, made and loaded when new, then the slot and the account
// warmed): the entry, below SX_MAXS.
@grant(rawstate) @effect(txstate) @span(k32, 32) fn hd_ftn_ent(k32: u64) -> u64 {
    if hd_a_nonce == 0 { exit(99); }   // hd_aa_init allocated it
    let e = hd_ent(hd_a_nonce, k32);
    if e >= SX_MAXS {
        rt_fatal(95); return 0;
    }
    hd_warm(hd_a_nonce, e);
    return e;
}

// Entry e takes word w, as hd_sstore writes it (journaled, only when it
// changes the value).
@grant(rawstate) @effect(txstate) fn hd_ftn_set(e: u64, w: u64) -> u64 {
    if e >= SX_MAXS {
        rt_fatal(95); return 0;
    }
    if w_eq(w, sx_ent(e) + 40) == 0 {
        sx_sto_write(e, w);
    }
    return 0;
}

// The slot of expiring_nonce_seen[k32] (32 bytes) into out32:
// keccak256(k32 || pad32(HD_SEEN)), as hd_map derives it, without its memo
// (a replay hash is new every time).
@span(out32, 32, k32, 32, b, 64) fn hd_ftn_seen_slot(out32: u64, k32: u64, b: u64) -> u64 {
    hd_copy(b, k32, 32);
    hd_u64_32(b + 32, HD_SEEN);
    keccak256(b, 64, out32);
    return 0;
}

// check_and_mark_expiring_nonce(hash hh, valid_before vb) at block time
// now, as node/pc_lg_nonce.tl's generated tlg_nonce_do_check_and_mark_
// expiring_nonce runs it unmetered (examples/precompiles/nonce.tl, the
// reference's mod.rs): the same checks, the same slots read and written in
// the same order, each slot looked up once. 0 when marked; otherwise
// nonzero (the window, a replay, a full ring or a stored word that does
// not fit its cell), with nothing written, as the generated op's errors.
@grant(rawstate) @effect(txstate) @span(hh, 32) fn hd_ftn_mark(hh: u64, vb: u64, now: u64) -> u64 {
    let b = hd_ftb();
    let k = b + 64;
    let w = b + 128;
    // the pointer: expiring_nonce_ring_ptr, slot 3 (a u32 in its word)
    hd_u64_32(k, HD_RING_PTR);
    let ep = hd_ftn_ent(k);
    let pw = sx_ent(ep) + 40;
    if w_fits64(pw) == 0 || w_low64(pw) >= 4294967296 {
        return 7;
    }
    let ptr = w_low64(pw);
    // the window: valid_before in (now, now + MAX_EXPIRY_SECS]
    if vb <= now {
        return 3;
    }
    if gas_tempo < Fork.T11 && vb - now > 30 {
        return 3;
    }
    if vb - now > 300 {
        return 3;
    }
    // not live: expiring_nonce_seen[hash] <= now (a u64 in its word)
    hd_ftn_seen_slot(k, hh, b);
    let es = hd_ftn_ent(k);
    let sw = sx_ent(es) + 40;
    if w_fits64(sw) == 0 {
        return 7;
    }
    if w_low64(sw) > now {
        return 4;
    }
    // the ring slot at the pointer: expiring_nonce_ring[ptr]
    hd_u64_32(b, ptr);
    hd_u64_32(b + 32, HD_RING);
    keccak256(b, 64, k);
    let er = hd_ftn_ent(k);
    let old = b + 96;
    w_to_be(old, 0, sx_ent(er) + 40);
    if hd_iszero(old, 32) == 0 {
        // evict the hash it holds, which must have expired
        hd_ftn_seen_slot(k, old, b);
        let eo = hd_ftn_ent(k);
        let ow = sx_ent(eo) + 40;
        if w_fits64(ow) == 0 {
            return 7;
        }
        if w_low64(ow) > now {
            return 6;
        }
        w_zero(w);
        hd_ftn_set(eo, w);
    }
    w_from_be(w, hh, 0, 32);
    hd_ftn_set(er, w);
    w_set64(w, vb);
    hd_ftn_set(es, w);
    let cap = 3000000;
    if gas_tempo < Fork.T11 {
        cap = 300000;
    }
    let np = wadd(ptr, 1);
    if np >= cap {
        np = 0;
    }
    w_set64(w, np);
    hd_ftn_set(ep, w);
    return 0;
}

// ---- the TIP-20 transfer call ---------------------------------------------
// hd_aa's one call transfer(to, amount) into a TIP-20 token (selector
// 0xa9059cbb, 68 bytes of calldata), as ev_precompile runs it: exec/
// tempo.tl tp_precompile, node/pc.tl tempo_precompile_call and np_dispatch,
// the TIP-20 module (node/pc_lg_tip20_node.tl tlg_tip20_node_abi: the input
// cost, np_t20_pre's is_initialized, np_abi_ok, np_mut, then node/
// pc_tip20.tl np_t20_transfer: np_t20_validate, np_t20_move, the Transfer
// event) and the TIP-403 registry's token_policy_id, is_authorized_as and
// check_receive_policy (node/pc_lg_tip403_registry.tl). The same slots read
// in the same order with the same gas (np_sload: warm 100, cold 2000 more;
// np_sstore: its cost and refund; np_tload 100; LOG 375 per topic and 8 a
// data byte), the same warm marks, writes and log, and the same globals the
// generic call leaves; each slot is looked up once.
//
// The lane runs only where it is that path's plain case, decided before
// anything changes: from T12 (no fork gate of the path past it), no tracer,
// TL_PAR recorder, RPC simulation or access key; an initialized token; a
// clean recipient word that is nonzero, no TIP-20, not virtual, not the
// receive-policy guard and not the sender; not paused; the token unbound in
// the registry with legacy policy 1 (allow all: is_authorized_as reads
// nothing); no transaction key in the keychain's transient slot; no receive
// policy at the recipient; a balance that covers the amount, both balances
// nonzero before and after (no TIP-1060 credit: tp_sstore_credits returns
// at once) and no overflow; no failed soft load (tp_apend, tp_spend) that
// the generic path's second lookup of a written slot would retry; enough gas that no step can run out (no cold
// load skipped, no SSTORE stipend failure). Each slot is loaded (hd_ent)
// only where the generic call loads it too: before each load the gas spent
// so far leaves the cold surcharge and the stipend, and a check that fails
// after a load is one the generic call makes after the same loads.
// Otherwise HD_FTT_NO, with nothing done, and ev_precompile runs the call.
const HD_FTT_NO = 99;

// 512 bytes of scratch: the slot key (0..32), the registry's address
// (32..52), the recipient as 32 big-endian bytes (64..96, its address at
// 76), the amount (96..128), the two new balances (128..160, 160..192), the
// keychain's account and slot words (192..224, 224..256), the Transfer
// event's topics (256..352) and data (352..384), the recipient word
// (384..416) and a slot word's copy (416..448).
const HD_FTT_BYTES = 512;
var hd_ftt_b: u64;
var hd_ftt_k: u64;       // 1: the constants are written
var hd_ftt_rf: u64;      // hd_ftt_sg's refund
var hd_ftt_n: u64;       // calls the lane ran (stats)

@span(return, HD_FTT_BYTES) fn hd_fttb() -> u64 {
    if hd_ftt_b == 0 {
        hd_ftt_b = nd_alloc(HD_FTT_BYTES);
    }
    if hd_ftt_b == 0 { exit(99); }
    return hd_ftt_b;
}

// The constants: TIP403Registry 0x403c00.. and the Transfer topic.
@span(b, HD_FTT_BYTES) fn hd_ftt_init(b: u64) -> u64 {
    hd_zero(b, HD_FTT_BYTES);
    hd_put64be(b + 32, 0x403c000000000000);
    hd_put64be(b + 256, 0xddf252ad1be2c89b);
    hd_put64be(b + 264, 0x69c2b068fc378daa);
    hd_put64be(b + 272, 0x952ba7f163c4a116);
    hd_put64be(b + 280, 0x28f55a4df523b3ef);
    hd_ftt_k = 1;
    return 0;
}

// The entry of slot k32 of a20 as np_sload's hd_ent finds it (made and
// loaded when new to the block), not warmed: below SX_MAXS.
@grant(rawstate) @effect(txstate) @span(a20, 20, k32, 32) fn hd_ftt_ent(a20: u64, k32: u64) -> u64 {
    let e = hd_ent(a20, k32);
    if e >= SX_MAXS {
        rt_fatal(95); return 0;
    }
    return e;
}

// np_sload's gas for entry e as it stands: warm, and the cold surcharge.
fn hd_ftt_slc(e: u64) -> u64 {
    if e >= SX_MAXS {
        rt_fatal(95); return 0;
    }
    if sx_ef(e, 13) == 1 {
        return gp(GP_WARM);
    }
    return gp(GP_COLD_SLOAD);
}

// The gas np_sstore charges to write word val to entry e right after its
// SLOAD warmed it (the static part with the dynamic one), its refund into
// hd_ftt_rf: the same table.
fn hd_ftt_sg(e: u64, val: u64) -> u64 {
    if e >= SX_MAXS {
        rt_fatal(95); return 0;
    }
    let ea = sx_ent(e);
    let cur = ea + 40;
    let orig = ea + 72;
    let warm = gp(GP_WARM);
    let g = 0;
    let rf = 0;
    if w_eq(cur, val) {
        g = warm;
    } else if w_eq(orig, cur) {
        if w_is_zero(orig) {
            g = gp(GP_SSTORE_SET);
        } else {
            g = gp(GP_SSTORE_RESET);
            if w_is_zero(val) {
                rf = gp(GP_SSTORE_CLEAR_REFUND);
            }
        }
    } else {
        g = warm;
        if w_is_zero(orig) == 0 {
            if w_is_zero(cur) {
                rf = wsub(0, gp(GP_SSTORE_CLEAR_REFUND));
            } else if w_is_zero(val) {
                rf = gp(GP_SSTORE_CLEAR_REFUND);
            }
        }
        if w_eq(orig, val) {
            if w_is_zero(orig) {
                rf = wadd(rf, gp(GP_SSTORE_SET_REFUND));
            } else {
                rf = wadd(rf, wsub(gp(GP_SSTORE_RESET), warm));
            }
        }
    }
    hd_ftt_rf = rf;
    return g;
}

// ev_use of gas the lane already counted: it cannot run out.
fn hd_ftt_use(g: u64) -> u64 {
    if ev_use(g) == 0 {
        rt_fatal(97); return 0;
    }
    return 0;
}

// np_sload's charge and warm marks for entry e (np_warm: its account, then
// the slot).
fn hd_ftt_sld(e: u64) -> u64 {
    if e >= SX_MAXS {
        rt_fatal(95); return 0;
    }
    hd_ftt_use(gp(GP_WARM));
    let ai = sx_ef(e, 0);
    if ai >= SX_MAXA {
        rt_fatal(96); return 0;
    }
    sx_warm_acct(ai);
    if sx_warm_slot(e) == 1 {
        hd_ftt_use(wsub(gp(GP_COLD_SLOAD), gp(GP_WARM)));
    }
    return 0;
}

// np_sstore of word val to entry e (warm, nonzero to nonzero or zero to
// zero: no TIP-1060 credit): its gas, refund and journaled write.
@grant(rawstate) @effect(txstate) fn hd_ftt_sst(e: u64, val: u64) -> u64 {
    if e >= SX_MAXS {
        rt_fatal(95); return 0;
    }
    let g = hd_ftt_sg(e, val);
    hd_ftt_use(g);
    if hd_ftt_rf != 0 {
        sx_refund_add(hd_ftt_rf);
    }
    if w_eq(sx_ent(e) + 40, val) == 0 {
        sx_sto_write(e, val);
    }
    return 0;
}

// The call of sender si into account t with calldata d[0..n] and gas (env
// and now: hd_aa's block env and timestamp): the frame status with ev_r_*
// set as ev_precompile leaves them, or HD_FTT_NO with nothing done.
@grant(rawstate) @effect(txstate) @span(d, n) fn hd_ftt_call(t: u64, si: u64, d: u64, n: u64, gas: Gas, env: u64, now: u64) -> u64 {
    // ---- the shape and the context, from what is at hand
    if n != 68 || t >= SX_MAXA || si >= SX_MAXA {
        return HD_FTT_NO;
    }
    if gas_tempo < Fork.T12 || tr_on != 0 || px_rec != 0 || hd_rpc != 0 || hd_kc_on != 0 {
        return HD_FTT_NO;
    }
    if ev_pc_static != 0 || ev_pc_delegate != 0 || np_inited != 1 {
        return HD_FTT_NO;
    }
    if hd_get32be(d) != 0xa9059cbb {
        return HD_FTT_NO;
    }
    let tw = acct_addr(t);
    if w_ld(tw, 3) != 0 || w_ld(tw, 2) != 0x20c00000 || w_ld(tw, 1) != 0 {
        return HD_FTT_NO;                    // not a TIP-20 (np_is_tip20)
    }
    if acct_code_len(t) == 0 && tp_cmiss[t] != 1 {
        return HD_FTT_NO;                    // uninitialized: reverts
    }
    if tp_apend[t] != 0 {
        return HD_FTT_NO;                    // a failed soft load the generic lookups retry
    }
    let b = hd_fttb();
    if hd_ftt_k == 0 {
        hd_ftt_init(b);
    }
    let rw = b + 384;
    w_from_be(rw, d, 4, 32);
    let r2 = w_ld(rw, 2);
    let r1 = w_ld(rw, 1);
    let r0 = w_ld(rw, 0);
    if w_ld(rw, 3) != 0 || (r2 >> 32) != 0 {
        return HD_FTT_NO;                    // a dirty address word: np_abi_ok refuses it
    }
    if r2 == 0 && r1 == 0 && r0 == 0 {
        return HD_FTT_NO;                    // InvalidRecipient
    }
    if r2 == 0x20c00000 && r1 == 0 {
        return HD_FTT_NO;                    // a TIP-20: InvalidRecipient
    }
    if r1 == 0xfdfdfdfdfdfdfdfd && (r0 >> 48) == 0xfdfd {
        return HD_FTT_NO;                    // virtual (TIP-1022): resolves through the address registry
    }
    if r2 == 0xb10c0000 && r1 == 0 && r0 == 0 {
        return HD_FTT_NO;                    // the receive-policy guard: AddressReserved
    }
    if w_eq(rw, acct_addr(si)) {
        return HD_FTT_NO;                    // to itself
    }
    let pe = tp_env_rec();
    let pnow = now;
    if tp_env_ext == 0 {
        pnow = span_ld64(tp_envg(), TPE_WORDS, TPE_TIMESTAMP / 8);
    } else if pe != env {
        return HD_FTT_NO;
    }
    let aw = b + 64;
    w_to_be(aw, 0, rw);
    let to20 = b + 76;
    let amt = b + 96;
    w_from_be(amt, d, 36, 32);
    let a20 = tp_addr20(tw, 0);
    let c20 = tp_addr20(acct_addr(si), 1);
    let r403 = b + 32;
    let k = b;
    let sw = b + 416;
    let g0: u64 = gas;
    let warm = gp(GP_WARM);
    let marg = wadd(gp(GP_COLD_SLOAD), wadd(gp(GP_SSTORE_STIPEND), 1));
    // ---- the slots, loaded in the generic order, the gas counted as it goes
    // the input (T11+: 30 a word, 3 words) and is_initialized's account read
    let u = wadd(90, warm);
    if sx_warm[t] == 0 {
        u = wadd(u, wsub(gp(GP_COLD_ACCOUNT), warm));
    }
    // paused (slot 12)
    if g0 < wadd(u, marg) {
        return HD_FTT_NO;
    }
    hd_u64_32(k, 12);
    let ep = hd_ftt_ent(a20, k);
    u = wadd(u, hd_ftt_slc(ep));
    if w_is_zero(sx_ent(ep) + 40) == 0 {
        return HD_FTT_NO;                    // Paused
    }
    // token_policy_id: the registry's binding token_transfer_policies[token]
    // (slot 4: policy_id u64 at bytes 24..32, is_set at byte 23)
    if g0 < wadd(u, marg) {
        return HD_FTT_NO;
    }
    hd_map(k, a20, 20, 4);
    let eb = hd_ftt_ent(r403, k);
    u = wadd(u, hd_ftt_slc(eb));
    w_copy(sw, sx_ent(eb) + 40);
    if (w_ld(sw, 1) & 255) != 0 {
        return HD_FTT_NO;                    // bound
    }
    // then the token's legacy transfer_policy_id (slot 7, bytes 4..12)
    if g0 < wadd(u, marg) {
        return HD_FTT_NO;
    }
    hd_u64_32(k, 7);
    let el = hd_ftt_ent(a20, k);
    u = wadd(u, hd_ftt_slc(el));
    w_copy(sw, sx_ent(el) + 40);
    if (w_ld(sw, 3) & 0xffffffff) != 0 || (w_ld(sw, 2) >> 32) != 1 {
        return HD_FTT_NO;                    // not policy 1 (allow all)
    }
    // authorize_transfer: TLOAD of the keychain's transaction key (slot 4)
    u = wadd(u, warm);
    let kaw = b + 192;
    let kkw = b + 224;
    w_from_be(kaw, hd_akc(), 0, 20);
    w_set64(kkw, 4);
    let ka = sx_lookup(kaw);
    if ka != 0 {
        if ka > SX_MAXA {
            rt_fatal(96); return HD_FTT_NO;
        }
        let te = sx_tfind(ka - 1, kkw, 0);
        if te != 0 {
            if te > SX_MAXT {
                rt_fatal(95); return HD_FTT_NO;
            }
            if w_is_zero(sx_tent(te - 1) + 40) == 0 {
                return HD_FTT_NO;            // an access key spends from its limit
            }
        }
    }
    // check_receive_policy: receive_policies[to] (slot 3, has at byte 31)
    if g0 < wadd(u, marg) {
        return HD_FTT_NO;
    }
    hd_map(k, to20, 20, 3);
    let er = hd_ftt_ent(r403, k);
    u = wadd(u, hd_ftt_slc(er));
    w_copy(sw, sx_ent(er) + 40);
    if (w_ld(sw, 0) & 255) != 0 {
        return HD_FTT_NO;                    // a receive policy
    }
    // _transfer: balances[from] (slot 9), checked and written
    if g0 < wadd(u, marg) {
        return HD_FTT_NO;
    }
    hd_map(k, c20, 20, 9);
    let ef = hd_ftt_ent(a20, k);
    u = wadd(u, hd_ftt_slc(ef));
    if tp_spend[ef] != 0 {
        return HD_FTT_NO;                    // a failed soft load np_sstore's lookup retries
    }
    let fb = sx_ent(ef) + 40;
    if w_lt(fb, amt) {
        return HD_FTT_NO;                    // InsufficientBalance
    }
    let nf = b + 128;
    w_sub(nf, fb, amt);
    if w_is_zero(fb) != w_is_zero(nf) {
        return HD_FTT_NO;                    // x -> 0: a TIP-1060 credit
    }
    u = wadd(u, hd_ftt_sg(ef, nf));
    // then balances[to]
    if g0 < wadd(u, marg) {
        return HD_FTT_NO;
    }
    hd_map(k, to20, 20, 9);
    let et = hd_ftt_ent(a20, k);
    u = wadd(u, hd_ftt_slc(et));
    if tp_spend[et] != 0 {
        return HD_FTT_NO;
    }
    let tb = sx_ent(et) + 40;
    let nt = b + 160;
    if w_add_c(nt, tb, amt) != 0 {
        return HD_FTT_NO;                    // Panic(0x11)
    }
    if w_is_zero(tb) != w_is_zero(nt) {
        return HD_FTT_NO;                    // 0 -> x: a TIP-1060 credit
    }
    u = wadd(u, hd_ftt_sg(et, nt));
    // Transfer(from, to, amount): 3 topics, 32 data bytes
    u = wadd(u, 1756);
    if g0 < wadd(u, wadd(gp(GP_SSTORE_STIPEND), 1)) {
        return HD_FTT_NO;
    }
    // ---- the call: tempo_precompile_call's globals, then each step
    np_env = pe;
    np_now = pnow;
    np_ncalls = wadd(np_ncalls, 1);
    np_nomint = 0;
    np_abi_bad = 0;
    np_t20_a = a20;
    np_t20_c = c20;
    np_t20_ops[0] = wadd(np_t20_ops[0], 1);
    let saved = cf_gas;
    cf_gas = g0;
    hd_ftt_use(90);
    hd_ftt_use(warm);
    if sx_warm_acct(t) == 1 {
        hd_ftt_use(wsub(gp(GP_COLD_ACCOUNT), warm));
    }
    hd_ftt_sld(ep);
    hd_ftt_sld(eb);
    hd_ftt_sld(el);
    hd_ftt_use(warm);
    let kt = sx_tfind(sx_slot(kaw), kkw, 1);
    if kt == 0 || kt > SX_MAXT {
        rt_fatal(95); return HD_FTT_NO;
    }
    hd_ftt_sld(er);
    hd_ftt_sld(ef);
    hd_ftt_sst(ef, nf);
    hd_ftt_sld(et);
    hd_ftt_sst(et, nt);
    hd_ftt_use(1756);
    let tp = b + 256;
    hd_zero(tp + 32, 64);
    hd_copy(tp + 44, c20, 20);
    hd_copy(tp + 76, to20, 20);
    w_to_be(b + 352, 0, amt);
    hd_lg_add(a20, 3, tp, b + 352, 32);
    np_flag = 0;
    np_rv = 0;
    gd_pend = 0;
    let o = np_o();
    hd_u64_32(o, 1);
    np_out_len = 32;
    let left = cf_gas;
    cf_gas = saved;
    ev_r_gas = left;
    ev_r_len = 32;
    let ro = ev_alloc_nz(32);
    hd_u64_32(ro, 1);
    ev_r_out = ro;
    hd_ftt_n = wadd(hd_ftt_n, 1);
    return EV_OK;
}
