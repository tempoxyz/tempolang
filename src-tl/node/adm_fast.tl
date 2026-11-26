// node adm_fast.tl: the RPC pool's admission fast path for the common 0x76
// shape (txgen's tip20: one call, an expiring nonce, a direct secp256k1
// signature, pathUSD fees, no fee payer, key authorization, access list or
// authorization list), checked. node/rpc_pool.tl pl_exec calls af_admit
// first. It only ever accepts: 1 when every condition under which
// node/handler.tl hd_aa (validation only, hd_vonly, the block's base fee 0
// as pl_exec sets it) accepts this shape is verified simply, else 0 and
// pl_exec runs unchanged, so every rejection, its code and message still
// come from pl_exec. One-sided by construction: a fast accept implies
// pl_exec accepts. pl_exec opens a block, runs hd_aa and drops both
// (state_abort), so an accept here leaves the state and the pool as
// pl_exec's would.
//
// hd_aa's acceptance for the shape, the fork in [T12, T14) (no TIP-1113
// roles or config commitments, expiring nonces with any nonce, the T1B
// replay hash), checked per transaction:
//   chain id == the head's (hd_chain_ok); priority <= max fee (hd_aa's
//   inv 1 with base fee 0); gas <= the head's gas limit and the fork's
//   per-tx cap (inv 2, 21); valid_after <= now < valid_before (inv 3, 4,
//   16); one call, not a create, value 0 (inv 6, 7, 8); a plain secp256k1
//   signature (sig_parse, sg_type SG_SECP, no keychain user: inv 9, 23,
//   no access-key paths); intrinsic gas (tp_aa_intrinsic for one call:
//   GP_TX + calldata tokens * GP_TX_DATA_ZERO, plus HD_EXP_GAS, and the
//   EIP-7623 floor; hd_intr_ok, inv 10); the fee token the tx's own
//   (hd_resolve_token), pathUSD; max_fee = ceil(gas * max fee / 1e12)
//   (hd_spend) nonzero and pathUSD balances[sender] >= max_fee
//   (hd_fee_check, inv 31; the collected fee, at the priority fee, is at
//   most max_fee, so hd_fee_pre's debit passes too, inv 19); the sender has
//   no code (EIP-3607, inv 14); the nonce precompile's
//   check_and_mark_expiring_nonce completes (inv 17; its completes
//   clauses in examples/precompiles/nonce.tl, T11+): valid_before - now <=
//   300, seen[replay hash] fits a u64 and is <= now, and the ring slot at
//   the pointer is empty or holds an expired hash.
// Per head (af_facts, from the state as pl_exec's block reads it):
// pathUSD's currency is "USD" in the short form (hd_usd), it is not paused
// (hd_paused_peek), its transfer policy is ALLOW_ALL (token_policy_id, T9+:
// the registry binding, else the token's legacy field), so np_fee_warm's
// is_authorized_as passes every payer (T8+: the sender role only); the
// beneficiary's validator token is pathUSD (hd_validator_token: the fee
// route is the token itself, no AMM reservation); the ring slot above is
// free; the fork's gas constants (gas_set_fork as pl_exec runs it). Keyed by
// pl_head_env's head key (rpc_n_blocks + 1, rs_head + 1) and af_gen, which
// node/spv.tl spv_apply bumps whenever the mempool process applies a
// replayed write set: a new head or any replayed state change relearns.
// Per transaction three state reads: the sender's account, pathUSD
// balances[sender] and seen[replay hash]. TL_ADM_FAST=0 (rpc_pool.tl
// pl_init) turns it off; tests/node/adm_fast compares the two.

const AF_MAXCD = 65536;       // calldata bytes the fast path counts
const AF_EXPIRY = 300;        // the nonce precompile's MAX_EXPIRY_SECS (T11+)
const AF_RING_CAP = 3000000;  // its ring capacity (T11+)
const AF_PB = 4096;           // signing payload + sender bytes the replay hash takes here

