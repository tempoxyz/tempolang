// xe_kprop: the xe engine's serial kernel (src-tl/xe/xe_kern.tl, xe_batch
// one record at a time) against the sequential model (src-tl/xe/xe_ref.tl
// xr_seq_tx, checked equal to xr_seq_block) on src-tl/xe/xe_adv.tl's
// adversarial blocks: two independent derivations of the TIP-20 transfer,
// its fee and the expiring nonce from node/handler.tl hd_aa and
// node/handler_ft.tl's lanes, compared transaction by transaction.
//
// Chains of XK_PER blocks from seeds 0x6b70000 + i (xa_world, then xa_env
// and xa_block per block on the committed state, which then takes the
// model's result). Before each block the model's committed world is
// translated into the kernel's state:
//   accounts   model account a (and the fee manager, a = 64) -> kernel
//              index (a * 32771 + off) mod 2^21, off drawn per chain
//   tokens     a permutation of the 4 token ids, drawn per chain
//   balances   u64 -> the u128 cell's low word (high word 0)
//   prices     the model's units are 1e9 of the kernel's: the model rounds
//              gas * price / 1e3 up, the kernel gas * price' / 1e12 with
//              price' = price * 1e9, which is the same number exactly
//   time       the block's now -> XK_NOW; t -> XK_NOW + f(t - now), f the
//              identity at or below 0, d * (300 / window) up to the model's
//              window (2, 3, 6 or 12 s; all divide 300) and 300 + (d -
//              window) past it: every comparison either side makes
//              (valid_before <= now, valid_before - now > window, seen >
//              now) keeps its answer, and the map is one to one, so seen
//              values compare exactly; 0 stays 0
//   hashes     hash id h -> 32 bytes whose first word puts its seen cell
//              home at one of the 8 last or 8 first cells of the table (h
//              mod 16, so probe runs wrap the table's end) with a 42-bit
//              tag shared by every 128th id (h mod 128): tag collisions
//              that only the ring's full hash tells apart
//   ring       the model's ring of R slots (16 to 64) is the kernel's R
//              slots from its pointer on: model slot (p0 + k) mod R ->
//              kernel slot (base + k) mod 3,000,000, base the kernel's
//              pointer, drawn per block, half the time within R + 4 of
//              3,000,000 so the window and the pointer wrap there; every
//              live seen entry's hash is in the model's ring, so each
//              becomes a kernel cell pointing at its slot
//   fees       collected_fees[coinbase][t] -> the kernel's per-token
//              collected word; the fee manager's balance per token -> its
//              index's cells
//   intrinsic  the model's static 35,000 and floor 23,720 go in the record
//   general    a sponsored or 2D-nonce transaction (XK_SPON, XK_TWOD) is
//              a record with an admission flag: the kernel must answer
//              XE_SLOW
// and, drawn per block from the driver's own PRNG (the generator's stream
// is untouched), facts only the kernel has, which make transactions leave
// its shape: one validator token (only it XC_FEE; otherwise every token
// is, which is what the model assumes: it has no validator token and
// never routes through the AMM), a transfer token without XC_PLAIN, a
// recipient with a receive policy (XF_POLICY), an account with XF_SLOW.
//
// Per transaction: the kernel's status against the handler's outcome as
// the model computes it (valid: XE_OK or XE_REVERT by its status; invalid:
// by hd_inv, 1 XE_INV_PRICE, 2 and 10 XE_INV_GAS, 4 and 16 and the
// window's 17 XE_INV_TIME, 31 XE_INV_FEE, 17 for a live hash
// XE_INV_REPLAY, 17 for a live ring slot XE_INV_RING); with XE_OK or
// XE_REVERT its gas used and fee charged; its write set (the nonce entry:
// slot, expiry, hash, the evicted hash; each balance entry's token, index
// and value); and the cells it can touch (both accounts' and the fee
// manager's balances in every token, collected fees, the pointer, the ring
// slot and seen cell it marked). XE_SLOW is right exactly when the
// transaction is outside the kernel's shape: general, a self-transfer, a
// fee token without XC_FEE or a sender with XF_SLOW, a transfer token
// without XC_PLAIN or a flagged recipient, or (valid in the model) a
// TIP-1060 credit step (a balance to or from 0), an out-of-gas, or less
// gas left than the call's plus the lane's margin (4,401); XE_SLOW on any
// other transaction is a mismatch, and on a XE_SLOW the model's effects
// are copied into the kernel's state (the generic path's stand-in). Per
// block: every balance cell, collected fees, the ring window, every hash
// id's seen value and the live cell count, the pointer, xe_close's write
// set, and the model's transaction-by-transaction run against
// xr_seq_block's digest of the same block.
//
// Skipped by construction: a block stops before the model's ring would
// reuse a slot (its (R + 1)th mark), since the kernel's ring of 3,000,000
// slots cannot; and at the first mismatch. The rest of the block is not
// run (both sides stop there) and the model's state so far is committed.
//
// Known kernel deviations (counted, not failures unless STRICT has their
// bit): bit 1, a transaction with no valid_before is rejected as
// XE_INV_TIME before the fee check, while hd_aa checks the fee first
// (handler.tl:2693) and valid_before == 0 after (inv 16, 2723), so with
// too little balance the handler's reason is 31; bit 2, a gas limit below
// intrinsic is rejected as XE_INV_GAS before now >= valid_before, while
// hd_aa raises inv 4 (2304) before inv 10 (2525).
//
//   xe_kprop [BLOCKS [STRICT [MULTI]]]   BLOCKS 2000 by default; STRICT a
//       mask of the known deviations to count as mismatches (0); MULTI 1
//       (the default) gives half the generator's invalid-field
//       transactions a second defect (xe_adv.tl xa_multi)
//
// Prints a count summary; exits 1 on a mismatch (each printed with its
// seed, block, transaction and the two answers), 3 when the only ones are
// known deviations STRICT counts, 2 when a case the test relies on never
// occurred (BLOCKS >= 2000).

const XK_PER = 20;                   // blocks per chain
const XK_C = 0;                      // model states: committed (xa_* reads state 0)
const XK_S = 1;                      //   the run, transaction by transaction
const XK_Q = 2;                      //   xr_seq_block's run of the same block
const XK_B = 0;                      // the block
const XK_R1 = 0;                     // result slots: the run
const XK_R2 = 1;                     //   xr_seq_block's
const XK_NOW = 1800000000;           // the kernel's now
const XK_PS = 1000000000;            // kernel price units per model unit
const XK_AM = 32771;                 // account index stride (odd: one to one mod 2^21)
const XK_FMA = 64;                   // the fee manager's number in the index map
const XK_SLO = 8388544;              // XE_SCAP - 64: this test's hashes' seen cells lie in
const XK_SHI = 512;                  // [XK_SLO, XE_SCAP) and [0, XK_SHI)

