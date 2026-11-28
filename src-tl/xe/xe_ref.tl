// xe_ref.tl: reference models of one block of TIP-20 transfers for the xe
// engine's parallel execution claim (tests/xe_prop.tl drives them):
//
//  - xr_seq_block: sequential execution in block order, each transaction
//    valid or invalid with its effects, as node/handler.tl hd_aa and the
//    fast lanes of node/handler_ft.tl run it (fee check, expiring nonce,
//    fee precharge, the transfer call with its gas, refund and fee
//    accumulation), over abstract state: balances[token][account], the fee
//    manager's balance per token, collected fees per coinbase and token,
//    the storage credit counter per token (TIP-1060), the expiring nonce
//    seen map, ring and ring pointer, and one 2D nonce per account.
//  - xr_par_block: the two-phase parallel algorithm with K shards (account
//    a belongs to shard a % K): K passes over the block that share only the
//    committed state, each running its senders' hot transactions in block
//    order against the committed balance less its own earlier debits, then
//    a merge that checks what no shard can see alone and applies the
//    credits, fees, nonce writes and receipts as commutative deltas; the
//    serial segment (transactions outside the hot shape) then runs in
//    order on the merged state. Any transaction the conservative checks
//    cannot prove identical to its sequential run is flagged.
//  - xr_build and xr_verify: the builder defers flagged transactions and
//    re-forms the block; the verifier falls back to xr_seq_block.
//  - xr_digest: FNV-1a over every state cell and per-transaction result.
//
// Values are u64 well below 2^62 (xr_add checks every sum). Nothing here
// hashes: a replay hash is a small integer id (0: an empty ring slot).

const XR_BAD = 71;                   // rt_fatal: a model invariant broke
const XR_VMAX = 1152921504606846976; // 2^60: no balance, fee or gas reaches it

// Capacities. A run uses accounts below xr_na, tokens below xr_nt, hash
// ids below XR_MH and a ring of xr_rs slots (at most XR_MR).
const XR_NS = 4;                     // state slots
const XR_MA = 64;                    // accounts
const XR_MT = 4;                     // tokens
const XR_MH = 1024;                  // replay hash ids
const XR_MR = 64;                    // ring slots
const XR_MC = 2;                     // coinbases
const XR_NB = 4;                     // block slots
const XR_MN = 64;                    // transactions in a block
const XR_NF = 16;                    // fields of a transaction
const XR_NR = 3;                     // result slots
const XR_MK = 8;                     // shards
const XR_TA = 256;                   // XR_MT * XR_MA
const XR_CT = 8;                     // XR_MC * XR_MT

// Transaction kinds. XK_HOT is the hot shape (an expiring nonce, the payer
// is the sender, one transfer(to, amount) into a TIP-20). The others are
// general and run serially: XK_SPON is sponsored (fee payer != sender) on
// an expiring nonce, XK_TWOD a 2D nonce paid by the sender.
const XK_HOT = 1;
const XK_SPON = 2;
const XK_TWOD = 3;

// Fields of a transaction.
const XF_KIND = 0;
const XF_SND = 1;
const XF_RCP = 2;
const XF_PAY = 3;                    // fee payer (the sender unless XK_SPON)
const XF_FTK = 4;                    // fee token
const XF_TTK = 5;                    // the transfer's token
const XF_AMT = 6;
const XF_GL = 7;                     // gas limit
const XF_MAXF = 8;                   // max fee per gas
const XF_PRIO = 9;                   // priority fee per gas
const XF_HASH = 10;                  // replay hash id (expiring nonce)
const XF_VB = 11;                    // valid_before
const XF_NONCE = 12;                 // XK_TWOD: the nonce it carries
const XF_DEF = 13;                   // times the builder deferred it
const XF_ID = 14;                    // the generator's serial number
const XF_CASE = 15;                  // the generator's case

// Gas (the T12+ table of exec/gas.tl with Tempo's T7 overlays; the call's
// steps as node/handler_ft.tl hd_ftt_call counts them).
const XR_WARM = 100;
const XR_COLD = 2100;                // cold SLOAD, total
const XR_SET = 5100;                 // 0 -> x on a clean slot (T7: 100 + 5000)
const XR_RESET = 2900;               // x -> y on a clean slot
const XR_SET_RF = 5000;              // 0 -> x -> 0 restore refund (T7)
const XR_CREDIT = 245000;            // TIP-1060 STORAGE_CREDIT_VALUE
const XR_LOG = 1756;                 // LOG3 of 32 bytes: 375 + 3 * 375 + 8 * 32
const XR_INTR = 35000;               // intrinsic gas of every shape here (static)
const XR_FLOOR = 23720;              // EIP-7623 floor (static, below XR_INTR)
const XR_SCALE = 1000;               // gas * price / XR_SCALE, rounded up: token units
const XR_PMAX = 4294967296;          // gas limits and prices stay below it

// Reasons a transaction is flagged by the parallel model (xr_pf).
const XR_F_STATIC = 1;               // invalid on its own fields (price, gas, window)
const XR_F_SEEN = 2;                 // committed seen[hash] is live
const XR_F_OLD = 3;                  // committed ring slot's old entry is live
const XR_F_FEE = 4;                  // fee check: max fee above committed - own debits
const XR_F_AMT = 5;                  // amount above committed - own debits
const XR_F_ZS = 6;                   // sender's transfer balance may reach 0
const XR_F_ZR = 7;                   // recipient's transfer balance may be 0
const XR_F_DUP = 8;                  // the same hash earlier in the segment
const XR_F_EVICT = 9;                // evicts a hash the segment inserted earlier
const XR_F_WRAP = 10;                // the segment wraps the ring
const XR_F_N = 11;

// Mutants of the parallel model (tests/xe_prop.run: each must fail).
const XR_M_CREDITS = 1;              // the debit bound counts the block's credits
const XR_M_NOZERO = 2;               // no zero-balance rule
const XR_M_NONCE = 3;                // no in-segment nonce conflict rule
const XR_M_ORDER = 4;                // merge inserts before evictions

// ---- the block environment and the run's parameters -----------------------
var xr_now: u64;                     // block timestamp
var xr_bf: u64;                      // base fee
var xr_cb: u64;                      // coinbase, below XR_MC
var xr_bgl: u64;                     // block gas limit
var xr_rs: u64;                      // ring size, 1..XR_MR
var xr_mexp: u64;                    // max expiry seconds (300 from T11)
var xr_na: u64;                      // accounts in use, 1..XR_MA
var xr_nt: u64;                      // tokens in use, 1..XR_MT

// ---- statistics (sequential runs) ------------------------------------------
var xr_s_evict: u64;
var xr_s_mint: u64;
var xr_s_burn: u64;
var xr_s_oog: u64;
var xr_s_rev: u64;
var xr_s_live: u64;                  // ring slot full (old entry not expired)
var xr_merr: u64;                    // debits past a balance (mutants only)

// ---- small arithmetic -------------------------------------------------------
fn xr_add(a: u64, b: u64) -> u64 {
    if b > XR_VMAX || a > XR_VMAX - b {
        rt_fatal(XR_BAD);
        return 0;
    }
    return a + b;
}

fn xr_sub(a: u64, b: u64) -> u64 {
    if b > a {
        rt_fatal(XR_BAD);
        return 0;
    }
    return a - b;
}

fn xr_min(a: u64, b: u64) -> u64 {
    if a < b {
        return a;
    }
    return b;
}