var af_on: u64;               // TL_ADM_FAST: 0 off, else on (default 1)
var af_gen: u64;              // bumped by every replayed state change (node/spv.tl)
var af_ok: u64;               // 1: the per-head facts hold at the key below
var af_kn: u64;               // the key they were learned at (0: none)
var af_kh: u64;
var af_kg: u64;
var af_gtx: u64;              // gp(GP_TX), gp(GP_TX_DATA_ZERO), gp(GP_TX_FLOOR_PER_TOKEN), gp(GP_TX_GAS_CAP)
var af_gzero: u64;
var af_gfloor: u64;
var af_gcap: u64;
var af_tok: u64;              // af_shape: the calldata's tokens, gas limit, valid_before
var af_gl: u64;
var af_vb: u64;
var af_n_fast: u64;           // counts: accepted here, heads learned, heads whose facts failed
var af_n_learn: u64;
var af_n_nofact: u64;

var af_path: [u8; 32];        // pathUSD 0x20c0.., the fee manager 0xfeec.., the TIP-403
var af_fm: [u8; 32];          // registry 0x403c.., the nonce precompile 0x4e4f4e4345..
var af_403: [u8; 32];
var af_non: [u8; 32];
var af_ke: [u8; 32];          // keccak("")
var af_bal: [u8; 32];
var af_ch: [u8; 32];
var af_sl: [u8; 32];
var af_v: [u8; 32];
var af_bw: [u8; 32];
var af_mw: [u8; 32];
var af_mf: [u8; 32];
var af_hh: [u8; 32];
var af_rk: [u8; 32];
var af_mb: [u8; 64];
var af_pb: [u8; 4096];
// Senders at the key (state is constant under it: pl_exec drops every
// block it opens): AF_SC entries of 64 bytes, the generation (af_sgen at
// the fill) at 0, the address at 8, the pathUSD balance at 32, filled only
// for a sender without code.
const AF_SC = 16384;
var af_sc: [u8; 1048576];
var af_sgen: u64;             // bumped at every key change: older entries are stale

// 1 when the 20 bytes at a are pathUSD (0x20c0 and 18 zero bytes).
@total @span(a, 20) fn af_is_path(a: u64) -> u64 {
    return load8(a) == 0x20 && load8(a + 1) == 0xc0 && hd_iszero(a + 2, 18);
}

// out32 = keccak256(pad32(key[0..klen]) || pad32(slot)): a mapping's slot.
@span(out32, 32, key, klen) @pre(klen <= 32) fn af_map(out32: u64, key: u64, klen: u64, slot: u64) -> u64 {
    let b = bufaddr(af_mb);
    hd_zero(b, 64);
    hd_copy(b + 32 - klen, key, klen);
    hd_put64be(b + 56, slot);
    keccak256(b, 64, out32);
    return 0;
}

// The four system addresses (20 bytes, zero padded) and keccak("").
@total fn af_addrs() -> u64 {
    let p = bufaddr(af_path);
    hd_zero(p, 32);
    store8(p, 0x20);
    store8(p + 1, 0xc0);
    let f = bufaddr(af_fm);
    hd_zero(f, 32);
    store8(f, 0xfe);
    store8(f + 1, 0xec);
    let r = bufaddr(af_403);
    hd_zero(r, 32);
    store8(r, 0x40);
    store8(r + 1, 0x3c);
    let n = bufaddr(af_non);
    hd_zero(n, 32);
    store8(n, 0x4e);
    store8(n + 1, 0x4f);
    store8(n + 2, 0x4e);
    store8(n + 3, 0x43);
    store8(n + 4, 0x45);
    keccak256(bufaddr(af_mb), 0, bufaddr(af_ke));
    return 0;
}