// mismatch kinds
const XK_M_CLASS = 1;                // the status differs from the handler's
const XK_M_SLOW = 2;                 // XE_SLOW on a transaction in the kernel's shape
const XK_M_GAS = 3;
const XK_M_FEE = 4;
const XK_M_CELL = 5;                 // a cell the transaction can touch
const XK_M_WS = 6;                   // the write set
const XK_M_BAL = 7;                  // block end: a balance cell
const XK_M_RING = 8;                 // the ring window or pointer
const XK_M_SEEN = 9;                 // block end: a seen value or the live cell count
const XK_M_CLOSE = 10;               // xe_close's write set
const XK_M_SEQ = 11;                 // the run differs from xr_seq_block
const XK_M_XLATE = 12;               // a model state the translation cannot express
const XK_M_K1 = 13;                  // known: no valid_before rejected before the fee check
const XK_M_K2 = 14;                  // known: intrinsic gas checked before the expiry
const XK_M_N = 15;

// counters
const XK_N_BLK = 0;                  // blocks
const XK_N_TX = 1;                   // transactions compared
const XK_N_TRR = 2;                  // blocks stopped before a ring slot's reuse
const XK_N_TRT = 3;                  // transactions those stops left out
const XK_N_SYNC = 4;                 // XE_SLOW: the model's effects copied
const XK_N_EVK = 5;                  // kernel evictions (write sets with the evicted hash)
const XK_N_WRAP = 6;                 // blocks whose pointer crossed 3,000,000
const XK_N_ACC = 7;                  // transactions the kernel ran (not XE_SLOW, valid)
const XK_N_SEQ = 8;                  // blocks checked against xr_seq_block
const XK_N_TOL = 9;                  // known deviations seen (tolerated)
const XK_N_KST = 10;                 // + status: the kernel's statuses (9)
const XK_N_WHY = 20;                 // + reason: why XE_SLOW was right (10)
const XK_N_CASE = 32;                // + case: transactions per generator case (14)
const XK_N_CRUN = 48;                // + case: of them the kernel ran (not XE_SLOW)
const XK_N_MIS = 64;                 // + kind: mismatches (15)
const XK_NC = 80;

var xk_c: [u64; 80];
var xk_lab: [u8; 768] = "xe_kprop blocks= strict= multi= txs= kernel_ran= synced_slow= mismatches= tolerated= statuses: ok= revert= inv_price= inv_gas= inv_time= inv_fee= inv_replay= inv_ring= slow= slow_why: general= self= fee_token= sender_flag= xfer_token= recipient_flag= credit= oog= margin= ring: evictions= wrap_blocks= stops= stopped_txs= seq_block_checks= cases: ran: mismatch_kinds: MISMATCH kind= seed=0x block= tx= id= case= handler= kernel= gas_m= gas_k= fee_m= fee_k= COVERAGE ";
const XK_LABN = 768;

var xk_prn: u64;                     // mismatches printed
var xk_strict: u64;
var xk_seed: u64;
var xk_blk: u64;
var xk_rng: u64;
var xk_aoff: u64;                    // the account index map's offset
var xk_paoff: u64;                   // the previous chain's
var xk_have: u64;                    // 1 once a block was installed
var xk_perm: [u64; 4];               // model token -> kernel token
var xk_iperm: [u64; 4];              // kernel token -> model token
var xk_salt: [u64; 4];
var xk_base: u64;                    // the kernel's pointer at the block's start
var xk_pbase: u64;                   // the previous block's
var xk_prs: u64;                     // the previous block's ring size
var xk_p0: u64;                      // the model's pointer at the block's start
var xk_rs: u64;                      // the model's ring size
var xk_marks: u64;                   // marks so far in the block
var xk_cfg: [u64; 4];                // per model token: XC_* bits
var xk_fl: [u64; 64];                // per model account: XF_* bits
var xk_recs: [u8; 65536];            // XE_RECS2: one record at a time at the front
var xk_ws: [u8; 49152];              // XE_WSB
var xk_hb: [u8; 64];                 // a hash's 32 bytes
var xk_et: [u64; 4];                 // a write set's expected balance entries: token
var xk_ea: [u64; 4];                 //   and account

fn xk_inc(k: u64, v: u64) -> u64 {
    if k < XK_NC {
        xk_c[k] = wadd(xk_c[k], v);
    }
    return 0;
}

fn xk_get(k: u64) -> u64 {
    if k < XK_NC {
        return xk_c[k];
    }
    return 0;
}

// Word k of xk_lab.
fn xk_word(k: u64) -> u64 {
    let w = 0;
    let i = 0;
    while i < XK_LABN fuel XK_LABN {
        let ch = xk_lab[i];
        if ch == 0 {
            return 0;
        }
        if ch == ' ' {
            if w == k {
                return 0;
            }
            w = wadd(w, 1);
        } else if w == k {
            put(ch);
        }
        i = i + 1;
    }
    return 0;
}

// " word=value" (the word ends in '=').
fn xk_kv(k: u64, v: u64) -> u64 {
    put(' ');
    xk_word(k);
    put_num(v);
    return 0;
}

fn xk_hex(v: u64) -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        let d = (v >> (60 - 4 * i)) & 15;
        if d < 10 {
            put('0' + d);
        } else {
            put('a' + d - 10);
        }
        i = i + 1;
    }
    return 0;
}

// The decimal at argument i, or d when absent or not a number.
fn xk_arg(i: u64, d: u64) -> u64 {
    if argc() <= i {
        return d;
    }
    let p = sys_argv(i);
    let v = 0;
    let k = 0;
    while k < 18 && k < sys_n fuel 18 {
        let c = load8(p + k);
        if c < '0' || c > '9' || v > 100000000000000 {
            return d;
        }
        v = v * 10 + (c - '0');
        k = k + 1;
    }
    return v;
}

fn xk_next() -> u64 {
    xk_rng = wadd(xk_rng, 0x9e3779b97f4a7c15);
    let z = xk_rng;
    z = wmul(z ^ (z >> 30), 0xbf58476d1ce4e5b9);
    z = wmul(z ^ (z >> 27), 0x94d049bb133111eb);
    return z ^ (z >> 31);
}

fn xk_below(n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    return xk_next() % n;
}

