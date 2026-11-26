// node pc.tl: Tempo precompiles at the node level (lane node2, child "pc").
// Defines tempo_precompile_call / tempo_account_call (node/iface.tl seam,
// called by tl-exec's tempo.tl tp_precompile for a CALL into a Tempo
// precompile address). Reference: tempoxyz/tempo 123d4f7
// crates/precompiles: lib.rs (dispatch, input_cost), storage/evm.rs
// (EvmPrecompileStorageProvider: metered sload/sstore/tload/emit_event,
// with_account_info), tip20/, tip403_registry/, account_keychain/,
// address_registry/, signature_verifier/.
//
// Gas: the call's gas runs through tl-exec's own counter (cf_gas is swapped
// for the call), so ev_use and tp_sstore_credits meter exactly as the
// opcode path does:
//   SLOAD   100 (WarmStorageReadCost, T4+ precharged) + 2000 when cold
//   SSTORE  the opcode's cost (cold 2100, SSTORE_SET/RESET/warm per gas.tl's
//           fork table) + TIP-1060 credits (T7+); EIP-2200 stipend sentry
//           (T12+); refunds recorded from T4 (sx_refund_add, journaled)
//   TLOAD   100
//   LOG     375 + 375 * topics + 8 * data bytes
//   account info (is_initialized) 100 + 2500 when cold
//   input   ceil(len / 32) * (6 before T11, 30 from T11)
// Storage is state.tl's (sx_*): reads see the block's writes, writes are
// journaled, so a revert or halt of the call (EV_REVERT / EV_ERR in
// tp_precompile) undoes them, and logs go through the journaled log list
// (hd_lg_add, the same record as logs.tl's lg_add).
//
// Status of every np_* step: NP_OK, NP_REV (revert, np_out holds the
// revert data), NP_OOG (out of gas: exceptional halt, all gas consumed),
// NP_UNS (a path not modelled yet: the seam answers IF_UNAVAILABLE so the
// block counts as unavailable instead of wrong).
//
// Call context (tl-exec tempo.tl tp_pc_is_static / tp_pc_is_delegate, set
// by its CALL path): a DELEGATECALL / CALLCODE into a precompile reverts
// with DelegateCallNotAllowed() before any gas (lib.rs execute); inside a
// static context every mutating entry point rejects once its arguments
// decoded (dispatch.rs mutate: revert StaticCallNotAllowed() before T12,
// exceptional halt from T12; np_mut), and a storage write that gets past
// that halts (storage/evm.rs ensure_not_static in sstore and tstore).

const NP_OK = 0;
const NP_REV = 1;
const NP_OOG = 2;
const NP_UNS = 3;
const NP_NOTPC = 4;

const NP_DEBUG = 0;       // 1: print "PCG <addr> <selector> <gas used> <status>" per call

// Return or revert data: mmap reserves it and pages fill in as written, so the
// cap only bounds outputs no block gas limit could pay for (getAllowedCalls
// reads one storage slot per word it returns).
const NP_OUTCAP = 16777216;

const E_STATIC_CALL = 0xbeaba5b7;     // StaticCallNotAllowed()
const E_DELEGATE_CALL = 0x0d89438e;   // DelegateCallNotAllowed()

var np_inited: u64;
@range(140737488355328) var np_w: u64;            // scratch words np_w + 32k, k < 64
var np_b: u64;            // 4096 scratch bytes (np_pb: 0..2047, np_tb: 2048..)
var np_out: u64;          // return / revert data
var np_out_len: u64;

@trusted("np_out, np_init: mmap(NP_OUTCAP), never reassigned; halts (rt_fatal) while np_out is 0, before the init") @span(return, NP_OUTCAP) fn np_o() -> u64 {
    if np_out == 0 {
        rt_fatal(98);                   // used before np_init: halt, never a read near address 0
    }
    return np_out;
}

var np_env: u64;
var np_now: u64;          // the block timestamp of the call (np_env's BE_TIMESTAMP)          // BE_* block env of the call
var np_flag: u64;         // boolean results of the np_* checks
var np_pid: u64;          // transfer policy id result
var np_nuns: u64;         // calls answered IF_UNAVAILABLE
var np_nomint: u64;       // 1: TIP-1060 x->0 clears mint no credit (set_tip1060_storage_credit_minting(false))
var np_uns_why: u64;      // reason code of the last NP_UNS
var np_ncalls: u64;
var np_a_403: u64;        // 20-byte constants
var np_a_kc: u64;        // bufaddr(np_akc): checked code names np_akc itself
var np_akc: [u8; 32];     // AccountKeychain 0xaaaaaaaa.. (20 bytes, 12 zero)
var np_a_zv: u64;
var np_a_guard: u64;
var np_a_fdc0: u64;
var np_a_cred: u64;
var np_a_cc: u64;         // CurrentCommittee 0xc077e000..
var np_a_vc: u64;         // ValidatorConfig 0xcccccccc..00
var np_a_dex: u64;        // StablecoinDEX 0xdec0..00
var np_t_transfer: u64;   // event topics (32 bytes each)
var np_t_approval: u64;
var np_t_mint: u64;
var np_t_burn: u64;
var np_t_memo: u64;
var np_t_spend: u64;
var np_r_issuer: u64;     // ISSUER_ROLE
var np_ev: u64;           // event topics buffer (4 * 32)
var np_evd: u64;          // event data buffer (256)
var np_k: u64;            // 32-byte key scratch
var np_v: u64;            // 32-byte value scratch