// The pl_exec flags before exec_tx (moved from node/rpc_pool.tl): no
// simulation, validation only unless TL_POOL_EXEC=1 (xmode), the halt and
// return state cleared.
fn af_pre(xmode: u64) -> u64 {
    hd_rpc = 0;
    tz_rpc = 0;
    hd_inv_last = 0;
    if xmode == 0 {
        hd_vonly = 1;
        tz_vonly = 1;
    }
    ev_halt_set = 0;
    ev_halt_create = 0;
    ev_r_out = 0;
    ev_r_len = 0;
    na_txerr = 0;
    hd_fc_last = 0;
    return 0;
}

// The shape's stateless checks of decoded tx t: 1 when they pass (af_tok,
// af_gl, af_vb and af_mw, max_fee, set), else 0.
fn af_shape(t: u64) -> u64 {
    if t >= POOL || TxType(pool_o(t)) != TxType.Tempo || dec_txl(t) != 0 {
        return 0;
    }
    let s = pool_v(t);
    if pool_l(fld(s, T_AUTHS)) != 0 || pool_p(fld(s, T_KEYAUTH)) != 0 || pool_p(fld(s, T_FEE_PAYER)) != 0 || pool_l(fld(s, 5)) != 0 {
        return 0;
    }
    let cs = fld(s, 4);
    if pool_l(cs) != 1 {
        return 0;
    }
    let c = fld(cs, 0);
    let tf = fld(c, 0);
    if pool_p(tf) == 0 || pool_l(tf) != 20 {
        return 0;                    // a create
    }
    let vf = fld(c, 1);
    let vl = pool_l(vf);
    if vl > 32 {
        return 0;
    }
    if vl != 0 && hd_iszero(pool_span(vf, vl), vl) == 0 {
        return 0;                    // value
    }
    let df = fld(c, 2);
    let dl = pool_l(df);
    if dl > AF_MAXCD {
        return 0;
    }
    let dp = pool_span(df, dl);
    let tok = 0;
    let i = 0;
    while i < dl fuel AF_MAXCD {
        if load8(dp + i) == 0 {
            tok = wadd(tok, 1);      // at most 4 * AF_MAXCD: no wrap
        } else {
            tok = wadd(tok, 4);
        }
        i = i + 1;
    }
    let ft = fld(s, T_FEE_TOKEN);
    if pool_p(ft) == 0 || pool_l(ft) != 20 || af_is_path(pool_span(ft, 20)) == 0 {
        return 0;
    }
    // the nonce key: all ones (expiring)
    let nk = fld(s, 6);
    if pool_l(nk) != 32 {
        return 0;
    }
    let np = pool_span(nk, 32);
    i = 0;
    while i < 32 fuel 32 {
        if load8(np + i) != 255 {
            return 0;
        }
        i = i + 1;
    }
    let fp = fld(s, 1);
    let fm = fld(s, 2);
    let pn = pool_l(fp);
    let mn = pool_l(fm);
    if pn > 8 || mn > 8 {
        return 0;
    }
    let prio = np_be(pool_span(fp, pn), pn);
    let maxf = np_be(pool_span(fm, mn), mn);
    if prio > maxf || maxf == 0 {
        return 0;
    }
    let f = fld(s, T_SIG);
    let fl = pool_l(f);
    if sig_parse(DEC_DEP, pool_span(f, fl), fl, SIGM_TEMPO) != 0 || sg_type != SG_SECP || sg_prim != SG_SECP || sg_user != 0 {
        return 0;
    }
    let gl: Gas = pool_v(fld(s, 3));
    let mw: AmountW = bufaddr(af_mw);
    let mf: PriceW = bufaddr(af_mf);
    w_set64(mf, maxf);
    hd_spend(mw, gl, mf);
    if w_is_zero(mw) {
        return 0;
    }
    af_tok = tok;
    af_gl = gl;
    af_vb = pool_v(fld(s, 8));
    return 1;
}