// ---- mismatches ------------------------------------------------------------------
var xk_dh: u64;                      // the last transaction's handler status
var xk_dk: u64;                      //   and the kernel's
var xk_dgm: u64;                     //   gas and fee, model and kernel
var xk_dgk: u64;
var xk_dfm: u64;
var xk_dfk: u64;

// A mismatch of kind at transaction j (XR_MN: the block); ws, x and y say
// which check and what the two sides gave. 1 when it counts (a known
// deviation outside STRICT is tolerated: 0).
fn xk_bad(kind: u64, j: u64, ws: u64, x: u64, y: u64) -> u64 {
    let counts = 1;
    if (kind == XK_M_K1 && (xk_strict & 1) == 0) || (kind == XK_M_K2 && (xk_strict & 2) == 0) {
        counts = 0;
        xk_inc(XK_N_TOL, 1);
    }
    xk_inc(XK_N_MIS + kind, 1);
    if counts == 0 || xk_prn >= 12 {
        return counts;
    }
    xk_prn = wadd(xk_prn, 1);
    xk_word(38);
    xk_kv(39, kind);
    put(' ');
    xk_word(40);
    xk_hex(xk_seed);
    xk_kv(41, xk_blk);
    xk_kv(42, j);
    if j < XR_MN {
        xk_kv(43, xr_f(XK_B, j, XF_ID));
        xk_kv(44, xr_f(XK_B, j, XF_CASE));
        xk_kv(45, xk_dh);
        xk_kv(46, xk_dk);
        xk_kv(47, xk_dgm);
        xk_kv(48, xk_dgk);
        xk_kv(49, xk_dfm);
        xk_kv(50, xk_dfk);
    }
    put(' ');
    put_num(ws);
    put(' ');
    put_num(x);
    put(' ');
    put_num(y);
    put('\n');
    flush();
    return counts;
}

// ---- the translation -----------------------------------------------------------
// Model account a's kernel index under offset off.
fn xk_ix(a: u64, off: u64) -> u64 {
    return wadd(wmul(a, XK_AM), off) % XE_MAXA;
}

fn xk_tk(t: u64) -> u64 {
    return xk_perm[t & 3] & 3;
}

// The kernel's time for model time t in this block.
fn xk_t(t: u64) -> u64 {
    if t == 0 {
        return 0;
    }
    let w = xr_mexp;
    if w == 0 || w > 300 || 300 % w != 0 || xr_now > XK_NOW {
        rt_fatal(XR_BAD);
        return 0;
    }
    if t <= xr_now {
        return XK_NOW - (xr_now - t);
    }
    let d = t - xr_now;
    if d > XR_VMAX {
        rt_fatal(XR_BAD);
        return 0;
    }
    if d <= w {
        return XK_NOW + d * (300 / w);
    }
    return XK_NOW + 300 + (d - w);
}

// Hash id h's 32 bytes at p (all zero for 0).
@span(p, 32) fn xk_hash(p: u64, h: u64) -> u64 {
    if h == 0 {
        store64(p, 0);
        store64(p + 8, 0);
        store64(p + 16, 0);
        store64(p + 24, 0);
        return 0;
    }
    let home = (XE_SCAP - 8 + (h & 15)) & XE_SMASK;
    store64(p, (home << 22) | (((h >> 4) & 7) << 45) | ((wmul(h, 2654435761) ^ xk_salt[0]) & 4194303));
    store64(p + 8, (h & 65535) | ((xk_salt[1] & 0xffffffffffff) << 16));
    store64(p + 16, xk_salt[2]);
    store64(p + 24, h ^ xk_salt[3]);
    return 0;
}

// The kernel's balance cell word (hi 0 low, 1 high) of model account a in
// model token t.
@span(m, XE_BYTES) fn xk_kb(m: u64, t: u64, a: u64, hi: u64) -> u64 {
    let tok = xk_tk(t);
    let i = xk_ix(a, xk_aoff);
    if tok >= XE_NTOK || i >= XE_MAXA {
        rt_fatal(XR_BAD);
        return 0;
    }
    return load64(m + XE_COLB * tok + 16 * i + 8 * (hi & 1));
}

@span(m, XE_BYTES) fn xk_ksb(m: u64, t: u64, a: u64, v: u64) -> u64 {
    let tok = xk_tk(t);
    let i = xk_ix(a, xk_aoff);
    if tok >= XE_NTOK || i >= XE_MAXA {
        rt_fatal(XR_BAD);
        return 0;
    }
    store64(m + XE_COLB * tok + 16 * i, v);
    store64(m + XE_COLB * tok + 16 * i + 8, 0);
    return 0;
}

// Account a's cells (every token) and flags under offset off, zeroed.
@span(m, XE_BYTES) fn xk_kzero(m: u64, a: u64, off: u64) -> u64 {
    let i = xk_ix(a, off);
    if i >= XE_MAXA {
        rt_fatal(XR_BAD);
        return 0;
    }
    let tok = 0;
    while tok < XE_NTOK fuel XE_NTOK {
        store64(m + XE_COLB * tok + 16 * i, 0);
        store64(m + XE_COLB * tok + 16 * i + 8, 0);
        tok = tok + 1;
    }
    store8(m + XE_FLG + i, 0);
    return 0;
}

@span(m, XE_BYTES) fn xk_kflag(m: u64, a: u64, v: u64) -> u64 {
    let i = xk_ix(a, xk_aoff);
    if i >= XE_MAXA {
        rt_fatal(XR_BAD);
        return 0;
    }
    store8(m + XE_FLG + i, v & 255);
    return 0;
}

@span(m, XE_BYTES) fn xk_misc(m: u64, o: u64) -> u64 {
    if o > 1024 {
        rt_fatal(XR_BAD);
        return 0;
    }
    return load64(m + XE_MISC + o);
}

@span(m, XE_BYTES) fn xk_mset(m: u64, o: u64, v: u64) -> u64 {
    if o > 1024 {
        rt_fatal(XR_BAD);
        return 0;
    }
    store64(m + XE_MISC + o, v);
    return 0;
}

// The kernel's collected fees (low word; hi 1: high word) of model token t.
@span(m, XE_BYTES) fn xk_kcoll(m: u64, t: u64, hi: u64) -> u64 {
    return xk_misc(m, XM_COLL + 16 * xk_tk(t) + 8 * (hi & 1));
}

// collected_fees[c][t] of model state s.
fn xk_col(s: u64, c: u64, t: u64) -> u64 {
    if s >= XR_NS || c >= XR_MC || t >= XR_MT {
        rt_fatal(XR_BAD);
        return 0;
    }
    return xr_col[(s * XR_MC + c) * XR_MT + t];
}