@once @total fn np_init() -> u64 {
    if np_inited == 1 {
        return 0;
    }
    np_inited = 1;
    hd_init();
    np_w = nd_alloc(32 * 64);
    np_b = nd_alloc(4096);
    np_out = nd_mmap(NP_OUTCAP);
    np_a_403 = np_c20(0x403c0000);
    hd_copy(bufaddr(np_akc), np_c20(0xaaaaaaaa), 32);
    np_a_kc = bufaddr(np_akc);
    np_a_zv = np_c20(0x5a560000);
    np_a_guard = np_c20(0xb10c0000);
    np_a_fdc0 = np_c20(0xfdc00000);
    np_a_cred = np_c20(0x10600000);
    np_a_cc = np_c20(0xc077e000);
    np_a_vc = np_c20(0xcccccccc);
    np_a_dex = np_c20(0xdec00000);
    np_zf_a();
    np_t_transfer = np_c32(0xddf252ad1be2c89b, 0x69c2b068fc378daa, 0x952ba7f163c4a116, 0x28f55a4df523b3ef);
    np_t_approval = np_c32(0x8c5be1e5ebec7d5b, 0xd14f71427d1e84f3, 0xdd0314c0f7b2291e, 0x5b200ac8c7c3b925);
    np_t_mint = np_c32(0x0f6798a560793a54, 0xc3bcfe86a93cde1e, 0x73087d944c0ea205, 0x44137d4121396885);
    np_t_burn = np_c32(0xcc16f5dbb4873280, 0x815c1ee09dbd0673, 0x6cffcc184412cf7a, 0x71a0fdb75d397ca5);
    np_t_memo = np_c32(0x57bc7354aa85aed3, 0x39e000bccffabbc5, 0x29466af35f0772c8, 0xf8ee1145927de7f0);
    np_t_spend = np_c32(0xe0815e3aaadddf4d, 0xd75bde97fc060f0c, 0x38afe18e87a169be, 0x86a3f5c28247f192);
    np_r_issuer = np_c32(0x114e74f6ea3bd819, 0x998f78687bfcb11b, 0x140da08e9b7d222f, 0xa9c1f1ba1f2aa122);
    np_ev = nd_alloc(160);
    np_evd = nd_alloc(256);
    np_k = nd_alloc(32);
    np_v = nd_alloc(32);
    return 0;
}

// 20-byte address whose first 4 bytes are hi32, the rest zero (32 allocated).
@trusted("arena_alloc(32) maps 32 fresh bytes (it halts when full); stores at offsets 0..3") @span(return, 32) fn np_c20(hi32: u64) -> u64 {
    let a = arena_alloc(32);
    hd_zero(a, 32);
    store8(a, (hi32 >> 24) & 255);
    store8(a + 1, (hi32 >> 16) & 255);
    store8(a + 2, (hi32 >> 8) & 255);
    store8(a + 3, hi32 & 255);
    return a;
}

@trusted("arena_alloc(32) maps 32 fresh bytes (it halts when full); four 8-byte stores at offsets 0..24") @span(return, 32) fn np_c32(a: u64, b: u64, c: u64, d: u64) -> u64 {
    let p = arena_alloc(32);
    hd_put64be(p, a);
    hd_put64be(p + 8, b);
    hd_put64be(p + 16, c);
    hd_put64be(p + 24, d);
    return p;
}

@trusted("scratch word k of np_w, arena_alloc(32 * 64) at np_init") @span(return, 32) @pre(k < 64) fn np_tw(k: u64) -> u64 {
    return np_w + 32 * k;
}

// A TIP-20's address (pointer to its 20 bytes): only an address
// np_is_tip20 was proved of (tl0c/units.tl "sealed NAME = p(x);") is one,
// so the TIP-20 storage entry points (np_tip20, np_t20_*, tok: Tip20Addr)
// never run on another precompile's or account's storage: as the
// reference's TIP20Token::from_address, which fails InvalidToken first.
sealed Tip20Addr = np_is_tip20(a20);
@total @span(a20, 12) fn np_is_tip20(a20: u64) -> u64 {
    return load8(a20) == 0x20 && load8(a20 + 1) == 0xc0 && hd_iszero(a20 + 2, 10);
}

// ---- metered storage context (storage/evm.rs) ------------------------------

@total fn np_use(g: u64) -> u64 {
    if ev_use(g) == 0 {
        return NP_OOG;
    }
    return NP_OK;
}

// T4+ (storage/evm.rs skip_cold_load): once the static part is paid, a
// slot that is not warm while the frame has less gas than the cold
// surcharge is not loaded at all and the access runs out of gas; its
// account is still warmed. 1 when that happens to a20 / k32.
// The charged accessors' raw lookups (docs/PROPERTIES.md, @after): every
// call of these comes after an ev_use (a gas charge) on every path of its
// caller (132 otherwise), and the accessors that use them (np_sload,
// np_tload, np_tstore, np_credit_read) hold no rawstate grant, so a read
// before its charge, or one around these wrappers, does not compile.
// np_sstore reads first and charges the dynamic cost after (the reference
// prices SSTORE from the slot's values), so it keeps the grant.
@grant(rawstate) @total @after(ev_use) @span(a20, 20, k32, 32) fn np_ent_c(a20: u64, k32: u64) -> u64 {
    return hd_ent(a20, k32);
}