// The per-head facts for env (header above): 1 when they all hold.
@span(env, BE_SIZE) fn af_facts(env: u64) -> u64 {
    let hf = load64(env + BE_HARDFORK);
    let fk = na_tempo(hf);
    if hf == 0 || fk < Fork.T12 || fk >= Fork.T14 {
        return 0;
    }
    gas_set_fork(FORK_OSAKA, fk);
    af_gtx = gp(GP_TX);
    af_gzero = gp(GP_TX_DATA_ZERO);
    af_gfloor = gp(GP_TX_FLOOR_PER_TOKEN);
    af_gcap = gp(GP_TX_GAS_CAP);
    if af_gtx > 1048576 || af_gzero > 1048576 || af_gfloor > 1048576 {
        return 0;
    }
    af_addrs();
    let pa = bufaddr(af_path);
    let sl = bufaddr(af_sl);
    let v = bufaddr(af_v);
    // currency (slot 4): "USD", short form (length 3: last byte 6)
    hd_u64_32(sl, HD_T20_CURRENCY);
    if tp_if_sload(pa, sl, v) != IF_OK || load8(v + 31) != 6 || load8(v) != 0x55 || load8(v + 1) != 0x53 || load8(v + 2) != 0x44 {
        return 0;
    }
    // not paused (slot 12)
    hd_u64_32(sl, 12);
    if tp_if_sload(pa, sl, v) != IF_OK || hd_iszero(v, 32) == 0 {
        return 0;
    }
    // transfer policy ALLOW_ALL (1): the registry's binding (slot 4,
    // is_set byte 23, id bytes 24..31) when set, else the token's slot 7,
    // bytes 4..11
    af_map(sl, pa, 20, 4);
    if tp_if_sload(bufaddr(af_403), sl, v) != IF_OK {
        return 0;
    }
    if load8(v + 23) != 0 {
        if np_be(v + 24, 8) != 1 {
            return 0;
        }
    } else {
        hd_u64_32(sl, 7);
        if tp_if_sload(pa, sl, v) != IF_OK || np_be(v + 4, 8) != 1 {
            return 0;
        }
    }
    // the beneficiary's validator token (fee manager slot 0): pathUSD
    af_map(sl, env + BE_COINBASE, 20, 0);
    if tp_if_sload(bufaddr(af_fm), sl, v) != IF_OK {
        return 0;
    }
    if hd_iszero(v, 32) == 0 && af_is_path(v + 12) == 0 {
        return 0;
    }
    // the expiring-nonce ring slot at the pointer: empty, or its hash expired
    let an = bufaddr(af_non);
    hd_u64_32(sl, 3);
    if tp_if_sload(an, sl, v) != IF_OK || hd_iszero(v, 28) == 0 {
        return 0;
    }
    let ptr = hd_be64(v);
    if ptr >= AF_RING_CAP {
        return 0;
    }
    let rk = bufaddr(af_rk);
    hd_u64_32(rk, ptr);
    af_map(sl, rk, 32, 2);
    if tp_if_sload(an, sl, rk) != IF_OK {
        return 0;
    }
    if hd_iszero(rk, 32) == 0 {
        af_map(sl, rk, 32, 1);
        if tp_if_sload(an, sl, v) != IF_OK || hd_iszero(v, 24) == 0 || hd_be64(v) > load64(env + BE_TIMESTAMP) {
            return 0;
        }
    }
    return 1;
}