// The model's ring slot k past its block-start pointer.
fn xk_mslot(k: u64) -> u64 {
    let rs = xk_rs;
    if rs == 0 {
        rt_fatal(XR_BAD);
        return 0;
    }
    return wadd(xk_p0, k) % rs;
}

// The kernel's ring slot k past its block-start pointer.
fn xk_slot(k: u64) -> u64 {
    return wadd(xk_base, k) % XE_RN;
}

// Kernel ring slot q holds hash id h: 1.
@span(m, XE_BYTES) fn xk_ring_is(m: u64, q: u64, h: u64) -> u64 {
    if q >= XE_RN {
        rt_fatal(XR_BAD);
        return 0;
    }
    let hb = bufaddr(xk_hb);
    xk_hash(hb, h);
    return xe_eq32(m + XE_RING + 32 * q, hb);
}

// Kernel ring slot q takes hash id h's bytes.
@span(m, XE_BYTES) fn xk_ring_put(m: u64, q: u64, h: u64) -> u64 {
    if q >= XE_RN {
        rt_fatal(XR_BAD);
        return 0;
    }
    xk_hash(m + XE_RING + 32 * q, h);
    return 0;
}

// The kernel's seen value of hash id h (0 absent).
@span(m, XE_BYTES) fn xk_kseen(m: u64, h: u64) -> u64 {
    let hb = bufaddr(xk_hb);
    xk_hash(hb, h);
    let c = xe_seen_find(m, hb);
    if c == 0 || c > XE_SCAP {
        return 0;
    }
    return load64(m + XE_SEEN + 16 * (c - 1) + 8);
}

// Seen cells [lo, hi) zeroed (count 0) or the live ones counted (1).
@total @span(m, XE_BYTES) fn xk_cells(m: u64, lo: u64, hi: u64, count: u64) -> u64 {
    if hi > XE_SCAP || lo > hi {
        rt_fatal(XR_BAD);
        return 0;
    }
    let n = 0;
    let i = lo;
    while i < hi fuel XE_SCAP {
        let c = m + XE_SEEN + 16 * (i & XE_SMASK);
        if count == 1 {
            if load64(c + 8) != 0 {
                n = wadd(n, 1);
            }
        } else {
            store64(c, 0);
            store64(c + 8, 0);
        }
        i = i + 1;
    }
    return n;
}

// The block's kernel state from model state XK_C: the previous block's
// cells cleared, then balances, flags, the misc words, the ring window
// and its seen cells. 0, or 1 when the translation fails (a mismatch).
@span(m, XE_BYTES) fn xk_install(m: u64) -> u64 {
    if xk_have == 1 {
        let a = 0;
        while a <= XK_FMA fuel 65 {
            xk_kzero(m, a, xk_paoff);
            a = a + 1;
        }
        let k = 0;
        while k < xk_prs && k < XR_MR fuel XR_MR {
            xk_ring_put(m, wadd(xk_pbase, k) % XE_RN, 0);
            k = k + 1;
        }
    }
    xk_cells(m, XK_SLO, XE_SCAP, 0);
    xk_cells(m, 0, XK_SHI, 0);
    xk_have = 1;
    xk_paoff = xk_aoff;
    let a = 0;
    while a < XR_MA fuel XR_MA {
        let t = 0;
        while t < XR_MT fuel XR_MT {
            xk_ksb(m, t, a, xr_bal_get(XK_C, t, a));
            t = t + 1;
        }
        xk_kflag(m, a, xk_fl[a & 63]);
        a = a + 1;
    }
    let t = 0;
    while t < XR_MT fuel XR_MT {
        xk_ksb(m, t, XK_FMA, xr_fm_get(XK_C, t));
        t = t + 1;
    }
    xk_kflag(m, XK_FMA, XF_SLOW);
    // the misc words
    xk_mset(m, XM_PTR, xk_base);
    xk_mset(m, XM_NOW, XK_NOW);
    xk_mset(m, XM_BASEFEE, wmul(xr_bf, XK_PS));
    xk_mset(m, XM_GASLIM, xr_bgl);
    xk_mset(m, XM_FM, xk_ix(XK_FMA, xk_aoff));
    xk_mset(m, XM_PARTS, XP_FEE | XP_XFER | XP_NONCE);
    t = 0;
    while t < XR_MT fuel XR_MT {
        let kt = xk_tk(t);
        xk_mset(m, XM_CFG + 8 * kt, xk_cfg[t & 3]);
        xk_mset(m, XM_COLL + 16 * kt, xk_col(XK_C, xr_cb, t));
        xk_mset(m, XM_COLL + 16 * kt + 8, 0);
        t = t + 1;
    }
    let st = 0;
    while st < XE_NSTAT fuel XE_NSTAT {
        xk_mset(m, XM_STAT + 8 * st, 0);
        st = st + 1;
    }
    // the ring window and the seen cells of its hashes
    let rs = xk_rs;
    if rs == 0 || rs > XR_MR || xk_p0 >= rs {
        rt_fatal(XR_BAD);
        return 1;
    }
    let k = 0;
    while k < rs && k < XR_MR fuel XR_MR {
        let h = xr_ring_get(XK_C, xk_mslot(k));
        let q = xk_slot(k);
        xk_ring_put(m, q, h);
        if h != 0 && h < XR_MH && q < XE_RN {
            let sv = xr_seen_get(XK_C, h);
            if sv != 0 {
                xe_seen_put(m, m + XE_RING + 32 * q, q, xk_t(sv));
            }
        }
        k = k + 1;
    }
    xk_pbase = xk_base;
    xk_prs = rs;
    // every live seen entry's hash must be in the window
    let h = 1;
    while h < XR_MH fuel XR_MH {
        let sv = xr_seen_get(XK_C, h);
        if xk_kseen(m, h) != xk_t(sv) {
            return xk_bad(XK_M_XLATE, XR_MN, 1, h, sv);
        }
        h = h + 1;
    }
    return 0;
}