@grant(rawstate) @total @after(ev_use) fn np_find_c(t: u64, ai: u64, kw: u64) -> u64 {
    return sx_sfind(t, ai, kw, 1);
}

@grant(rawstate) @total @after(ev_use) fn np_cold_skip(a20: u64, k32: u64) -> u64 {
    if gas_tempo < Fork.T4 || cf_gas >= wsub(gp(GP_COLD_SLOAD), gp(GP_WARM)) {
        return 0;
    }
    let aw = np_tw(60);
    w_from_be(aw, a20, 0, 20);
    let ai = sx_slot(aw);
    let kw = np_tw(61);
    w_from_be(kw, k32, 0, 32);
    let e = sx_sfind(0, ai, kw, 0);
    if e != 0 {
        if e > SX_MAXS {
            rt_fatal(95); return 0;
        }
        if sx_ef(e - 1, 13) == 1 {
            return 0;
        }
    }
    sx_warm_acct(ai);
    return 1;
}

// Memos of read-only entries (gen0's node memo OP): the op's result, kept
// with what it read, answers its next call while each slot it read still
// holds the value it read then. A memo, NP_MZ_BYTES at m: 0 set, 8 the
// state generation (sx_generation: entry indexes keep their slot until
// sx_reset), 16 the fork, 24 the reads' count n, 32 the key (the op's
// arguments, at most 128 bytes), 160 the returned ghost's word, 192 + 64 i
// read i's account (20 bytes), slot (32) and entry (8), 448 + 32 i the
// value it read, 576 scratch. While np_mr, np_sload_at notes each read in
// np_mb (np_mn counts past NP_MZ_N: no memo then).
const NP_MZ_N = 4;
const NP_MZ_BYTES = 608;
var np_mr: u64;
var np_mn: u64;
var np_mb: [u8; 256];
var np_mz_err: u64;        // a hit's status: the replayed reads' gas

// SLOAD of a20 at k32 into out32 (sload_inner).
@total @span(a20, 20, k32, 32) fn np_sload(a20: u64, k32: u64, out32: u64) -> u64 {
    return np_sload_at(a20, k32, SX_MAXS, out32);
}

// np_sload of k32's entry e0 when a memo found it (np_memo_hit), SX_MAXS
// when it is looked up here; while np_mr, the read is noted (np_mnote).
@total @span(a20, 20, k32, 32) fn np_sload_at(a20: u64, k32: u64, e0: u64, out32: u64) -> u64 {
    if ev_use(gp(GP_WARM)) == 0 {
        return NP_OOG;
    }
    if np_cold_skip(a20, k32) == 1 {
        return NP_OOG;
    }
    let e = e0;
    if e >= SX_MAXS {
        e = np_ent_c(a20, k32);
    }
    if np_mr != 0 {
        np_mnote(a20, k32, e);
    }
    if e >= SX_MAXS {
        rt_fatal(95); return NP_OOG;
    }
    let cold = np_warm(a20, e);
    if NP_DEBUG == 2 {
        put(32); put(83); put(32); hd_phex(a20, 4); put(32); hd_phex(k32, 32); put(32); put_num(cold); put(10);
    }
    if cold {
        if ev_use(wsub(gp(GP_COLD_SLOAD), gp(GP_WARM))) == 0 {
            return NP_OOG;
        }
    }
    w_to_be(out32, 0, sx_ent(e) + 40);
    return NP_OK;
}


@span(a20, 20, k32, 32) fn np_mnote(a20: u64, k32: u64, e: u64) -> u64 {
    let n = np_mn;
    if n < NP_MZ_N {
        let b = bufaddr(np_mb) + 64 * n;
        hd_copy(b, a20, 20);
        hd_copy(b + 20, k32, 32);
        store64(b + 56, e);
    }
    np_mn = wadd(n, 1);
    return 0;
}

// A memoized entry's start: 1 when an outer one already notes the reads
// (the inner then keeps no memo of its own).
fn np_memo_begin() -> u64 {
    let o = np_mr;
    if o == 0 {
        np_mr = 1;
        np_mn = 0;
    }
    return o;
}

fn np_memo_end(o: u64) -> u64 {
    np_mr = o;
    return 0;
}

// Keep the reads just noted, the key and the result res32 in memo m.
@grant(rawstate) @span(m, NP_MZ_BYTES, key, klen, res32, 32) fn np_memo_fill(m: u64, key: u64, klen: u64, res32: u64) -> u64 {
    store64(m, 0);
    let n = np_mn;
    if n > NP_MZ_N || klen > 128 {
        return 0;
    }
    let i = 0;
    while i < n fuel NP_MZ_N {
        let b = bufaddr(np_mb) + 64 * i;
        let e = load64(b + 56);
        if e >= SX_MAXS {
            return 0;
        }
        hd_copy(m + 192 + 64 * i, b, 64);
        hd_copy(m + 448 + 32 * i, sx_ent(e) + 40, 32);
        i = i + 1;
    }
    hd_copy(m + 32, key, klen);
    hd_copy(m + 160, res32, 32);
    store64(m + 8, sx_generation());
    store64(m + 16, gas_tempo);
    store64(m + 24, n);
    store64(m, 1);
    return 0;
}