// gas * price / XR_SCALE rounded up (node/handler.tl hd_spend).
fn xr_spend(g: u64, p: u64) -> u64 {
    if g >= XR_PMAX || p >= XR_PMAX {
        rt_fatal(XR_BAD);
        return 0;
    }
    return (g * p + XR_SCALE - 1) / XR_SCALE;
}

fn xr_mix(h: u64, v: u64) -> u64 {
    return wmul(h ^ v, 1099511628211);
}

// One bloom bit for a log (token, from, to).
fn xr_bit(t: u64, a: u64, b: u64) -> u64 {
    let h = xr_mix(xr_mix(xr_mix(14695981039346656037, t), a), b);
    return 1 << ((h ^ (h >> 29)) & 63);
}

// ---- state ------------------------------------------------------------------
var xr_bal: [u64; 1024];             // [slot][token][account]
var xr_fm: [u64; 16];                // [slot][token]: the fee manager's balance
var xr_col: [u64; 32];               // [slot][coinbase][token]: collected_fees
var xr_cred: [u64; 16];              // [slot][token]: TIP-1060 credits of the token
var xr_seen: [u64; 4096];            // [slot][hash]: expiring_nonce_seen (valid_before)
var xr_ring: [u64; 256];             // [slot][position]: expiring_nonce_ring
var xr_ptr: [u64; 4];                // [slot]: expiring_nonce_ring_ptr
var xr_n2d: [u64; 256];              // [slot][account]: the 2D nonce

fn xr_bal_get(s: u64, t: u64, a: u64) -> u64 {
    if s >= XR_NS || t >= XR_MT || a >= XR_MA {
        rt_fatal(XR_BAD);
        return 0;
    }
    return xr_bal[(s * XR_MT + t) * XR_MA + a];
}

fn xr_bal_set(s: u64, t: u64, a: u64, v: u64) -> u64 {
    if s >= XR_NS || t >= XR_MT || a >= XR_MA {
        rt_fatal(XR_BAD);
        return 0;
    }
    xr_bal[(s * XR_MT + t) * XR_MA + a] = v;
    return 0;
}

fn xr_fm_get(s: u64, t: u64) -> u64 {
    if s >= XR_NS || t >= XR_MT {
        rt_fatal(XR_BAD);
        return 0;
    }
    return xr_fm[s * XR_MT + t];
}

fn xr_fm_set(s: u64, t: u64, v: u64) -> u64 {
    if s >= XR_NS || t >= XR_MT {
        rt_fatal(XR_BAD);
        return 0;
    }
    xr_fm[s * XR_MT + t] = v;
    return 0;
}

fn xr_col_add(s: u64, c: u64, t: u64, v: u64) -> u64 {
    if s >= XR_NS || c >= XR_MC || t >= XR_MT {
        rt_fatal(XR_BAD);
        return 0;
    }
    let i = (s * XR_MC + c) * XR_MT + t;
    xr_col[i] = xr_add(xr_col[i], v);
    return 0;
}

fn xr_cred_get(s: u64, t: u64) -> u64 {
    if s >= XR_NS || t >= XR_MT {
        rt_fatal(XR_BAD);
        return 0;
    }
    return xr_cred[s * XR_MT + t];
}

fn xr_cred_set(s: u64, t: u64, v: u64) -> u64 {
    if s >= XR_NS || t >= XR_MT {
        rt_fatal(XR_BAD);
        return 0;
    }
    xr_cred[s * XR_MT + t] = v;
    return 0;
}

fn xr_seen_get(s: u64, h: u64) -> u64 {
    if s >= XR_NS || h >= XR_MH {
        rt_fatal(XR_BAD);
        return 0;
    }
    return xr_seen[s * XR_MH + h];
}

fn xr_seen_set(s: u64, h: u64, v: u64) -> u64 {
    if s >= XR_NS || h >= XR_MH {
        rt_fatal(XR_BAD);
        return 0;
    }
    xr_seen[s * XR_MH + h] = v;
    return 0;
}

fn xr_ring_get(s: u64, p: u64) -> u64 {
    if s >= XR_NS || p >= XR_MR {
        rt_fatal(XR_BAD);
        return 0;
    }
    return xr_ring[s * XR_MR + p];
}

fn xr_ring_set(s: u64, p: u64, h: u64) -> u64 {
    if s >= XR_NS || p >= XR_MR {
        rt_fatal(XR_BAD);
        return 0;
    }
    xr_ring[s * XR_MR + p] = h;
    return 0;
}

fn xr_ptr_get(s: u64) -> u64 {
    if s >= XR_NS {
        rt_fatal(XR_BAD);
        return 0;
    }
    return xr_ptr[s];
}

fn xr_ptr_set(s: u64, p: u64) -> u64 {
    if s >= XR_NS {
        rt_fatal(XR_BAD);
        return 0;
    }
    xr_ptr[s] = p;
    return 0;
}

fn xr_n2d_get(s: u64, a: u64) -> u64 {
    if s >= XR_NS || a >= XR_MA {
        rt_fatal(XR_BAD);
        return 0;
    }
    return xr_n2d[s * XR_MA + a];
}

fn xr_n2d_set(s: u64, a: u64, v: u64) -> u64 {
    if s >= XR_NS || a >= XR_MA {
        rt_fatal(XR_BAD);
        return 0;
    }
    xr_n2d[s * XR_MA + a] = v;
    return 0;
}

// State slot d becomes a copy of slot s.
fn xr_copy(d: u64, s: u64) -> u64 {
    if d >= XR_NS || s >= XR_NS {
        rt_fatal(XR_BAD);
        return 0;
    }
    let i = 0;
    while i < XR_TA fuel XR_TA {
        xr_bal[d * XR_TA + i] = xr_bal[s * XR_TA + i];
        i = i + 1;
    }
    i = 0;
    while i < XR_MT fuel XR_MT {
        xr_fm[d * XR_MT + i] = xr_fm[s * XR_MT + i];
        xr_cred[d * XR_MT + i] = xr_cred[s * XR_MT + i];
        i = i + 1;
    }
    i = 0;
    while i < XR_CT fuel XR_CT {
        xr_col[d * XR_CT + i] = xr_col[s * XR_CT + i];
        i = i + 1;
    }
    i = 0;
    while i < XR_MH fuel XR_MH {
        xr_seen[d * XR_MH + i] = xr_seen[s * XR_MH + i];
        i = i + 1;
    }
    i = 0;
    while i < XR_MR fuel XR_MR {
        xr_ring[d * XR_MR + i] = xr_ring[s * XR_MR + i];
        i = i + 1;
    }
    i = 0;
    while i < XR_MA fuel XR_MA {
        xr_n2d[d * XR_MA + i] = xr_n2d[s * XR_MA + i];
        i = i + 1;
    }
    xr_ptr[d] = xr_ptr[s];
    return 0;
}

// State slot d with every cell 0.
fn xr_clear(d: u64) -> u64 {
    if d >= XR_NS {
        rt_fatal(XR_BAD);
        return 0;
    }
    let i = 0;
    while i < XR_TA fuel XR_TA {
        xr_bal[d * XR_TA + i] = 0;
        i = i + 1;
    }
    i = 0;
    while i < XR_MT fuel XR_MT {
        xr_fm[d * XR_MT + i] = 0;
        xr_cred[d * XR_MT + i] = 0;
        i = i + 1;
    }
    i = 0;
    while i < XR_CT fuel XR_CT {
        xr_col[d * XR_CT + i] = 0;
        i = i + 1;
    }
    i = 0;
    while i < XR_MH fuel XR_MH {
        xr_seen[d * XR_MH + i] = 0;
        i = i + 1;
    }
    i = 0;
    while i < XR_MR fuel XR_MR {
        xr_ring[d * XR_MR + i] = 0;
        i = i + 1;
    }
    i = 0;
    while i < XR_MA fuel XR_MA {
        xr_n2d[d * XR_MA + i] = 0;
        i = i + 1;
    }
    xr_ptr[d] = 0;
    return 0;
}