// Transaction j of block XK_B as a kernel record at r.
@span(r, XE_REC) fn xk_rec(r: u64, j: u64) -> u64 {
    let kind = xr_f(XK_B, j, XF_KIND);
    let fl = 0;
    if kind != XK_HOT {
        fl = 1;                      // sponsored or a 2D nonce: past the kernel's shape
    }
    let gl = xr_f(XK_B, j, XF_GL);
    let maxf = xr_f(XK_B, j, XF_MAXF);
    let prio = xr_f(XK_B, j, XF_PRIO);
    if maxf >= XR_PMAX || prio >= XR_PMAX {
        rt_fatal(XR_BAD);
        return 0;
    }
    store64(r, xk_ix(xr_f(XK_B, j, XF_SND), xk_aoff) | (xk_ix(xr_f(XK_B, j, XF_RCP), xk_aoff) << 32));
    store64(r + 8, xk_tk(xr_f(XK_B, j, XF_TTK)) | (xk_tk(xr_f(XK_B, j, XF_FTK)) << 8) | (fl << 16));
    store64(r + 16, xr_f(XK_B, j, XF_AMT));
    store64(r + 24, 0);
    store64(r + 32, gl);
    store64(r + 40, maxf * XK_PS);
    store64(r + 48, prio * XK_PS);
    store64(r + 56, xk_t(xr_f(XK_B, j, XF_VB)));
    store64(r + 64, XR_INTR);
    store64(r + 72, XR_FLOOR);
    xk_hash(r + 80, xr_f(XK_B, j, XF_HASH) & 1023);
    store64(r + 112, 0);
    store64(r + 120, 0);
    return 0;
}

// ---- one transaction ---------------------------------------------------------------
// The handler's outcome of the model's last xr_seq_tx (row j of XK_R1) as
// a kernel status.
fn xk_handler(j: u64) -> u64 {
    if xr_res(XK_R1, j, 0) == 1 {
        if xr_res(XK_R1, j, 1) == 1 {
            return XE_OK;
        }
        return XE_REVERT;
    }
    let inv = xr_res(XK_R1, j, 4);
    if inv == 1 {
        return XE_INV_PRICE;
    }
    if inv == 2 || inv == 10 {
        return XE_INV_GAS;
    }
    if inv == 4 || inv == 16 {
        return XE_INV_TIME;
    }
    if inv == 31 {
        return XE_INV_FEE;
    }
    if inv == 17 {
        if xr_last_mark == 4 {
            return XE_INV_REPLAY;
        }
        if xr_last_mark == 6 {
            return XE_INV_RING;
        }
        return XE_INV_TIME;          // the window
    }
    return XE_SLOW;                  // a general transaction's own checks (12, 18)
}

// Why transaction j is outside the kernel's shape, as an XK_N_WHY
// reason (0: inside). Reads the model's last xr_seq_tx.
fn xk_oos(j: u64) -> u64 {
    let kind = xr_f(XK_B, j, XF_KIND);
    let snd = xr_f(XK_B, j, XF_SND);
    let rcp = xr_f(XK_B, j, XF_RCP);
    let ftk = xr_f(XK_B, j, XF_FTK) & 3;
    let ttk = xr_f(XK_B, j, XF_TTK) & 3;
    if kind != XK_HOT {
        return 1;
    }
    if snd == rcp {
        return 2;
    }
    if (xk_cfg[ftk] & XC_FEE) == 0 {
        return 3;
    }
    if (xk_fl[snd & 63] & (XF_SLOW | XF_WIDE)) != 0 {
        return 4;
    }
    if (xk_cfg[ttk] & XC_PLAIN) == 0 {
        return 5;
    }
    if xk_fl[rcp & 63] != 0 {
        return 6;
    }
    if xr_res(XK_R1, j, 0) == 1 {
        let rem = xr_sub(xr_f(XK_B, j, XF_GL), XR_INTR);
        if xr_c_cw == 1 {
            return 7;                // a TIP-1060 credit step
        }
        if xr_c_st == 0 && xr_c_used == rem {
            return 8;                // out of gas
        }
        if rem < xr_add(xr_c_used, XE_MARGIN) {
            return 9;                // less than the lane's margin left
        }
    }
    return 0;
}

// The model's balance of account a (XK_FMA: the fee manager) in token t,
// state s, against the kernel's cell: 1 equal.
@span(m, XE_BYTES) fn xk_beq(m: u64, s: u64, t: u64, a: u64) -> u64 {
    if xk_kb(m, t, a, 1) != 0 {
        return 0;
    }
    if a == XK_FMA {
        return xk_kb(m, t, a, 0) == xr_fm_get(s, t);
    }
    return xk_kb(m, t, a, 0) == xr_bal_get(s, t, a);
}

// The cells transaction j can touch, model state XK_S against the kernel:
// 0, or which differs (1 balances, 2 collected fees, 3 pointer, 4 ring
// slot, 5 seen) with xk_cx the account or token.
var xk_cx: u64;

@span(m, XE_BYTES) fn xk_touched(m: u64, j: u64, marked: u64) -> u64 {
    let snd = xr_f(XK_B, j, XF_SND);
    let rcp = xr_f(XK_B, j, XF_RCP);
    let pay = xr_f(XK_B, j, XF_PAY);
    let t = 0;
    while t < XR_MT fuel XR_MT {
        if xk_beq(m, XK_S, t, snd) == 0 {
            xk_cx = snd;
            return 1;
        }
        if xk_beq(m, XK_S, t, rcp) == 0 {
            xk_cx = rcp;
            return 1;
        }
        if xk_beq(m, XK_S, t, pay) == 0 {
            xk_cx = pay;
            return 1;
        }
        if xk_beq(m, XK_S, t, XK_FMA) == 0 {
            xk_cx = XK_FMA;
            return 1;
        }
        if xk_kcoll(m, t, 0) != xk_col(XK_S, xr_cb, t) || xk_kcoll(m, t, 1) != 0 {
            xk_cx = t;
            return 2;
        }
        t = t + 1;
    }
    if xk_misc(m, XM_PTR) != xk_slot(xk_marks) || xr_ptr_get(XK_S) != xk_mslot(xk_marks) {
        return 3;
    }
    if marked == 1 {
        let h = xr_f(XK_B, j, XF_HASH);
        if xk_ring_is(m, xk_slot(wsub(xk_marks, 1)), h) == 0 {
            return 4;
        }
        if xk_kseen(m, h) != xk_t(xr_seen_get(XK_S, h)) {
            return 5;
        }
    }
    return 0;
}