// Sender a20 at the key: 0 when it has code (or a read failed), else 1
// with its pathUSD balance in v (32 bytes BE), from the sender cache or the
// state (sl: scratch).
@span(a20, 20, sl, 32, v, 32) fn af_sender(a20: u64, sl: u64, v: u64) -> u64 {
    let i = wmul(load64(a20 + 12), 0x9e3779b97f4a7c15) >> 50;   // AF_SC = 2^14 buckets
    let e = bufaddr(af_sc) + 64 * i;
    if load64(e) == af_sgen && hd_eq(e + 8, a20, 20) {
        hd_copy(v, e + 32, 32);
        return 1;
    }
    if tp_if_account(a20, bufaddr(af_bal), bufaddr(af_ch)) != IF_OK || hd_eq(bufaddr(af_ch), bufaddr(af_ke), 32) == 0 {
        return 0;
    }
    af_map(sl, a20, 20, HD_T20_BALANCES);
    if tp_if_sload(bufaddr(af_path), sl, v) != IF_OK {
        return 0;
    }
    store64(e, af_sgen);
    hd_copy(e + 8, a20, 20);
    hd_copy(e + 32, v, 32);
    return 1;
}

// Admission of decoded tx t from a20 at the head env (pl_exec's caller ran
// pl_head_env, whose key is kn, kh; xmode is TL_POOL_EXEC): 1 accepted
// (pl_exec accepts it), 0 unknown.
@span(a20, 20, env, BE_SIZE) fn af_admit(t: u64, a20: u64, env: u64, xmode: u64, kn: u64, kh: u64) -> u64 {
    if af_on == 0 || xmode != 0 || af_shape(t) == 0 {
        return 0;
    }
    if af_kn != kn || af_kh != kh || af_kg != af_gen {
        af_kn = kn;
        af_kh = kh;
        af_kg = af_gen;
        af_sgen = wadd(af_sgen, 1);
        af_ok = af_facts(env);
        if af_ok == 1 {
            af_n_learn = wadd(af_n_learn, 1);
        } else {
            af_n_nofact = wadd(af_n_nofact, 1);
        }
    }
    if af_ok == 0 {
        return 0;
    }
    let s = pool_v(t);
    let gl = af_gl;
    let now = load64(env + BE_TIMESTAMP);
    let va = pool_v(fld(s, 9));
    let vb = af_vb;
    if pool_v(fld(s, 0)) != load64(env + BE_CHAIN_ID) || gl > load64(env + BE_GAS_LIMIT) || (af_gcap != 0 && gl > af_gcap) {
        return 0;
    }
    if (va != 0 && now < va) || vb <= now || vb - now > AF_EXPIRY {
        return 0;
    }
    let tok = af_tok;
    let gtx = af_gtx;
    let gzero = af_gzero;
    let gfloor = af_gfloor;
    if tok > 4 * AF_MAXCD || gtx > 1048576 || gzero > 1048576 || gfloor > 1048576 {
        return 0;
    }
    let need = gtx + tok * gzero + HD_EXP_GAS;
    let floor = 0;
    if gfloor != 0 {
        floor = gtx + gfloor * tok;
    }
    if gl < need || gl < floor {
        return 0;
    }
    // the sender has no code; its pathUSD balance (cached at the key)
    let sl = bufaddr(af_sl);
    let v = bufaddr(af_v);
    if af_sender(a20, sl, v) == 0 {
        return 0;
    }
    let bw = bufaddr(af_bw);
    w_from_be(bw, v, 0, 32);
    if w_lt(bw, bufaddr(af_mw)) {
        return 0;
    }
    // the replay hash (hd_aa, T1B+): keccak(signing payload || sender)
    let hh = bufaddr(af_hh);
    if tx_sighash(t, hh) != 0 {
        return 0;
    }
    let wn = wp;
    if wn > AF_PB - 20 {
        return 0;
    }
    let pb = bufaddr(af_pb);
    hd_copy(pb, enc_at(0, wn), wn);
    hd_copy(pb + wn, a20, 20);
    keccak256(pb, wn + 20, hh);
    // seen[replay hash] fits a u64 and is <= now
    af_map(sl, hh, 32, 1);
    if tp_if_sload(bufaddr(af_non), sl, v) != IF_OK || hd_iszero(v, 24) == 0 || hd_be64(v) > now {
        return 0;
    }
    af_n_fast = wadd(af_n_fast, 1);
    return 1;
}