// ---- blocks -----------------------------------------------------------------
var xr_tx: [u64; 4096];              // [block][tx][field]
var xr_bn: [u64; 4];                 // [block]: transactions

fn xr_f(b: u64, j: u64, f: u64) -> u64 {
    if b >= XR_NB || j >= XR_MN || f >= XR_NF {
        rt_fatal(XR_BAD);
        return 0;
    }
    return xr_tx[(b * XR_MN + j) * XR_NF + f];
}

fn xr_fset(b: u64, j: u64, f: u64, v: u64) -> u64 {
    if b >= XR_NB || j >= XR_MN || f >= XR_NF {
        rt_fatal(XR_BAD);
        return 0;
    }
    xr_tx[(b * XR_MN + j) * XR_NF + f] = v;
    return 0;
}

fn xr_len(b: u64) -> u64 {
    if b >= XR_NB {
        rt_fatal(XR_BAD);
        return 0;
    }
    let n = xr_bn[b];
    if n > XR_MN {
        rt_fatal(XR_BAD);
        return 0;
    }
    return n;
}

fn xr_setlen(b: u64, n: u64) -> u64 {
    if b >= XR_NB || n > XR_MN {
        rt_fatal(XR_BAD);
        return 0;
    }
    xr_bn[b] = n;
    return 0;
}

// Transaction j of block sb copied to position k of block db.
fn xr_txcopy(db: u64, k: u64, sb: u64, j: u64) -> u64 {
    let f = 0;
    while f < XR_NF fuel XR_NF {
        xr_fset(db, k, f, xr_f(sb, j, f));
        f = f + 1;
    }
    return 0;
}

// Appends transaction j of block sb to block db: 1, or 0 when db is full.
fn xr_append(db: u64, sb: u64, j: u64) -> u64 {
    let n = xr_len(db);
    if n >= XR_MN {
        return 0;
    }
    xr_txcopy(db, n, sb, j);
    xr_setlen(db, n + 1);
    return 1;
}

// ---- results ------------------------------------------------------------------
// Per transaction of the block a result slot ran: valid, status (1 the call
// succeeded), gas used, cumulative gas, and why it is invalid (hd_aa's
// hd_inv numbers; 0 when valid). Per slot: the block's bloom and gas.
var xr_rv: [u64; 192];
var xr_rst: [u64; 192];
var xr_rg: [u64; 192];
var xr_rcum: [u64; 192];
var xr_rinv: [u64; 192];
var xr_rbloom: [u64; 3];
var xr_rgas: [u64; 3];
var xr_rn: [u64; 3];                 // transactions in the result

fn xr_res_set(r: u64, j: u64, v: u64, st: u64, g: u64, cum: u64, inv: u64) -> u64 {
    if r >= XR_NR || j >= XR_MN {
        rt_fatal(XR_BAD);
        return 0;
    }
    let i = r * XR_MN + j;
    xr_rv[i] = v;
    xr_rst[i] = st;
    xr_rg[i] = g;
    xr_rcum[i] = cum;
    xr_rinv[i] = inv;
    return 0;
}

// Field q of row j in slot r: 0 valid, 1 status, 2 gas, 3 cumulative gas,
// 4 the invalid reason.
fn xr_res(r: u64, j: u64, q: u64) -> u64 {
    if r >= XR_NR || j >= XR_MN {
        rt_fatal(XR_BAD);
        return 0;
    }
    let i = r * XR_MN + j;
    if q == 0 {
        return xr_rv[i];
    }
    if q == 1 {
        return xr_rst[i];
    }
    if q == 2 {
        return xr_rg[i];
    }
    if q == 3 {
        return xr_rcum[i];
    }
    return xr_rinv[i];
}

fn xr_res_v(r: u64, j: u64) -> u64 {
    return xr_res(r, j, 0);
}

fn xr_res_begin(r: u64, n: u64) -> u64 {
    if r >= XR_NR || n > XR_MN {
        rt_fatal(XR_BAD);
        return 0;
    }
    let j = 0;
    while j < XR_MN fuel XR_MN {
        xr_res_set(r, j, 0, 0, 0, 0, 0);
        j = j + 1;
    }
    xr_rbloom[r] = 0;
    xr_rgas[r] = 0;
    xr_rn[r] = n;
    return 0;
}

fn xr_res_bloom(r: u64, bits: u64) -> u64 {
    if r >= XR_NR {
        rt_fatal(XR_BAD);
        return 0;
    }
    xr_rbloom[r] = xr_rbloom[r] | bits;
    return 0;
}

// Adds g to slot r's block gas: the new cumulative gas.
fn xr_res_gas(r: u64, g: u64) -> u64 {
    if r >= XR_NR {
        rt_fatal(XR_BAD);
        return 0;
    }
    let c = xr_add(xr_rgas[r], g);
    xr_rgas[r] = c;
    return c;
}

fn xr_res_n(r: u64) -> u64 {
    if r >= XR_NR {
        rt_fatal(XR_BAD);
        return 0;
    }
    let n = xr_rn[r];
    if n > XR_MN {
        rt_fatal(XR_BAD);
        return 0;
    }
    return n;
}

// ---- the checks every model shares ----------------------------------------
// hd_aa's checks of transaction j of block b that read only its own fields
// and the block and come before the fee check (node/handler.tl: price
// 2275, gas limit 2283, now >= valid_before 2304, intrinsic 2525, self
// sponsorship 2544): 0, or the hd_inv number.
fn xr_static_pre(b: u64, j: u64) -> u64 {
    let kind = xr_f(b, j, XF_KIND);
    let maxf = xr_f(b, j, XF_MAXF);
    let prio = xr_f(b, j, XF_PRIO);
    let gl = xr_f(b, j, XF_GL);
    let vb = xr_f(b, j, XF_VB);
    if prio > maxf || maxf < xr_bf {
        return 1;
    }
    if gl > xr_bgl {
        return 2;
    }
    if vb != 0 && xr_now >= vb {
        return 4;
    }
    if gl < XR_INTR {
        return 10;
    }
    if kind == XK_SPON && xr_f(b, j, XF_PAY) == xr_f(b, j, XF_SND) {
        return 12;                   // SelfSponsoredFeePayer (T2+)
    }
    if maxf >= XR_PMAX || prio >= XR_PMAX || gl >= XR_PMAX || xr_bf >= XR_PMAX {
        return 1;
    }
    return 0;
}

// The checks on the transaction's own fields that come after the fee
// check (handler.tl:2693): an expiring nonce without valid_before (16 at
// 2723), then hd_ftn_mark's window, valid_before in (now, now + xr_mexp]
// (its error 3, reported as hd_inv 17 at 2756; handler_ft.tl:590, 300 s
// there). 0, or the hd_inv number.
fn xr_static_post(b: u64, j: u64) -> u64 {
    let kind = xr_f(b, j, XF_KIND);
    let vb = xr_f(b, j, XF_VB);
    if kind != XK_TWOD {
        if vb == 0 {
            return 16;
        }
        if vb <= xr_now || vb - xr_now > xr_mexp {
            return 17;               // hd_ftn_mark 3: the window
        }
    }
    return 0;
}