// The kernel's write set for transaction j (status st, wo bytes), which
// marked kernel slot q evicting model hash old: 0 when it is exactly the
// nonce entry and the balance entries the outcome writes, with the
// model's values; else which part differs.
@span(m, XE_BYTES) fn xk_wscheck(m: u64, j: u64, st: u64, wo: u64, q: u64, old: u64) -> u64 {
    let w = bufaddr(xk_ws);
    let h = xr_f(XK_B, j, XF_HASH);
    let snd = xr_f(XK_B, j, XF_SND);
    let rcp = xr_f(XK_B, j, XF_RCP);
    let ftk = xr_f(XK_B, j, XF_FTK);
    let ttk = xr_f(XK_B, j, XF_TTK);
    let ev = 0;
    if old != 0 {
        ev = 1;
    }
    if q >= XE_RN || load64(w) != (XW_NONCE | (ev << 8) | (q << 32)) || load64(w + 8) != xk_t(xr_f(XK_B, j, XF_VB)) {
        return 1;
    }
    let hb = bufaddr(xk_hb);
    xk_hash(hb, h & 1023);
    if xe_eq32(w + 32, hb) == 0 {
        return 2;
    }
    let o = 64;
    if ev == 1 {
        xk_hash(hb, old & 1023);
        if xe_eq32(w + 64, hb) == 0 {
            return 3;
        }
        o = 96;
    }
    // the balance entries: (token, account) in the kernel's order
    let n = 0;
    if st == XE_OK {
        if ftk != ttk {
            xk_et[0] = ttk;
            xk_ea[0] = snd;
            n = 1;
        }
        xk_et[n & 3] = ttk;
        xk_ea[n & 3] = rcp;
        n = n + 1;
    }
    xk_et[n & 3] = ftk;
    xk_ea[n & 3] = snd;
    n = n + 1;
    if wo != o + 32 * n {
        return 4;
    }
    let i = 0;
    while i < n && i < 3 fuel 3 {
        let e = w + o + 32 * i;
        let a = xk_ea[i];
        let t = xk_et[i];
        if load64(e) != (XW_BAL | (xk_tk(t) << 8) | (xk_ix(a, xk_aoff) << 32)) {
            return 5;
        }
        if load64(e + 8) != xr_bal_get(XK_S, t, a) || load64(e + 16) != 0 || load64(e + 24) != 0 {
            return 6;
        }
        i = i + 1;
    }
    return 0;
}

// The generic path's stand-in after a XE_SLOW: the model's effects of
// transaction j copied into the kernel's cells (balances, fee manager,
// collected fees; with marked its nonce mark, as hd_ftn_mark writes it).
@span(m, XE_BYTES) fn xk_sync(m: u64, j: u64, marked: u64) -> u64 {
    let snd = xr_f(XK_B, j, XF_SND);
    let rcp = xr_f(XK_B, j, XF_RCP);
    let pay = xr_f(XK_B, j, XF_PAY);
    let t = 0;
    while t < XR_MT fuel XR_MT {
        xk_ksb(m, t, snd, xr_bal_get(XK_S, t, snd));
        xk_ksb(m, t, rcp, xr_bal_get(XK_S, t, rcp));
        xk_ksb(m, t, pay, xr_bal_get(XK_S, t, pay));
        xk_ksb(m, t, XK_FMA, xr_fm_get(XK_S, t));
        xk_mset(m, XM_COLL + 16 * xk_tk(t), xk_col(XK_S, xr_cb, t));
        t = t + 1;
    }
    if marked == 0 {
        return 0;
    }
    let q = xk_misc(m, XM_PTR);
    if q >= XE_RN {
        rt_fatal(XR_BAD);
        return 0;
    }
    let ring = m + XE_RING + 32 * q;
    if xe_zero32(ring) == 0 {
        let oc = xe_seen_find(m, ring);
        if oc != 0 && oc <= XE_SCAP {
            xe_seen_del(m, oc - 1);
        }
    }
    xk_hash(ring, xr_f(XK_B, j, XF_HASH) & 1023);
    xe_seen_put(m, ring, q, xk_t(xr_f(XK_B, j, XF_VB)));
    let np = q + 1;
    if np >= XE_RN {
        np = 0;
    }
    xk_mset(m, XM_PTR, np);
    return 0;
}

// Transaction j through the kernel and the model, compared: 0, or 1 at a
// mismatch that counts (the block stops there).
@span(m, XE_BYTES) fn xk_tx(m: u64, j: u64) -> u64 {
    let r = bufaddr(xk_recs);
    xk_rec(r, j);
    let w = bufaddr(xk_ws);
    let q = xk_misc(m, XM_PTR);
    let old = xr_ring_get(XK_S, xk_mslot(xk_marks));
    let wo = xe_batch(m, r, 1, 1, w, 0);
    let ks = load64(r + 112) & 255;
    let kg = load64(r + 112) >> 8;
    let kf = load64(r + 120);
    let p0 = xr_ptr_get(XK_S);
    xr_seq_tx(XK_S, XK_B, j, XK_R1);
    let marked = 0;
    if xr_ptr_get(XK_S) != p0 {
        marked = 1;
        xk_marks = wadd(xk_marks, 1);
    }
    let cs = xr_f(XK_B, j, XF_CASE) & 15;
    xk_inc(XK_N_TX, 1);
    xk_inc(XK_N_CASE + cs, 1);
    xk_inc(XK_N_KST + xr_min(ks, 9), 1);
    let hs = xk_handler(j);
    let valid = xr_res(XK_R1, j, 0);
    let mg = xr_res(XK_R1, j, 2);
    let mf = 0;
    if valid == 1 {
        mf = xr_spend(mg, xr_price(XK_B, j));
    }
    xk_dh = hs;
    xk_dk = ks;
    xk_dgm = mg;
    xk_dgk = kg;
    xk_dfm = mf;
    xk_dfk = kf;
    if ks == XE_SLOW {
        let why = xk_oos(j);
        if wo != 0 {
            return xk_bad(XK_M_WS, j, 7, wo, 0);
        }
        if why == 0 {
            return xk_bad(XK_M_SLOW, j, 0, 0, 0);
        }
        xk_inc(XK_N_WHY + why, 1);
        xk_inc(XK_N_SYNC, 1);
        xk_sync(m, j, marked);
    } else {
        xk_inc(XK_N_CRUN + cs, 1);
        if ks != hs {
            let vb = xr_f(XK_B, j, XF_VB);
            let gl = xr_f(XK_B, j, XF_GL);
            if ks == XE_INV_TIME && hs == XE_INV_FEE && vb == 0 {
                return xk_bad(XK_M_K1, j, 0, 0, 0);
            }
            if ks == XE_INV_GAS && hs == XE_INV_TIME && gl < XR_INTR && vb != 0 && xr_now >= vb {
                return xk_bad(XK_M_K2, j, 0, 0, 0);
            }
            return xk_bad(XK_M_CLASS, j, 0, 0, 0);
        }
        if valid == 1 {
            xk_inc(XK_N_ACC, 1);
            if kg != mg {
                return xk_bad(XK_M_GAS, j, 0, 0, 0);
            }
            if kf != mf {
                return xk_bad(XK_M_FEE, j, 0, 0, 0);
            }
            if marked == 0 {
                return xk_bad(XK_M_RING, j, 1, q, marked);
            }
            if old != 0 {
                xk_inc(XK_N_EVK, 1);
            }
            let wk = xk_wscheck(m, j, ks, wo, q, old);
            if wk != 0 {
                return xk_bad(XK_M_WS, j, wk, wo, old);
            }
        } else if wo != 0 || marked == 1 {
            return xk_bad(XK_M_WS, j, 8, wo, marked);
        }
    }
    let tc = xk_touched(m, j, marked);
    if tc != 0 {
        return xk_bad(XK_M_CELL, j, tc, xk_cx, 0);
    }
    return 0;
}