// 1 when memo m answers the call with key: each read's slot hooks run as a
// lookup's would (a soft-failed load retried), every slot still holds the
// value read, then the reads are charged again in order (np_sload_at: gas,
// warmth, noted for an outer memo), their status in np_mz_err and the
// result in out32. 0: the call runs.
@grant(rawstate) @span(m, NP_MZ_BYTES, key, klen, out32, 32) fn np_memo_hit(m: u64, key: u64, klen: u64, out32: u64) -> u64 {
    if load64(m) == 0 || load64(m + 8) != sx_generation() || load64(m + 16) != gas_tempo {
        return 0;
    }
    if klen > 128 || hd_eq(m + 32, key, klen) == 0 {
        return 0;
    }
    let n = load64(m + 24);
    if n > NP_MZ_N {
        return 0;
    }
    let i = 0;
    while i < n fuel NP_MZ_N {
        let e = load64(m + 248 + 64 * i);
        if e >= SX_MAXS {
            return 0;
        }
        let ai = sx_ef(e, 0);
        if ai >= SX_MAXA {
            return 0;
        }
        tp_hit_acct(ai);
        sx_h_hit_slot(e);
        if hd_eq(sx_ent(e) + 40, m + 448 + 32 * i, 32) == 0 {
            store64(m, 0);
            return 0;
        }
        i = i + 1;
    }
    let r = NP_OK;
    i = 0;
    while i < n && r == NP_OK fuel NP_MZ_N {
        let b = m + 192 + 64 * i;
        r = np_sload_at(b, b + 20, load64(b + 56), m + 576);
        i = i + 1;
    }
    np_mz_err = r;
    hd_copy(out32, m + 160, 32);
    return 1;
}