// Every check of transaction j of block b that reads only its own fields
// and the block: 0, or the first failing one's hd_inv number in the order
// above (the fee check, which reads state, falls between the two groups).
fn xr_static(b: u64, j: u64) -> u64 {
    let k = xr_static_pre(b, j);
    if k != 0 {
        return k;
    }
    return xr_static_post(b, j);
}

// The effective gas price: min(max fee, base fee + priority fee).
fn xr_price(b: u64, j: u64) -> u64 {
    let maxf = xr_f(b, j, XF_MAXF);
    let p = xr_add(xr_bf, xr_f(b, j, XF_PRIO));
    return xr_min(maxf, p);
}

// hd_ftn_mark's checks of hash h at the ring position p of state s: 0 when
// it would mark; 4 a live hash (replay), 6 the slot's old entry not expired
// (ExpiringNonceSetFull). The window is xr_static's.
fn xr_mark_check(s: u64, h: u64, p: u64) -> u64 {
    if xr_seen_get(s, h) > xr_now {
        return 4;
    }
    let old = xr_ring_get(s, p);
    if old != 0 && xr_seen_get(s, old) > xr_now {
        return 6;
    }
    return 0;
}

// hd_ftn_mark's writes at the ring pointer of state s: the old entry's seen
// word cleared, the ring slot and seen[h] written, the pointer advanced.
fn xr_mark_apply(s: u64, h: u64, vb: u64) -> u64 {
    let p = xr_ptr_get(s);
    if xr_rs == 0 || xr_rs > XR_MR || p >= xr_rs {
        rt_fatal(XR_BAD);
        return 0;
    }
    let old = xr_ring_get(s, p);
    if old != 0 {
        xr_seen_set(s, old, 0);
        xr_s_evict = wadd(xr_s_evict, 1);
    }
    xr_ring_set(s, p, h);
    xr_seen_set(s, h, vb);
    let np = p + 1;
    if np >= xr_rs {
        np = 0;
    }
    xr_ptr_set(s, np);
    return 0;
}

// ---- the call's gas ------------------------------------------------------------
var xr_c_rf: u64;                    // the call's refund
var xr_c_mint: u64;                  // x -> 0 writes (a credit minted)
var xr_c_pend: u64;                  // 0 -> x writes paid in Refund mode
var xr_c_cw: u64;                    // 1: the credits slot is warm
var xr_c_ch: u64;                    // 1: the credits slot changed in this tx
var xr_c_st: u64;                    // 1: the call succeeded
var xr_c_used: u64;                  // gas the call used
var xr_c_burn: u64;                  // credits burnt at settlement

// One SSTORE of val to a slot whose value was orig at the transaction's
// start and is cur now (node/handler_ft.tl hd_ftt_sg with the T7 table):
// its gas; its refund added to xr_c_rf.
fn xr_sst(orig: u64, cur: u64, val: u64) -> u64 {
    if cur == val {
        return XR_WARM;
    }
    if orig == cur {
        if orig == 0 {
            return XR_SET;
        }
        return XR_RESET;             // the clear refund is 0 from T7
    }
    if orig == val {
        if orig == 0 {
            xr_c_rf = xr_add(xr_c_rf, XR_SET_RF);
        } else {
            xr_c_rf = xr_add(xr_c_rf, XR_RESET - XR_WARM);
        }
    }
    return XR_WARM;
}

// TIP-1060 (node/pc.tl np_sstore: exec/tempo.tl tp_sstore_credits, or
// np_credit_read) after an SSTORE of a token balance from cur to val, in
// the default Refund mode: its gas. nc: the slot is non-creditable (the
// fee payer's balance in the fee token, which collect_fee marks), so an
// x -> 0 there only reads the credit counter.
fn xr_credits(cur: u64, val: u64, nc: u64) -> u64 {
    let pz = cur == 0;
    let nz = val == 0;
    if pz == nz {
        return 0;
    }
    let g = XR_WARM;
    if xr_c_cw == 0 {
        g = g + (XR_COLD - XR_WARM);
        xr_c_cw = 1;
    }
    if pz == 0 && nc == 1 {
        return g;
    }
    if pz == 0 {
        xr_c_mint = xr_add(xr_c_mint, 1);
        if xr_c_ch == 0 {
            g = g + (XR_RESET - XR_WARM);    // the credits slot's first change: clean
            xr_c_ch = 1;
        }
    } else {
        g = g + XR_CREDIT;
        xr_c_pend = xr_add(xr_c_pend, 1);
    }
    return g;
}

// The transfer call (node/handler_ft.tl hd_ftt_call's steps, or
// ev_precompile's for the cases the lane leaves to it) from values: wt the
// token's paused, policy and binding slots warm (the fee path read them:
// fee token == transfer token), fw the sender's balance slot warm (read
// and written by the fee precharge), tw the recipient's slot warm, self
// the recipient is the sender; of and cf the sender's balance at the
// transaction's start and now, ot and ct the recipient's (unused for
// self), amt, cr the token's credit counter now, rem the gas left after
// intrinsic. Sets xr_c_st, xr_c_used, xr_c_rf, xr_c_mint and xr_c_burn.
fn xr_call(wt: u64, fw: u64, tw: u64, self: u64, of: u64, cf: u64, ot: u64, ct: u64, amt: u64, cr: u64, rem: u64) -> u64 {
    xr_c_rf = 0;
    xr_c_mint = 0;
    xr_c_pend = 0;
    xr_c_cw = 0;
    xr_c_ch = 0;
    xr_c_burn = 0;
    xr_c_st = 0;
    xr_c_used = 0;
    if of > XR_VMAX || cf > XR_VMAX || ot > XR_VMAX || ct > XR_VMAX || amt > XR_VMAX || cr > XR_VMAX {
        rt_fatal(XR_BAD);
        return 0;
    }
    // input (3 words), the token account (warm: hd_aa warmed the call's
    // target), paused, the registry binding, the legacy policy slot, the
    // keychain TLOAD, receive_policies[to], balances[from]
    let ts = XR_COLD;
    if wt == 1 {
        ts = XR_WARM;
    }
    let g = 90 + XR_WARM + 3 * ts + XR_WARM + XR_COLD;
    if fw == 1 {
        g = g + XR_WARM;
    } else {
        g = g + XR_COLD;
    }
    if cf < amt {
        // InsufficientBalance: the call reverts with the gas so far
        if g > rem {
            xr_c_used = rem;
        } else {
            xr_c_used = g;
        }
        xr_s_rev = wadd(xr_s_rev, 1);
        return 0;
    }
    let nf = cf - amt;
    g = g + xr_sst(of, cf, nf);
    g = g + xr_credits(cf, nf, fw);
    // balances[to]
    let o2 = ot;
    let c2 = ct;
    if self == 1 {
        o2 = of;
        c2 = nf;
    }
    let n2 = xr_add(c2, amt);
    if tw == 1 || self == 1 {
        g = g + XR_WARM;
    } else {
        g = g + XR_COLD;
    }
    g = g + xr_sst(o2, c2, n2);
    g = g + xr_credits(c2, n2, 0);
    g = g + XR_LOG;
    if g > rem {
        // out of gas: everything the call wrote is undone, all gas spent
        xr_c_used = rem;
        xr_c_rf = 0;
        xr_c_mint = 0;
        xr_c_pend = 0;
        xr_s_oog = wadd(xr_s_oog, 1);
        return 0;
    }
    // tp_settle_credits: burn min(pending, credits) and refund each
    let have = xr_add(cr, xr_c_mint);
    let c = xr_min(xr_c_pend, have);
    if c > 1024 {
        rt_fatal(XR_BAD);
        return 0;
    }
    xr_c_burn = c;
    xr_c_rf = xr_add(xr_c_rf, c * XR_CREDIT);
    xr_c_st = 1;
    xr_c_used = g;
    return 0;
}