// ---- the block -------------------------------------------------------------------
// The kernel's state against model state XK_S at the block's end: 0, or
// 1 at a mismatch that counts.
@span(m, XE_BYTES) fn xk_endcheck(m: u64) -> u64 {
    let a = 0;
    while a < XR_MA fuel XR_MA {
        let t = 0;
        while t < XR_MT fuel XR_MT {
            if xk_beq(m, XK_S, t, a) == 0 {
                return xk_bad(XK_M_BAL, XR_MN, 1, a, t);
            }
            t = t + 1;
        }
        a = a + 1;
    }
    let t = 0;
    while t < XR_MT fuel XR_MT {
        if xk_beq(m, XK_S, t, XK_FMA) == 0 {
            return xk_bad(XK_M_BAL, XR_MN, 2, XK_FMA, t);
        }
        t = t + 1;
    }
    // the ring window and the pointer
    let rs = xk_rs;
    let k = 0;
    while k < rs && k < XR_MR fuel XR_MR {
        let h = xr_ring_get(XK_S, xk_mslot(k));
        if xk_ring_is(m, xk_slot(k), h) == 0 {
            return xk_bad(XK_M_RING, XR_MN, 2, k, h);
        }
        k = k + 1;
    }
    if xk_misc(m, XM_PTR) != xk_slot(xk_marks) {
        return xk_bad(XK_M_RING, XR_MN, 3, xk_misc(m, XM_PTR), xk_slot(xk_marks));
    }
    if wadd(xk_base, xk_marks) >= XE_RN {
        xk_inc(XK_N_WRAP, 1);
    }
    // every hash id's seen value, and no other live cell
    let live = 0;
    let h = 1;
    while h < XR_MH fuel XR_MH {
        let sv = xr_seen_get(XK_S, h);
        let kv = xk_kseen(m, h);
        if kv != xk_t(sv) {
            return xk_bad(XK_M_SEEN, XR_MN, 1, h, kv);
        }
        if sv != 0 {
            live = wadd(live, 1);
        }
        h = h + 1;
    }
    let kl = wadd(xk_cells(m, XK_SLO, XE_SCAP, 1), xk_cells(m, 0, XK_SHI, 1));
    if kl != live {
        return xk_bad(XK_M_SEEN, XR_MN, 2, live, kl);
    }
    // xe_close: per fee token the fee manager's balance and collected
    // fees, then the pointer
    let w = bufaddr(xk_ws);
    let cw = xe_close(m, w, 0);
    let o = 0;
    let kt = 0;
    while kt < XE_NTOK fuel XE_NTOK {
        let t = xk_iperm[kt] & 3;
        if (xk_cfg[t] & XC_FEE) != 0 {
            if o > 192 {
                rt_fatal(XR_BAD);
                return 1;
            }
            if load64(w + o) != (XW_BAL | (kt << 8) | (xk_ix(XK_FMA, xk_aoff) << 32)) || load64(w + o + 8) != xr_fm_get(XK_S, t) || load64(w + o + 16) != 0 {
                return xk_bad(XK_M_CLOSE, XR_MN, 1, kt, load64(w + o + 8));
            }
            if load64(w + o + 32) != (XW_COLL | (kt << 8)) || load64(w + o + 40) != xk_col(XK_S, xr_cb, t) || load64(w + o + 48) != 0 {
                return xk_bad(XK_M_CLOSE, XR_MN, 2, kt, load64(w + o + 40));
            }
            o = o + 64;
        }
        kt = kt + 1;
    }
    if o > 256 {
        rt_fatal(XR_BAD);
        return 1;
    }
    if cw != o + 32 || load64(w + o) != XW_PTR || load64(w + o + 8) != xk_slot(xk_marks) {
        return xk_bad(XK_M_CLOSE, XR_MN, 3, cw, o);
    }
    return 0;
}

// The block's kernel-only facts and its ring placement.
fn xk_draw() -> u64 {
    let t = 0;
    while t < XR_MT fuel XR_MT {
        xk_cfg[t] = XC_PLAIN | XC_FEE;
        t = t + 1;
    }
    let a = 0;
    while a < XR_MA fuel XR_MA {
        xk_fl[a] = 0;
        a = a + 1;
    }
    if xk_below(100) < 30 {
        // one validator token: the others' fees would route through the AMM
        let v = xk_below(xr_nt);
        t = 0;
        while t < XR_MT fuel XR_MT {
            if t != v {
                xk_cfg[t] = XC_PLAIN;
            }
            t = t + 1;
        }
    }
    if xk_below(100) < 20 {
        let u = xk_below(xr_nt) & 3;
        xk_cfg[u] = xk_cfg[u] & XC_FEE;
    }
    if xk_below(100) < 25 {
        xk_fl[xk_below(xr_na) & 63] = XF_POLICY;
    }
    if xk_below(100) < 15 {
        xk_fl[xk_below(xr_na) & 63] = XF_SLOW;
    }
    xk_rs = xr_rs;
    xk_p0 = xr_ptr_get(XK_C);
    if xk_below(2) == 0 {
        xk_base = XE_RN - 1 - xk_below(wadd(xk_rs, 4)) % 68;
    } else {
        xk_base = xk_below(XE_RN);
    }
    return 0;
}