// SSTORE of v32 to a20 at k32 (sstore_inner): the opcode's gas, TIP-1060
// credits, T4+ refund.
@grant(rawstate) @total @span(a20, 20, k32, 32, v32, 32) fn np_sstore(a20: u64, k32: Slot, v32: u64) -> u64 {
    if tp_pc_is_static() == 1 {
        return NP_OOG;                       // ensure_not_static: halt
    }
    if gas_tempo >= Fork.T12 && cf_gas <= gp(GP_SSTORE_STIPEND) {
        return NP_OOG;
    }
    if gas_tempo >= Fork.T4 {
        // the static part first; a cold load the rest cannot pay is skipped
        if ev_use(gp(GP_WARM)) == 0 {
            return NP_OOG;
        }
        let skip = np_cold_skip(a20, k32);
        cf_gas = wadd(cf_gas, gp(GP_WARM));  // charged again below with the dynamic part
        if skip == 1 {
            cf_gas = wsub(cf_gas, gp(GP_WARM));
            return NP_OOG;
        }
    }
    let e = hd_ent(a20, k32);
    if e >= SX_MAXS {
        rt_fatal(95); return NP_OOG;
    }
    let ea = sx_ent(e);
    let cur = ea + 40;
    let orig = ea + 72;
    let val = np_tw(63);
    w_from_be(val, v32, 0, 32);
    let g = 0;
    let cold = np_warm(a20, e);
    if NP_DEBUG == 2 {
        put(32); put(87); put(32); hd_phex(a20, 4); put(32); hd_phex(k32, 32); put(32); put_num(cold); put(10);
    }
    if cold {
        g = gp(GP_COLD_SLOAD);
    }
    let warm = gp(GP_WARM);
    let rf = 0;
    if w_eq(cur, val) {
        g = wadd(g, warm);
    } else if w_eq(orig, cur) {
        if w_is_zero(orig) {
            g = wadd(g, gp(GP_SSTORE_SET));
        } else {
            g = wadd(g, gp(GP_SSTORE_RESET));
            if w_is_zero(val) {
                rf = gp(GP_SSTORE_CLEAR_REFUND);
            }
        }
    } else {
        g = wadd(g, warm);
        if w_is_zero(orig) == 0 {
            if w_is_zero(cur) {
                rf = neg(gp(GP_SSTORE_CLEAR_REFUND));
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
    // SstoreStatic (warm) is deducted on its own before the dynamic part,
    // so an out-of-gas dynamic charge has spent it. Before T4 the journal
    // write comes first (sstore_journal, then the charges), so a slot whose
    // charge runs out of gas is written anyway. Both show only where the
    // OOG is swallowed with no checkpoint revert: the DEX's pre-T1A flip.
    if ev_use(warm) == 0 || ev_use(wsub(g, warm)) == 0 {
        if gas_tempo < Fork.T4 && w_eq(cur, val) == 0 {
            sx_sto_write(e, val);
        }
        return NP_OOG;
    }
    if gas_tempo >= Fork.T7 {
        let aw = np_tw(62);
        w_from_be(aw, a20, 0, 20);
        if w_is_zero(cur) == 0 && w_is_zero(val) && (np_nomint == 1 || np_noncred(a20, k32) == 1) {
            if np_credit_read(aw) == 0 {
                return NP_OOG;
            }
        } else if tp_sstore_credits(sx_slot(aw), cur, val) == 0 {
            return NP_OOG;
        }
    }
    if rf != 0 && gas_tempo >= Fork.T4 {
        sx_refund_add(rf);
    }
    if w_eq(cur, val) == 0 {
        sx_sto_write(e, val);
    }
    return NP_OK;
}

// NonCreditableSlots (T7, set by collect_fee when it collected a fee): the
// fee payer's balance slot in the fee token and, for a fee-paying access
// key that enforces limits, its remaining-limit slot in the keychain. An
// x -> 0 clear of either mints no credit.
var np_nc_on: u64;
var np_nc_haskey: u64;
var np_nc_tok: u64;      // 20 bytes
var np_nc_kc: u64;       // 20 bytes: the keychain address
var np_nc_s1: u64;       // 32 bytes
var np_nc_s2: u64;       // 32 bytes

@once @total fn np_noncred_init() -> u64 {
    if np_nc_tok == 0 {
        np_nc_tok = nd_alloc(20);
        np_nc_kc = nd_alloc(20);
        np_nc_s1 = nd_alloc(32);
        np_nc_s2 = nd_alloc(32);
    }
    return 0;
}

@total fn np_noncred_clear() -> u64 {
    np_nc_on = 0;
    np_nc_haskey = 0;
    return 0;
}

// initialize(fee_payer, fee_token, keychain_fee_key): s1 the payer's balance
// slot, s2 (when haskey) the key's remaining-limit slot.
@total @span(tok20, 20, kc20, 20, s1, 32, s2, 32) fn np_noncred_set(tok20: u64, kc20: u64, s1: u64, haskey: u64, s2: u64) -> u64 {
    np_noncred_init();
    if np_nc_tok == 0 || np_nc_kc == 0 || np_nc_s1 == 0 || np_nc_s2 == 0 { exit(99); }   // np_noncred_init allocates all four
    np_nc_on = 1;
    hd_copy(np_nc_tok, tok20, 20);
    hd_copy(np_nc_kc, kc20, 20);
    hd_copy(np_nc_s1, s1, 32);
    np_nc_haskey = haskey;
    if haskey {
        hd_copy(np_nc_s2, s2, 32);
    }
    return 0;
}

@total fn np_noncred(a20: u64, k32: u64) -> u64 {
    if np_nc_on == 0 || np_nc_tok == 0 || hd_iszero(np_nc_tok, 20) {   // np_nc_on: np_noncred_set allocated it
        return 0;
    }
    if hd_eq(a20, np_nc_tok, 20) && hd_eq(k32, np_nc_s1, 32) {
        return 1;
    }
    if np_nc_haskey && hd_eq(a20, np_nc_kc, 20) && hd_eq(k32, np_nc_s2, 32) {
        return 1;
    }
    return 0;
}

// sstore_storage_credits for an x -> 0 clear with minting off: the credit
// balance of owner word aw is read (warm read, cold surcharge) and left as
// is. 0 when out of gas.
@total fn np_credit_read(aw: u64) -> u64 {
    if w_eq(aw, tp_cred) {
        return 1;
    }
    if ev_use(gp(GP_WARM)) == 0 {
        return 0;
    }
    let e1 = np_find_c(0, sx_slot(tp_cred), aw);
    if e1 == 0 {
        rt_fatal(95); return 0;
    }
    if e1 > SX_MAXS {
        rt_fatal(95); return 0;
    }
    let e = e1 - 1;
    if sx_warm_slot(e) {
        if ev_use(wsub(gp(GP_COLD_SLOAD), gp(GP_WARM))) == 0 {
            return 0;
        }
    }
    return 1;
}

// Warms the account of a20 (free: storage access loads it) and slot e;
// 1 when the slot was cold.
@total fn np_warm(a20: u64, e: u64) -> u64 {
    // e is hd_ent's entry for a20, which holds a20's account index
    if e >= SX_MAXS {
        rt_fatal(95); return 0;
    }
    let ai = sx_ef(e, 0);
    if ai >= SX_MAXA {
        rt_fatal(96); return 0;
    }
    sx_warm_acct(ai);
    return sx_warm_slot(e);
}

// TLOAD of a20 at k32 into out32.
@total fn np_tload(a20: u64, k32: u64, out32: u64) -> u64 {
    if ev_use(gp(GP_WARM)) == 0 {
        return NP_OOG;
    }
    let aw = np_tw(62);
    w_from_be(aw, a20, 0, 20);
    let kw = np_tw(61);
    w_from_be(kw, k32, 0, 32);
    let t1 = np_find_c(1, sx_slot(aw), kw);
    if t1 == 0 {
        rt_fatal(95); return NP_OOG;
    }
    if t1 > SX_MAXT {
        rt_fatal(95); return NP_OOG;
    }
    let te = t1 - 1;
    w_to_be(out32, 0, sx_tent(te) + 40);
    return NP_OK;
}

// TSTORE of v32 to a20 at k32 (100).
@total fn np_tstore(a20: u64, k32: u64, v32: u64) -> u64 {
    if tp_pc_is_static() == 1 {
        return NP_OOG;                       // ensure_not_static: halt
    }
    if ev_use(gp(GP_WARM)) == 0 {
        return NP_OOG;
    }
    let aw = np_tw(62);
    w_from_be(aw, a20, 0, 20);
    let kw = np_tw(61);
    w_from_be(kw, k32, 0, 32);
    let t1 = np_find_c(1, sx_slot(aw), kw);
    if t1 == 0 {
        rt_fatal(95); return NP_OOG;
    }
    if t1 > SX_MAXT {
        rt_fatal(95); return NP_OOG;
    }
    let te = t1 - 1;
    let vw = np_tw(60);
    w_from_be(vw, v32, 0, 32);
    sx_t_write(te, vw);
    return NP_OK;
}

// emit_event: LOG gas, then the journaled log record.
fn np_emit(a20: u64, ntop: u64, topics: u64, data: u64, n: u64) -> u64 {
    if ev_use(375 + 375 * ntop + 8 * n) == 0 {
        return NP_OOG;
    }
    hd_lg_add(a20, ntop, topics, data, n);
    return NP_OK;
}

// Before T4 a struct store loads each packed slot group first
// (precompiles-macros storable.rs gen_store_impl; T4 starts the group from
// zero): one more SLOAD of the group's slot k32 right before its SSTORE
// (TIP-20 UserRewardInfo, FeeAMM Pool, TIP-403 PolicyData).
var np_glb: [u8; 32];     // the group load's value (read, then dropped)

// A struct's first word has a Packed key: np_sstore takes a Slot, which a
// Packed key cannot be (tl0c units, 112), so a hand-written struct store
// goes through np_group_store and cannot skip the pre-T4 group load (its
// SLOAD, charged gas: #49 skipped it for the keychain's spending limit).
unit Slot;
unit Packed;

@total @span(a20, 20, k32, 32) fn np_group_load(a20: u64, k32: Packed) -> u64 {
    if gas_tempo >= Fork.T4 {
        return NP_OK;
    }
    let k: u64 = k32;
    return np_sload(a20, k, bufaddr(np_glb));
}

// Store v32 at a struct's first word k32: the pre-T4 group load, then SSTORE.
@total @span(a20, 20, k32, 32, v32, 32) fn np_group_store(a20: u64, k32: Packed, v32: u64) -> u64 {
    let r = np_group_load(a20, k32);
    if r != NP_OK {
        return r;
    }
    let k: u64 = k32;
    return np_sstore(a20, k, v32);
}

// with_account_info: sets np_flag = 1 when a20 has code (non-empty code hash;
// code a lazy witness left out, tp_cmiss, has a non-empty hash).
@total fn np_acct_code(a20: u64) -> u64 {
    if ev_use(gp(GP_WARM)) == 0 {
        return NP_OOG;
    }
    let aw = np_tw(62);
    w_from_be(aw, a20, 0, 20);
    let i = sx_slot(aw);
    if sx_warm_acct(i) {
        if ev_use(wsub(gp(GP_COLD_ACCOUNT), gp(GP_WARM))) == 0 {
            return NP_OOG;
        }
    }
    np_flag = 0;
    if acct_code_len(i) > 0 || tp_cmiss[i] == 1 {
        np_flag = 1;
    }
    return NP_OK;
}

// is_retired_root(a) into np_flag (storage/thread_local.rs, TIP-1113): from
// T14, with_loaded_account's gas (np_acct_code's), then a nonzero
// configuration commitment in the account extension (exec's tp_reg, set
// through tempo_set_registered). Before T14: false, no read, no gas.
@total fn np_retired_root(a20: u64) -> u64 {
    np_flag = 0;
    if gas_tempo < Fork.T14 {
        return NP_OK;
    }
    let r = np_acct_code(a20);
    if r != NP_OK {
        return r;
    }
    let aw = np_tw(62);
    w_from_be(aw, a20, 0, 20);
    np_flag = tp_root_key_retired(sx_slot(aw));
    return NP_OK;
}

// Calldata decoding gas (lib.rs input_cost).
@total fn np_input_cost(n: u64) -> u64 {
    let w = n / 32 + (n % 32 + 31) / 32;
    if gas_tempo >= Fork.T11 {
        return w * 30;
    }
    return w * 6;
}

// dispatch.rs mutate: NP_OK outside a static context; inside one, revert
// StaticCallNotAllowed() before T12 and halt from T12. Each mutating entry
// point calls it once its arguments decoded.
@total fn np_mut() -> u64 {
    if tp_pc_is_static() == 0 {
        return NP_OK;
    }
    if gas_tempo >= Fork.T12 {
        return NP_OOG;
    }
    return np_rev(E_STATIC_CALL);
}

// ---- results ---------------------------------------------------------------

@total fn np_rev(sel: u64) -> u64 {
    np_out_len = 4;
    let o = np_o();
    store8(o, (sel >> 24) & 255);
    store8(o + 1, (sel >> 16) & 255);
    store8(o + 2, (sel >> 8) & 255);
    store8(o + 3, sel & 255);
    return NP_REV;
}

// A revert with one address argument, such as RootKeyRetired(address).
@total @span(a20, 20) fn np_rev_addr(sel: u64, a20: u64) -> u64 {
    np_rev(sel);
    let o = np_o();
    hd_zero(o + 4, 12);
    hd_copy(o + 16, a20, 20);
    np_out_len = 36;
    return NP_REV;
}

@total fn np_rev_empty() -> u64 {
    np_out_len = 0;
    return NP_REV;
}

// A selector the precompile's interface lacks (dispatch.rs
// unknown_selector_result): revert UnknownFunctionSelector(bytes4).
@total fn np_unknown_sel(sel: u64) -> u64 {
    np_rev(0xaa4bc69a);
    let npo1 = np_o();
    hd_zero(npo1 + 4, 32);
    store8(npo1 + 4, (sel >> 24) & 255);
    store8(npo1 + 5, (sel >> 16) & 255);
    store8(npo1 + 6, (sel >> 8) & 255);
    store8(npo1 + 7, sel & 255);
    np_out_len = 36;
    return NP_REV;
}

// Calldata shorter than a selector (dispatch.rs missing_selector_result):
// an empty revert from T1, an exceptional halt before.
@total fn np_nosel() -> u64 {
    if gas_tempo >= Fork.T1 {
        return np_rev_empty();
    }
    return NP_OOG;
}

@total fn np_uns(why: u64) -> u64 {
    np_uns_why = why;
    return NP_UNS;
}

// Return one 32-byte word (big-endian at p).
@total @span(p, 32) fn np_ret32(p: u64) -> u64 {
    hd_copy(np_o(), p, 32);
    np_out_len = 32;
    return NP_OK;
}

@total fn np_ret64(v: u64) -> u64 {
    let o = np_o();
    hd_zero(o, 24);
    hd_put64be(o + 24, v);
    np_out_len = 32;
    return NP_OK;
}

@total @span(a20, 20) fn np_ret_addr(a20: u64) -> u64 {
    let o = np_o();
    hd_zero(o, 12);
    hd_copy(o + 12, a20, 20);
    np_out_len = 32;
    return NP_OK;
}

// ---- ABI arguments ---------------------------------------------------------

// Argument i (32 bytes) of calldata inp.
@trusted("address of ABI word i of the call input: callers check np_need(n, i + 1) first, so the input holds its 32 bytes") @span(return, 32) fn np_arg(inp: u64, i: u64) -> u64 {
    return inp + 4 + 32 * i;
}

// Argument words decode laxly here at every fork: an address is its low 20
// bytes, a uintN its low N/8, a bool any nonzero word, as alloy does before
// T11. From T11 strict decoding rejects a dirty word, and that check is
// np_abi_ok's (pc_abi.tl), the one fork gate: every precompile entry and
// every generated module runs it on the whole call, from the reference's
// own signatures, before it reads an argument. An entry never checks a
// word's high bytes itself, so it cannot check them at the wrong fork
// (#88, #99, #100, #101, #102).
@total fn np_arg_addr(inp: u64, i: u64) -> u64 {
    return wadd(np_arg(inp, i), 12);
}

// ---- the seam --------------------------------------------------------------

fn np_dispatch(addr20: u64, caller20: u64, inp: u64, n: u64) -> u64 {
    if np_is_tip20(addr20) {
        np_t20_a = addr20;                  // the module's account
        return tlg_tip20_node_abi(caller20, inp, n);
    }
    let hi = np_be(addr20, 4);
    if hi == 0xcccccccc && hd_iszero(addr20 + 4, 15) && load8(addr20 + 19) == 1 {
        return np_valconf2(caller20, inp, n);
    }
    if hd_iszero(addr20 + 4, 16) {
        if hi == 0x51653000 {
            return np_sigver(caller20, inp, n);
        }
        if hi == 0xfdc00000 {
            return tlg_address_registry_abi(caller20, inp, n);
        }
        if hi == 0x403c0000 {
            return tlg_tip403_registry_abi(caller20, inp, n);
        }
        if hi == 0x5af20000 {
            return tlg_zone_factory_abi(caller20, inp, n);
        }
        if hi == 0x5a560000 {
            return np_zv_abi(caller20, inp, n);
        }
        if hi == 0x4d505000 {
            ch_init();                          // ch_a, the module's account
            return tlg_tip20_channel_reserve_node_abi(caller20, inp, n);
        }
        if hi == 0xaaaaaaaa {
            return tlg_account_keychain_abi(caller20, inp, n);
        }
        if hi == 0xfeec0000 {
            return tlg_fee_manager_node_abi(caller20, inp, n);
        }
        if hi == 0xdec00000 {
            return tlg_stablecoin_dex_node_abi(caller20, inp, n);
        }
        if hi == 0x20fc0000 {
            tf_init();                          // tf_a, the module's account
            return tlg_tip20_factory_node_abi(caller20, inp, n);
        }
        if hi == 0xcccccccc {
            return tlg_validator_config_abi(caller20, inp, n);
        }
        if hi == 0xb10c0000 {
            return tlg_receive_policy_guard_abi(caller20, inp, n);
        }
        if hi == 0xc077e000 {
            // gen0's module of examples/precompiles/current_committee.tl
            return tlg_current_committee_abi(caller20, inp, n);
        }
        if hi == 0x10600000 {
            return tlg_storage_credits_abi(caller20, inp, n);
        }
        if hi == 0xaacc0000 {
            return np_ca(caller20, inp, n);
        }
    }
    hd_aa_init();
    if hd_eq(addr20, hd_a_nonce, 20) {
        return tlg_nonce_abi(caller20, inp, n);
    }
    // unreachable: the EVM calls in only for tp_is_precompile addresses
    // (exec/tempo.tl), each dispatched above
    return np_uns(1);
}

// The Nonce precompile 0x4e4f4e4345 00.. (NonceManager; reference
// crates/precompiles/src/nonce/dispatch.rs) is tlg_nonce_abi, generated
// from examples/precompiles/nonce.tl's node declarations: getNonce runs
// the checked get_nonce over metered SLOADs.

fn tempo_precompile_call(addr20: u64, caller20: u64, value32: u64, inp: u64, in_len: u64, gas: Gas, env: u64) -> u64 {
    np_init();
    np_env = env;
    np_now = load64(env + BE_TIMESTAMP);
    np_ncalls = np_ncalls + 1;
    np_nomint = 0;
    np_abi_bad = 0;
    let saved = cf_gas;
    cf_gas = gas;
    np_out_len = 0;
    let st = NP_OK;
    if tp_pc_is_delegate() == 1 {
        st = np_rev(E_DELEGATE_CALL);      // lib.rs execute: destination != call target
    } else {
        st = np_dispatch(addr20, caller20, inp, in_len);
    }
    let left = cf_gas;
    cf_gas = saved;
    if NP_DEBUG >= 1 {
        put(80); put(67); put(71); put(32); put_num(load64(env + BE_NUMBER)); put(32); hd_phex(addr20, 20); put(32);
        if in_len >= 4 { hd_phex(inp, 4); } else { put(45); }
        put(32); put_num(gas - left); put(32); put_num(st); put(32); put_num(np_uns_why); put(10);
    }
    if st == NP_UNS {
        np_nuns = np_nuns + 1;
        return IF_UNAVAILABLE;
    }
    if st == NP_NOTPC {
        return IF_NOT_PRECOMPILE;
    }
    if_pc_out = np_out;
    if_pc_out_len = np_out_len;
    if st == NP_OOG {
        if_pc_gas = gas;
        if_pc_out_len = 0;
        if_pc_success = 2;
        return IF_OK;
    }
    if_pc_gas = gas - left;
    if st == NP_OK {
        if_pc_success = 1;
    } else {
        if_pc_success = 0;
    }
    return IF_OK;
}

// TIP-1114 configurable accounts (T14+): the [0xef] account code's shim
// (pc_ca.tl ca_shim) in account20's frame, answered like a precompile call.
fn tempo_account_call(account20: u64, inp: u64, in_len: u64, gas: Gas, env: u64) -> u64 {
    np_init();
    np_env = env;
    np_now = load64(env + BE_TIMESTAMP);
    np_abi_bad = 0;
    let saved = cf_gas;
    cf_gas = gas;
    np_out_len = 0;
    let st = ca_shim(account20, inp, in_len);
    let left = cf_gas;
    cf_gas = saved;
    if st == NP_UNS {
        np_nuns = np_nuns + 1;
        return IF_UNAVAILABLE;
    }
    if_pc_out = np_out;
    if_pc_out_len = np_out_len;
    if st == NP_OOG {
        if_pc_gas = gas;
        if_pc_out_len = 0;
        if_pc_success = 2;
        return IF_OK;
    }
    if_pc_gas = gas - left;
    if st == NP_OK {
        if_pc_success = 1;
    } else {
        if_pc_success = 0;
    }
    return IF_OK;
}
// store_bytes_like(p[0..l]) at slot s32 of account a20: the one string store
// the precompiles use (tf_store_str, the validator configs, zones). full = 1
// is LayoutCtx::FULL: from T5 the old head is read first and a long old
// value's data slots past the new length are zeroed (#57: a shorter token
// logo URI left its old tail slots, a state root mismatch); full = 0 is
// INIT (a fresh slot: no read). The clear lives only here, so no caller can
// store a string without it. Returns NP_OK, np_sload's or np_sstore's
// error, or Panic(0x11) when the old head's length is past u32::MAX (the
// reference's calc_string_length UnderOverflow).
const NP_STR_CH = 134217728;            // (u32::MAX + 31) / 32 data slots
fn np_store_str(a20: u64, s32: u64, p: u64, l: u64, full: u64) -> u64 {
    let v = np_tw(25);
    let ck = np_tw(26);
    let base = np_tw(27);
    let cw = np_tw(28);
    let inc = np_tw(8);
    let r = NP_OK;
    let nch = 0;
    if l > 31 {
        nch = (l + 31) / 32;
    }
    keccak256(s32, 32, ck);
    w_from_be(base, ck, 0, 32);
    if full != 0 && gas_tempo >= Fork.T5 {
        r = np_sload(a20, s32, v);
        if r != NP_OK {
            return r;
        }
        if (load8(v + 31) & 1) != 0 {
            let pl = vc_long_len(v);
            if pl == 0xffffffffffffffff {
                return np_t20_ovf();
            }
            let pch = (pl + 31) / 32;
            w_set64(inc, nch);
            w_add(cw, base, inc);
            w_set64(inc, 1);
            hd_zero(v, 32);
            let j = nch;
            while j < pch fuel NP_STR_CH {
                w_to_be(ck, 0, cw);
                r = np_sstore(a20, ck, v);
                if r != NP_OK {
                    return r;
                }
                w_add(cw, cw, inc);
                j = j + 1;
            }
        }
    }
    hd_zero(v, 32);
    if l <= 31 {
        hd_copy(v, p, l);
        store8(v + 31, l * 2);
        return np_sstore(a20, s32, v);
    }
    hd_put64be(v + 24, l * 2 + 1);
    r = np_sstore(a20, s32, v);
    if r != NP_OK {
        return r;
    }
    w_set64(inc, 0);
    w_add(cw, base, inc);
    w_set64(inc, 1);
    let i = 0;
    while i < nch fuel NP_STR_CH {
        w_to_be(ck, 0, cw);
        hd_zero(v, 32);
        let c = l - i * 32;
        if c > 32 {
            c = 32;
        }
        hd_copy(v, p + i * 32, c);
        r = np_sstore(a20, ck, v);
        if r != NP_OK {
            return r;
        }
        w_add(cw, cw, inc);
        i = i + 1;
    }
    return NP_OK;
}

@legacy;