// Gas the transaction used: intrinsic plus the call's, less the refund
// (capped at gas used / 1 from T7), at least the floor; all of gl when
// the call ran out of gas.
fn xr_tx_used(gl: u64, oog: u64) -> u64 {
    if oog == 1 {
        return gl;
    }
    let used = xr_add(XR_INTR, xr_c_used);
    let rf = xr_c_rf;
    if rf >= used {
        used = 0;
    } else {
        used = used - rf;
    }
    if used < XR_FLOOR {
        used = XR_FLOOR;
    }
    if used > gl {
        rt_fatal(XR_BAD);
        return 0;
    }
    return used;
}

// ---- sequential execution ----------------------------------------------------
// Why the last xr_seq_tx's hd_inv 17 (or none) was raised: hd_ftn_mark's
// error, 3 the window, 4 a live hash (replay), 6 the ring slot's old entry
// not expired; 0 for every other outcome.
var xr_last_mark: u64;

// Transaction j of block b on state s, its result in row j of slot r: the
// gas it used (0 when invalid; an invalid transaction writes nothing).
fn xr_seq_tx(s: u64, b: u64, j: u64, r: u64) -> u64 {
    let kind = xr_f(b, j, XF_KIND);
    let snd = xr_f(b, j, XF_SND);
    let rcp = xr_f(b, j, XF_RCP);
    let pay = snd;
    if kind == XK_SPON {
        pay = xr_f(b, j, XF_PAY);
    }
    let ftk = xr_f(b, j, XF_FTK);
    let ttk = xr_f(b, j, XF_TTK);
    let amt = xr_f(b, j, XF_AMT);
    let gl = xr_f(b, j, XF_GL);
    let h = xr_f(b, j, XF_HASH);
    let vb = xr_f(b, j, XF_VB);
    if snd >= XR_MA || rcp >= XR_MA || pay >= XR_MA || ftk >= XR_MT || ttk >= XR_MT || h >= XR_MH || h == 0 || amt > XR_VMAX {
        rt_fatal(XR_BAD);
        return 0;
    }
    xr_last_mark = 0;
    let inv = xr_static_pre(b, j);
    if inv != 0 {
        xr_res_set(r, j, 0, 0, 0, xr_res_gas(r, 0), inv);
        return 0;
    }
    let price = xr_price(b, j);
    let maxw = xr_spend(gl, xr_f(b, j, XF_MAXF));
    let coll = xr_spend(gl, price);
    // hd_ftf_resolve / hd_fee_check: the payer's balance covers gl * max fee
    let pb = xr_bal_get(s, ftk, pay);
    if pb < maxw {
        xr_res_set(r, j, 0, 0, 0, xr_res_gas(r, 0), 31);
        return 0;
    }
    // valid_before present, then the expiring nonce's window
    inv = xr_static_post(b, j);
    if inv != 0 {
        if inv == 17 {
            xr_last_mark = 3;
        }
        xr_res_set(r, j, 0, 0, 0, xr_res_gas(r, 0), inv);
        return 0;
    }
    // the nonce
    if kind == XK_TWOD {
        let nn = xr_n2d_get(s, snd);
        if nn != xr_f(b, j, XF_NONCE) {
            xr_res_set(r, j, 0, 0, 0, xr_res_gas(r, 0), 18);
            return 0;
        }
        xr_n2d_set(s, snd, xr_add(nn, 1));
    } else {
        let m = xr_mark_check(s, h, xr_ptr_get(s));
        if m != 0 {
            xr_last_mark = m;
            if m == 6 {
                xr_s_live = wadd(xr_s_live, 1);
            }
            xr_res_set(r, j, 0, 0, 0, xr_res_gas(r, 0), 17);
            return 0;
        }
        xr_mark_apply(s, h, vb);
    }
    // hd_ftf_pre: the payer less coll, the fee manager plus coll (coll <=
    // maxw <= the balance, unchanged since the check)
    xr_bal_set(s, ftk, pay, xr_sub(pb, coll));
    xr_fm_set(s, ftk, xr_add(xr_fm_get(s, ftk), coll));
    // the call
    let wt = ftk == ttk;
    let fw = wt && pay == snd;
    let cf = xr_bal_get(s, ttk, snd);
    let of = cf;
    if fw {
        of = xr_add(cf, coll);
    }
    let self = rcp == snd;
    let tw = wt && rcp == pay;
    let ct = xr_bal_get(s, ttk, rcp);
    let ot = ct;
    if tw && self == 0 {
        ot = xr_add(ct, coll);
    }
    xr_call(wt, fw, tw, self, of, cf, ot, ct, amt, xr_cred_get(s, ttk), xr_sub(gl, XR_INTR));
    let st = xr_c_st;
    let oog = 0;
    if st == 0 && xr_c_used == xr_sub(gl, XR_INTR) {
        oog = 1;
    }
    let used = xr_tx_used(gl, oog);
    if st == 1 {
        xr_bal_set(s, ttk, snd, xr_sub(cf, amt));
        xr_bal_set(s, ttk, rcp, xr_add(xr_bal_get(s, ttk, rcp), amt));
        let cr = xr_add(xr_cred_get(s, ttk), xr_c_mint);
        xr_cred_set(s, ttk, xr_sub(cr, xr_c_burn));
        xr_s_mint = wadd(xr_s_mint, xr_c_mint);
        xr_s_burn = wadd(xr_s_burn, xr_c_burn);
        xr_res_bloom(r, xr_bit(ttk, snd, rcp));
    }
    // hd_ftf_post: the refund back to the payer (the fee manager less it;
    // an underflow writes nothing), then collected_fees += actual
    let actual = xr_spend(used, price);
    let rf = xr_sub(coll, actual);
    if rf != 0 {
        let fmb = xr_fm_get(s, ftk);
        if fmb >= rf {
            xr_fm_set(s, ftk, fmb - rf);
        }
        xr_bal_set(s, ftk, pay, xr_add(xr_bal_get(s, ftk, pay), rf));
    }
    if actual != 0 {
        xr_col_add(s, xr_cb, ftk, actual);
    }
    xr_res_bloom(r, xr_bit(ftk, pay, XR_MA));
    xr_res_set(r, j, 1, st, used, xr_res_gas(r, used), 0);
    return used;
}

// Block b on state c, the result in state d and result slot r.
fn xr_seq_block(c: u64, d: u64, b: u64, r: u64) -> u64 {
    let n = xr_len(b);
    xr_copy(d, c);
    xr_res_begin(r, n);
    let j = 0;
    while j < n && j < XR_MN fuel XR_MN {
        xr_seq_tx(d, b, j, r);
        j = j + 1;
    }
    return 0;
}

// ---- the parallel model ---------------------------------------------------------
// The parallel segment: the leading hot transactions of block b.
fn xr_segment(b: u64) -> u64 {
    let n = xr_len(b);
    let j = 0;
    while j < n && j < XR_MN && xr_f(b, j, XF_KIND) == XK_HOT fuel XR_MN {
        j = j + 1;
    }
    return j;
}