// One block (generated into XK_B on committed state XK_C): 0, or 1 when a
// mismatch counts.
@span(m, XE_BYTES) fn xk_block(m: u64) -> u64 {
    xk_draw();
    if xk_install(m) != 0 {
        return 1;
    }
    let n = xr_len(XK_B);
    xr_copy(XK_S, XK_C);
    xr_res_begin(XK_R1, n);
    xk_marks = 0;
    let bad = 0;
    let np = n;                      // transactions run
    let j = 0;
    while j < n && j < XR_MN fuel XR_MN {
        if np == n {
            if xk_marks >= xk_rs {
                // the model's ring would reuse a slot, the kernel's cannot
                xk_inc(XK_N_TRR, 1);
                xk_inc(XK_N_TRT, wsub(n, j));
                np = j;
            } else if xk_tx(m, j) != 0 {
                bad = 1;
                np = j + 1;
            }
        }
        j = j + 1;
    }
    if bad == 0 && xk_endcheck(m) != 0 {
        bad = 1;
    }
    // the transactions run, against xr_seq_block on the same prefix
    xr_setlen(XK_B, np);
    xr_seq_block(XK_C, XK_Q, XK_B, XK_R2);
    xr_rn[XK_R1] = xr_len(XK_B);
    xk_inc(XK_N_SEQ, 1);
    if xr_digest(XK_S, XK_R1) != xr_digest(XK_Q, XK_R2) {
        xk_bad(XK_M_SEQ, XR_MN, 1, np, 0);
        bad = 1;
    }
    xr_copy(XK_C, XK_S);
    return bad;
}

// A chain's translation choices.
fn xk_chain(seed: u64) -> u64 {
    xk_rng = wmul(seed, 0x2545f4914f6cdd1d);
    xk_aoff = xk_below(XE_MAXA);
    let t = 0;
    while t < 4 fuel 4 {
        xk_perm[t] = t;
        xk_salt[t] = xk_next();
        t = t + 1;
    }
    t = 3;
    while t > 0 fuel 4 {
        let u = xk_below(t + 1) & 3;
        let x = xk_perm[t & 3];
        xk_perm[t & 3] = xk_perm[u];
        xk_perm[u] = x;
        t = t - 1;
    }
    t = 0;
    while t < 4 fuel 4 {
        xk_iperm[xk_perm[t] & 3] = t;
        t = t + 1;
    }
    return 0;
}

// Mismatches that count.
fn xk_mis() -> u64 {
    let n = 0;
    let k = 1;
    while k < XK_M_N fuel XK_M_N {
        let v = xk_get(XK_N_MIS + k);
        if (k == XK_M_K1 && (xk_strict & 1) == 0) || (k == XK_M_K2 && (xk_strict & 2) == 0) {
            v = 0;
        }
        n = wadd(n, v);
        k = k + 1;
    }
    return n;
}

fn xk_summary(nb: u64, multi: u64) -> u64 {
    xk_word(0);
    xk_kv(1, nb);
    xk_kv(2, xk_strict);
    xk_kv(3, multi);
    xk_kv(4, xk_get(XK_N_TX));
    xk_kv(5, xk_get(XK_N_ACC));
    xk_kv(6, xk_get(XK_N_SYNC));
    xk_kv(7, xk_mis());
    xk_kv(8, xk_get(XK_N_TOL));
    put('\n');
    xk_word(9);
    let s = 0;
    while s < XE_NSTAT fuel XE_NSTAT {
        xk_kv(10 + s, xk_get(XK_N_KST + s));
        s = s + 1;
    }
    put('\n');
    xk_word(19);
    let y = 1;
    while y < 10 fuel 10 {
        xk_kv(19 + y, xk_get(XK_N_WHY + y));
        y = y + 1;
    }
    put('\n');
    xk_word(29);
    xk_kv(30, xk_get(XK_N_EVK));
    xk_kv(31, xk_get(XK_N_WRAP));
    xk_kv(32, xk_get(XK_N_TRR));
    xk_kv(33, xk_get(XK_N_TRT));
    xk_kv(34, xk_get(XK_N_SEQ));
    put('\n');
    xk_word(35);
    let c = 0;
    while c < XA_NC fuel XA_NC {
        put(' ');
        put_num(xk_get(XK_N_CASE + c));
        c = c + 1;
    }
    put('\n');
    xk_word(36);
    c = 0;
    while c < XA_NC fuel XA_NC {
        put(' ');
        put_num(xk_get(XK_N_CRUN + c));
        c = c + 1;
    }
    put('\n');
    xk_word(37);
    let k = 1;
    while k < XK_M_N fuel XK_M_N {
        put(' ');
        put_num(xk_get(XK_N_MIS + k));
        k = k + 1;
    }
    put('\n');
    flush();
    return 0;
}

// The cases the comparison needs, each seen at least once: 0, or the
// number of the first missing one.
fn xk_coverage() -> u64 {
    let s = 0;
    while s < XE_NSTAT fuel XE_NSTAT {
        if xk_get(XK_N_KST + s) == 0 {
            return 1 + s;            // every kernel status
        }
        s = s + 1;
    }
    let y = 1;
    while y < 10 fuel 10 {
        if xk_get(XK_N_WHY + y) == 0 {
            return 10 + y;           // every reason for XE_SLOW
        }
        y = y + 1;
    }
    if xk_get(XK_N_EVK) == 0 || xk_get(XK_N_WRAP) == 0 || xk_get(XK_N_TRR) == 0 {
        return 21;
    }
    return 0;
}

fn main() -> u64 {
    let nb = xk_arg(1, 2000);
    xk_strict = xk_arg(2, 0);
    let multi = xk_arg(3, 1);
    xa_multi = 0;
    if multi == 1 {
        xa_multi = 1;
    }
    let m = xo_map(XE_BYTES, 0);
    let done = 0;
    let chain = 0;
    while done < nb && chain < 100000000 fuel 100000000 {
        xk_seed = wadd(0x6b70000, chain);
        xa_world(xk_seed, XK_C);
        xk_chain(xk_seed);
        let blk = 0;
        while blk < XK_PER && done < nb fuel XK_PER {
            xk_blk = blk;
            xa_env();
            xr_setlen(XK_B, 0);
            xa_block(XK_B);
            xk_block(m);
            xk_inc(XK_N_BLK, 1);
            done = done + 1;
            blk = blk + 1;
        }
        chain = chain + 1;
    }
    xk_summary(nb, multi);
    let mis = xk_mis();
    if mis != 0 {
        let known = 0;
        if (xk_strict & 1) != 0 {
            known = wadd(known, xk_get(XK_N_MIS + XK_M_K1));
        }
        if (xk_strict & 2) != 0 {
            known = wadd(known, xk_get(XK_N_MIS + XK_M_K2));
        }
        if mis == known {
            return 3;                // only the known deviations STRICT asked for
        }
        return 1;
    }
    let cv = xk_coverage();
    if cv != 0 && nb >= 2000 {
        xk_word(51);
        put(' ');
        put_num(cv);
        put('\n');
        flush();
        return 2;
    }
    return 0;
}