// Per segment position: the ring slot it marks, the old entry there in the
// committed state, its flag (0: none), and the phase A outputs its sender's
// shard writes (status, gas used, coll, actual, credit mints and burns).
var xr_pslot: [u64; 64];
var xr_pold: [u64; 64];
var xr_pf: [u64; 64];
var xr_ast: [u64; 64];
var xr_agas: [u64; 64];
var xr_acoll: [u64; 64];
var xr_aact: [u64; 64];
var xr_amint: [u64; 64];
var xr_aburn: [u64; 64];
// Phase A's debits: [shard][token][account], each shard its own accounts.
var xr_dk: [u64; 2048];
// XR_M_CREDITS: every transfer credit of the segment, [token][account].
var xr_cin: [u64; 256];

fn xr_dk_get(k: u64, t: u64, a: u64) -> u64 {
    if k >= XR_MK || t >= XR_MT || a >= XR_MA {
        rt_fatal(XR_BAD);
        return 0;
    }
    return xr_dk[(k * XR_MT + t) * XR_MA + a];
}

fn xr_dk_add(k: u64, t: u64, a: u64, v: u64) -> u64 {
    if k >= XR_MK || t >= XR_MT || a >= XR_MA {
        rt_fatal(XR_BAD);
        return 0;
    }
    let i = (k * XR_MT + t) * XR_MA + a;
    xr_dk[i] = xr_add(xr_dk[i], v);
    return 0;
}

fn xr_cin_get(t: u64, a: u64) -> u64 {
    if t >= XR_MT || a >= XR_MA {
        rt_fatal(XR_BAD);
        return 0;
    }
    return xr_cin[t * XR_MA + a];
}

// Position j's flag (0: none).
fn xr_pget(j: u64) -> u64 {
    if j >= XR_MN {
        rt_fatal(XR_BAD);
        return 0;
    }
    return xr_pf[j];
}

// Flags position j with reason f unless it is flagged already.
fn xr_pflag(j: u64, f: u64) -> u64 {
    if j >= XR_MN {
        rt_fatal(XR_BAD);
        return 0;
    }
    if xr_pf[j] == 0 {
        xr_pf[j] = f;
    }
    return 0;
}

// The plan: a pure function of the block and the committed ring, which any
// shard can compute alone. Position j marks slot (ptr + j) mod the ring
// size; past the ring's size the segment would overwrite its own entries
// (still live: valid_before > now), so it is flagged.
fn xr_par_plan(c: u64, b: u64, n: u64, mutant: u64) -> u64 {
    if xr_rs == 0 || xr_rs > XR_MR || n > XR_MN {
        rt_fatal(XR_BAD);
        return 0;
    }
    let p = xr_ptr_get(c);
    if p >= xr_rs {
        rt_fatal(XR_BAD);
        return 0;
    }
    let j = 0;
    while j < XR_MN fuel XR_MN {
        xr_pf[j] = 0;
        xr_pslot[j] = 0;
        xr_pold[j] = 0;
        xr_ast[j] = 0;
        xr_agas[j] = 0;
        xr_acoll[j] = 0;
        xr_aact[j] = 0;
        xr_amint[j] = 0;
        xr_aburn[j] = 0;
        j = j + 1;
    }
    let q = p;
    j = 0;
    while j < n && j < XR_MN fuel XR_MN {
        xr_pslot[j] = q;
        xr_pold[j] = xr_ring_get(c, q);
        q = q + 1;
        if q >= xr_rs {
            q = 0;
        }
        j = j + 1;
    }
    if mutant == XR_M_NONCE {
        return 0;
    }
    // in-segment conflicts, flagged at the later position: a position past
    // the ring's size, a hash an earlier position marks, and an old entry
    // an earlier position inserted (sequentially still live there: 6). An
    // eviction before the insert of the same hash is no conflict: the
    // merge applies every eviction before every insert.
    j = 0;
    while j < n && j < XR_MN fuel XR_MN {
        if j >= xr_rs {
            xr_pflag(j, XR_F_WRAP);
        }
        let h = xr_f(b, j, XF_HASH);
        let old = xr_pold[j];
        let i = 0;
        while i < j fuel XR_MN {
            let hi = xr_f(b, i, XF_HASH);
            if hi == h {
                xr_pflag(j, XR_F_DUP);
            }
            if old != 0 && hi == old {
                xr_pflag(j, XR_F_EVICT);
            }
            i = i + 1;
        }
        j = j + 1;
    }
    return 0;
}

// The credits each account receives from the segment's transfers
// (XR_M_CREDITS only: what a debit check that counts credits would add).
fn xr_par_cin(b: u64, n: u64) -> u64 {
    let i = 0;
    while i < XR_TA fuel XR_TA {
        xr_cin[i] = 0;
        i = i + 1;
    }
    let j = 0;
    while j < n && j < XR_MN fuel XR_MN {
        let t = xr_f(b, j, XF_TTK);
        let a = xr_f(b, j, XF_RCP);
        if t >= XR_MT || a >= XR_MA {
            rt_fatal(XR_BAD);
            return 0;
        }
        xr_cin[t * XR_MA + a] = xr_add(xr_cin[t * XR_MA + a], xr_f(b, j, XF_AMT));
        j = j + 1;
    }
    return 0;
}

// The committed balance v less debits dd, 0 when they exceed it (only a
// mutant's debits can: every debit phase A counts passed this bound).
fn xr_bound(v: u64, dd: u64) -> u64 {
    if dd > v {
        xr_merr = wadd(xr_merr, 1);
        return 0;
    }
    return v - dd;
}

// Phase A for segment position j, sender owned by shard k.
fn xr_par_tx(c: u64, b: u64, j: u64, k: u64, mutant: u64) -> u64 {
    let snd = xr_f(b, j, XF_SND);
    let rcp = xr_f(b, j, XF_RCP);
    let ftk = xr_f(b, j, XF_FTK);
    let ttk = xr_f(b, j, XF_TTK);
    let amt = xr_f(b, j, XF_AMT);
    let gl = xr_f(b, j, XF_GL);
    let h = xr_f(b, j, XF_HASH);
    if snd >= XR_MA || rcp >= XR_MA || ftk >= XR_MT || ttk >= XR_MT || h >= XR_MH || h == 0 || amt > XR_VMAX || j >= XR_MN {
        rt_fatal(XR_BAD);
        return 0;
    }
    if xr_static(b, j) != 0 {
        xr_pflag(j, XR_F_STATIC);
        return 0;
    }
    // the nonce at its planned slot, against the committed seen and ring
    if xr_mark_check(c, h, xr_pslot[j]) != 0 {
        if xr_seen_get(c, h) > xr_now {
            xr_pflag(j, XR_F_SEEN);
        } else {
            xr_pflag(j, XR_F_OLD);
        }
        return 0;
    }
    let price = xr_price(b, j);
    let maxw = xr_spend(gl, xr_f(b, j, XF_MAXF));
    let coll = xr_spend(gl, price);
    // the fee check against committed - own debits
    let lf = xr_bound(xr_bal_get(c, ftk, snd), xr_dk_get(k, ftk, snd));
    if mutant == XR_M_CREDITS {
        lf = xr_add(lf, xr_cin_get(ftk, snd));
    }
    if lf < maxw {
        xr_pflag(j, XR_F_FEE);
        return 0;
    }
    // the transfer against committed - own debits (less this coll when the
    // fee token is the transfer's)
    let wt = ftk == ttk;
    let of = xr_bound(xr_bal_get(c, ttk, snd), xr_dk_get(k, ttk, snd));
    if mutant == XR_M_CREDITS {
        of = xr_add(of, xr_cin_get(ttk, snd));
    }
    let cf = of;
    if wt {
        cf = xr_sub(of, coll);
    }
    if cf < amt {
        xr_pflag(j, XR_F_AMT);
        return 0;
    }
    let self = rcp == snd;
    let ct = xr_bal_get(c, ttk, rcp);
    if mutant != XR_M_NOZERO && amt != 0 {
        // the gas of both SSTOREs and TIP-1060 depend on which balances are
        // 0: the sender's may reach 0 only when this bound does
        if cf - amt == 0 {
            xr_pflag(j, XR_F_ZS);
            return 0;
        }
        // the recipient's committed balance must be nonzero (the merge then
        // checks no debit in the block can bring it to 0)
        if self == 0 && ct == 0 {
            xr_pflag(j, XR_F_ZR);
            return 0;
        }
    }
    xr_call(wt, wt, 0, self, of, cf, ct, ct, amt, xr_cred_get(c, ttk), xr_sub(gl, XR_INTR));
    let oog = 0;
    if xr_c_st == 0 && xr_c_used == xr_sub(gl, XR_INTR) {
        oog = 1;
    }
    let used = xr_tx_used(gl, oog);
    let actual = xr_spend(used, price);
    xr_dk_add(k, ftk, snd, coll);
    if xr_c_st == 1 {
        xr_dk_add(k, ttk, snd, amt);
    }
    xr_ast[j] = xr_c_st;
    xr_agas[j] = used;
    xr_acoll[j] = coll;
    xr_aact[j] = actual;
    xr_amint[j] = xr_c_mint;
    xr_aburn[j] = xr_c_burn;
    return 0;
}

// Phase A, shard k of nk: its senders' segment transactions in block order
// against the committed state c (read only) less the shard's own earlier
// debits, every same-block credit ignored. Writes only its own debit rows
// and its own transactions' phase A outputs.
fn xr_par_shard(c: u64, b: u64, n: u64, k: u64, nk: u64, mutant: u64) -> u64 {
    if nk == 0 || nk > XR_MK || k >= nk {
        rt_fatal(XR_BAD);
        return 0;
    }
    let i = 0;
    while i < XR_TA fuel XR_TA {
        xr_dk[k * XR_TA + i] = 0;
        i = i + 1;
    }
    let j = 0;
    while j < n && j < XR_MN fuel XR_MN {
        let snd = xr_f(b, j, XF_SND);
        if snd % nk == k {
            xr_par_tx(c, b, j, k, mutant);
        }
        j = j + 1;
    }
    return 0;
}

// Account a's debits in token t over the whole segment (its shard's row).
fn xr_dtot(nk: u64, t: u64, a: u64) -> u64 {
    if nk == 0 || nk > XR_MK {
        rt_fatal(XR_BAD);
        return 0;
    }
    return xr_dk_get(a % nk, t, a);
}

// The merge: debits, credits, fees and nonce writes as commutative deltas,
// owner shard by owner shard (in reverse, to show the order is free); the
// receipts' cumulative gas as a prefix sum and the bloom as an OR.
fn xr_par_merge(c: u64, d: u64, b: u64, n: u64, nk: u64, r: u64, mutant: u64) -> u64 {
    if nk == 0 || nk > XR_MK || n > XR_MN || xr_rs == 0 || xr_rs > XR_MR {
        rt_fatal(XR_BAD);
        return 0;
    }
    xr_copy(d, c);
    xr_res_begin(r, xr_len(b));
    let kk = nk;
    while kk > 0 fuel XR_MK {
        let k = kk - 1;
        // the shard's accounts less their debits
        let t = 0;
        while t < XR_MT fuel XR_MT {
            let a = 0;
            while a < XR_MA fuel XR_MA {
                if a % nk == k {
                    let v = xr_bal_get(d, t, a);
                    let dd = xr_dk_get(k, t, a);
                    let nv = 0;
                    if dd > v {
                        xr_merr = wadd(xr_merr, 1);
                    } else {
                        nv = v - dd;
                    }
                    xr_bal_set(d, t, a, nv);
                }
                a = a + 1;
            }
            t = t + 1;
        }
        // then the credits to them: transfers and fee refunds
        let j = 0;
        while j < n && j < XR_MN fuel XR_MN {
            let rcp = xr_f(b, j, XF_RCP);
            let snd = xr_f(b, j, XF_SND);
            let ttk = xr_f(b, j, XF_TTK);
            let ftk = xr_f(b, j, XF_FTK);
            if xr_ast[j] == 1 && rcp % nk == k {
                xr_bal_set(d, ttk, rcp, xr_add(xr_bal_get(d, ttk, rcp), xr_f(b, j, XF_AMT)));
            }
            if snd % nk == k {
                let rf = xr_sub(xr_acoll[j], xr_aact[j]);
                xr_bal_set(d, ftk, snd, xr_add(xr_bal_get(d, ftk, snd), rf));
            }
            j = j + 1;
        }
        kk = kk - 1;
    }
    // fees: the fee manager keeps coll - refund = actual, collected_fees
    // gains actual; credit counters (no change unless XR_M_NOZERO)
    let j = 0;
    while j < n && j < XR_MN fuel XR_MN {
        let ftk = xr_f(b, j, XF_FTK);
        let ttk = xr_f(b, j, XF_TTK);
        let act = xr_aact[j];
        xr_fm_set(d, ftk, xr_add(xr_fm_get(d, ftk), act));
        if act != 0 {
            xr_col_add(d, xr_cb, ftk, act);
        }
        let cr = xr_add(xr_cred_get(d, ttk), xr_amint[j]);
        let bu = xr_aburn[j];
        let nc = 0;
        if bu > cr {
            xr_merr = wadd(xr_merr, 1);
        } else {
            nc = cr - bu;
        }
        xr_cred_set(d, ttk, nc);
        j = j + 1;
    }
    // the nonce: every eviction, then every insert (XR_M_ORDER: the other
    // way round), the ring slots and the pointer
    let pass = 0;
    while pass < 2 fuel 2 {
        j = 0;
        while j < n && j < XR_MN fuel XR_MN {
            let ins = pass == 1;
            if mutant == XR_M_ORDER {
                ins = pass == 0;
            }
            if ins {
                let h = xr_f(b, j, XF_HASH);
                xr_seen_set(d, h, xr_f(b, j, XF_VB));
                xr_ring_set(d, xr_pslot[j], h);
            } else if xr_pold[j] != 0 {
                xr_seen_set(d, xr_pold[j], 0);
            }
            j = j + 1;
        }
        pass = pass + 1;
    }
    let p = xr_add(xr_ptr_get(c), n) % xr_rs;
    xr_ptr_set(d, p);
    // receipts
    j = 0;
    while j < n && j < XR_MN fuel XR_MN {
        let g = xr_agas[j];
        xr_res_set(r, j, 1, xr_ast[j], g, xr_res_gas(r, g), 0);
        let snd = xr_f(b, j, XF_SND);
        if xr_ast[j] == 1 {
            xr_res_bloom(r, xr_bit(xr_f(b, j, XF_TTK), snd, xr_f(b, j, XF_RCP)));
        }
        xr_res_bloom(r, xr_bit(xr_f(b, j, XF_FTK), snd, XR_MA));
        j = j + 1;
    }
    return 0;
}

// Block b on committed state c with nk shards: the merged state in d, the
// results in slot r. Returns the number of flagged positions (0: the
// parallel result is the block's); xr_pf holds each position's reason.
var xr_pn: u64;                      // the last run's segment length

fn xr_par_block(c: u64, d: u64, b: u64, nk: u64, r: u64, mutant: u64) -> u64 {
    let n = xr_segment(b);
    xr_pn = n;
    xr_par_plan(c, b, n, mutant);
    if mutant == XR_M_CREDITS {
        xr_par_cin(b, n);
    }
    // phase A: the shards, which share only c and the block
    let k = 0;
    while k < nk && k < XR_MK fuel XR_MK {
        xr_par_shard(c, b, n, k, nk, mutant);
        k = k + 1;
    }
    // the merge's check: a credited recipient whose committed balance its
    // own debits in the block could bring to 0
    let j = 0;
    while j < n && j < XR_MN fuel XR_MN {
        let rcp = xr_f(b, j, XF_RCP);
        let ttk = xr_f(b, j, XF_TTK);
        if mutant != XR_M_NOZERO && xr_pf[j] == 0 && rcp != xr_f(b, j, XF_SND) && xr_f(b, j, XF_AMT) != 0 {
            if xr_bal_get(c, ttk, rcp) <= xr_dtot(nk, ttk, rcp) {
                xr_pflag(j, XR_F_ZR);
            }
        }
        j = j + 1;
    }
    let nf = 0;
    j = 0;
    while j < n && j < XR_MN fuel XR_MN {
        if xr_pf[j] != 0 {
            nf = wadd(nf, 1);
        }
        j = j + 1;
    }
    if nf != 0 {
        return nf;
    }
    xr_par_merge(c, d, b, n, nk, r, mutant);
    // the serial segment, in order, on the merged state
    let m = xr_len(b);
    j = n;
    while j < m && j < XR_MN fuel XR_MN {
        xr_seq_tx(d, b, j, r);
        j = j + 1;
    }
    return 0;
}

// ---- the verifier and the builder ------------------------------------------------
// The verifier: the parallel result, or on any flag the sequential one.
// Returns the parallel model's flag count.
fn xr_verify(c: u64, d: u64, b: u64, nk: u64, r: u64, mutant: u64) -> u64 {
    let nf = xr_par_block(c, d, b, nk, r, mutant);
    if nf != 0 {
        xr_seq_block(c, d, b, r);
    }
    return nf;
}

// Keeps the transactions of block b whose keep flag xr_keep[j] is 1, in
// order: the new length.
var xr_keep: [u64; 64];

fn xr_compact(b: u64) -> u64 {
    let m = xr_len(b);
    let w = 0;
    let j = 0;
    while j < m && j < XR_MN fuel XR_MN {
        if xr_keep[j] == 1 {
            if w < j {
                xr_txcopy(b, w, b, j);
            }
            if w < XR_MN {
                w = w + 1;
            }
        }
        j = j + 1;
    }
    xr_setlen(b, w);
    return w;
}

// The builder: block bo from the candidates in block bm, hot transactions
// first (in their order), then the general ones. Flagged hot transactions
// go to block bd (deferred, XF_DEF + 1) until the parallel model flags
// none; those deferred twice already or invalid on their own fields, and
// the serial transactions the sequential run then finds invalid (they
// change nothing), are dropped. Uses state d
// and result slot r as scratch. Returns the transactions deferred.
var xr_bdrop: u64;                   // dropped by the last build

fn xr_build(c: u64, d: u64, bm: u64, bo: u64, bd: u64, nk: u64, r: u64, mutant: u64) -> u64 {
    let n = xr_len(bm);
    xr_setlen(bo, 0);
    xr_setlen(bd, 0);
    xr_bdrop = 0;
    let pass = 0;
    while pass < 2 fuel 2 {
        let j = 0;
        while j < n && j < XR_MN fuel XR_MN {
            let hot = xr_f(bm, j, XF_KIND) == XK_HOT;
            if hot == (pass == 0) {
                xr_append(bo, bm, j);
            }
            j = j + 1;
        }
        pass = pass + 1;
    }
    let nd = 0;
    let it = 0;
    while it <= XR_MN fuel 65 {
        it = it + 1;
        let nf = xr_par_block(c, d, bo, nk, r, mutant);
        if nf == 0 {
            break;
        }
        // keep the unflagged, defer or drop the flagged
        let m = xr_len(bo);
        let j = 0;
        while j < m && j < XR_MN fuel XR_MN {
            xr_keep[j] = 1;
            if xr_pf[j] != 0 {
                xr_keep[j] = 0;
                let dc = xr_f(bo, j, XF_DEF);
                if xr_pf[j] != XR_F_STATIC && dc < 2 && xr_append(bd, bo, j) == 1 {
                    let nb = xr_len(bd);
                    if nb > 0 {
                        xr_fset(bd, nb - 1, XF_DEF, dc + 1);
                    }
                    nd = wadd(nd, 1);
                } else {
                    xr_bdrop = wadd(xr_bdrop, 1);
                }
            }
            j = j + 1;
        }
        xr_compact(bo);
    }
    // the serial segment's invalid transactions are dropped (an invalid
    // one in the parallel segment would be the model's fault: it stays,
    // for the caller's checks to find)
    xr_seq_block(c, d, bo, r);
    let seg = xr_segment(bo);
    let m = xr_len(bo);
    let j = 0;
    while j < m && j < XR_MN fuel XR_MN {
        xr_keep[j] = 1;
        if j >= seg && xr_res_v(r, j) == 0 {
            xr_keep[j] = 0;
            xr_bdrop = wadd(xr_bdrop, 1);
        }
        j = j + 1;
    }
    xr_compact(bo);
    return nd;
}

// ---- digest ------------------------------------------------------------------------
// FNV-1a over every cell of state s and the results of slot r.
fn xr_digest(s: u64, r: u64) -> u64 {
    if s >= XR_NS || r >= XR_NR {
        rt_fatal(XR_BAD);
        return 0;
    }
    let h = 14695981039346656037;
    let i = 0;
    while i < XR_TA fuel XR_TA {
        h = xr_mix(h, xr_bal[s * XR_TA + i]);
        i = i + 1;
    }
    i = 0;
    while i < XR_MT fuel 4 {
        h = xr_mix(h, xr_fm[s * XR_MT + i]);
        h = xr_mix(h, xr_cred[s * XR_MT + i]);
        i = i + 1;
    }
    i = 0;
    while i < XR_CT fuel XR_CT {
        h = xr_mix(h, xr_col[s * XR_CT + i]);
        i = i + 1;
    }
    i = 0;
    while i < XR_MH fuel XR_MH {
        h = xr_mix(h, xr_seen[s * XR_MH + i]);
        i = i + 1;
    }
    i = 0;
    while i < XR_MR fuel XR_MR {
        h = xr_mix(h, xr_ring[s * XR_MR + i]);
        h = xr_mix(h, xr_n2d[s * XR_MA + i]);
        i = i + 1;
    }
    h = xr_mix(h, xr_ptr[s]);
    let n = xr_res_n(r);
    h = xr_mix(h, n);
    let j = 0;
    while j < n && j < XR_MN fuel XR_MN {
        h = xr_mix(h, xr_res(r, j, 0));
        h = xr_mix(h, xr_res(r, j, 1));
        h = xr_mix(h, xr_res(r, j, 2));
        h = xr_mix(h, xr_res(r, j, 3));
        j = j + 1;
    }
    h = xr_mix(h, xr_rbloom[r]);
    h = xr_mix(h, xr_rgas[r]);
    return h;
}
