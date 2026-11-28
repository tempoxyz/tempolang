// xe_kern.tl: the xe engine's serial execution kernel for the admitted
// TIP-20 transfer shape (docs/engine/xe_kernel_shape.md): one 0x76
// transaction on the expiring nonce, the payer the sender, one call
// transfer(to, amount) or transferWithMemo(to, amount, memo) into a TIP-20,
// its fee in a named USD TIP-20. It is
// node/handler_ft.tl's lanes (hd_ftf_resolve, hd_ftn_mark, hd_ftf_pre,
// hd_ftt_call, hd_ftf_post) over struct-of-arrays state instead of the
// state.tl entries: every slot is a cell found by an account index, a token
// id or the replay hash, never a keccak of its key.
//
// State (one shared mapping of XE_BYTES, mapped before any fork):
//   balances  XE_NTOK columns of XE_MAXA cells, 16 bytes each: the balance
//             of account idx in token t as a u128 (lo, hi). TIP-20 balances
//             are u256 in storage; an account any of whose balances needs
//             more than 128 bits carries XF_WIDE and takes the generic path.
//   flags     XE_MAXA bytes: XF_POLICY (a TIP-403 receive policy is set for
//             the account), XF_SLOW (the account needs the generic path: it
//             has code, a retired root key, is a precompile, a TIP-20, the
//             fee manager, a reserved or virtual address), XF_WIDE.
//   ring      XE_RN (3,000,000) 32-byte replay hashes: NonceManager's
//             expiring_nonce_ring, zero = empty.
//   seen      XE_SCAP 8-byte cells, open addressing with linear probing
//             and backward-shift deletion: expiring_nonce_seen's keys. A
//             cell is tag << 22 | (pos + 1), 0 = empty: tag the high 42
//             bits of the hash's first 8 bytes (little-endian; its low 23
//             bits are the home cell), pos the ring slot holding the whole
//             hash (every live cell's pos holds its hash: the ring slot is
//             written before the cell and the cell deleted before the slot
//             is reused). XE_RN + 1 < 2^22, so pos + 1 fits.
//   exp       XE_RN u64 expiries by ring slot: exp[pos] is the stored
//             expiring_nonce_seen value of the hash whose cell names pos
//             (unread for a slot no cell names). Read only for the replay
//             check and at eviction, never on a probe; a backward shift
//             moves cells, not expiries. A hash in two ring slots (reused
//             once its expiry passed: docs/engine/xe_parallel.md item 7)
//             has one cell, naming the newest slot: evicting either slot
//             finds it and is checked against the newest slot's expiry.
//   misc      ring pointer, block time, base fee, block gas limit, the fee
//             manager's index, the parts mask, per-token config and the fee
//             manager's collected fees per token.
//
// A transaction is a XE_REC-byte record (xe_tx's comment). The kernel does
// every check first, reading only, and writes only once the outcome is
// known: an invalid transaction or one that needs the generic path (XE_SLOW)
// leaves the state untouched, so the generic handler can run it from the
// start. No allocation per transaction; no hashing.

const XE_NTOK = 4;
const XE_MAXA = 2097152;          // accounts
const XE_COLB = 33554432;         // XE_MAXA * 16: one token's column
const XE_FLG = 134217728;         // XE_NTOK * XE_COLB
const XE_RING = 136314880;        // XE_FLG + XE_MAXA
const XE_RN = 3000000;            // ring slots from T11
const XE_SEEN = 232783872;        // XE_RING + 96468992 (XE_RN * 32 rounded up to 2 MiB)
const XE_SCAP = 8388608;          // seen cells (2^23): at most XE_RN live, load <= 0.36
const XE_SMASK = 8388607;
const XE_PMASK = 4194303;         // a cell's pos + 1 (22 bits)
const XE_EXP = 299892736;         // XE_SEEN + XE_SCAP * 8 (64 MiB)
const XE_MISC = 325058560;        // XE_EXP + 25165824 (XE_RN * 8 rounded up to 2 MiB)
const XE_BYTES = 327155712;       // XE_MISC + 2 MiB: 156 huge pages

// misc words (byte offsets from XE_MISC)
const XM_PTR = 0;                 // expiring_nonce_ring_ptr
const XM_NOW = 8;                 // block timestamp (s)
const XM_BASEFEE = 16;
const XM_GASLIM = 24;             // block gas limit
const XM_FM = 32;                 // the fee manager's account index
const XM_PARTS = 40;              // XP_* bits (all three in production)
const XM_CFG = 64;                // + 8 * t: token t's XC_* bits
const XM_COLL = 128;              // + 16 * t: collected_fees[coinbase][t], u128
const XM_STAT = 256;              // + 8 * s: transactions per status

const XC_PLAIN = 1;   // transfer: initialized, not paused, unbound in the registry, legacy policy 1 (allow all)
const XC_FEE = 2;     // fee token: a USD TIP-20, not paused, and the coinbase's validator token (no AMM)

const XF_POLICY = 1;
const XF_SLOW = 2;
const XF_WIDE = 4;

const XP_FEE = 1;
const XP_XFER = 2;
const XP_NONCE = 4;

// statuses (the record's out word, low 8 bits)
const XE_OK = 0;          // executed, the call succeeded
const XE_REVERT = 1;      // executed (nonce marked, fee charged), the call reverted: InsufficientBalance
const XE_INV_PRICE = 2;   // invalid: priority fee above max fee, or max fee below the base fee
const XE_INV_GAS = 3;     // invalid: gas limit above the block's or the cap, or below intrinsic / floor
const XE_INV_TIME = 4;    // invalid: valid_before <= now, or more than 300 s ahead
const XE_INV_FEE = 5;     // invalid: the payer's fee-token balance is below gas_limit * max_fee
const XE_INV_REPLAY = 6;  // invalid: seen[hash] > now
const XE_INV_RING = 7;    // invalid: the ring slot's hash has not expired (ring full)
const XE_SLOW = 8;        // not this kernel's case: nothing written, run the generic path
const XE_NSTAT = 9;

const XE_REC = 128;       // record bytes
const XE_WS_TX = 192;     // write-set bytes a transaction may add, at most
const XE_BATCH = 256;     // records a batch
const XE_RECS = 32768;    // XE_BATCH * XE_REC
const XE_RECS2 = 65536;   // 2 * XE_RECS: a batch and the records after it it may prefetch
const XE_WSB = 49152;     // XE_BATCH * XE_WS_TX
const XE_WSL_TX = 48960;  // XE_WSB - XE_WS_TX: the last offset a transaction may start at
const XE_WSL_E = 49120;   // XE_WSB - 32: the last entry
const XE_WSL_CL = 48832;  // XE_WSB - 320: the last offset xe_close may start at

// write-set entry kinds (32-byte entries; XW_NONCE is followed by the new
// hash, then the evicted one when bit 8 of its first word is set)
const XW_BAL = 1;         // tok << 8 | idx << 32; lo; hi; 0
const XW_NONCE = 2;       // evicted << 8 | pos << 32; expiry; 0; 0
const XW_COLL = 3;        // tok << 8; lo; hi; 0 (block close)
const XW_PTR = 4;         // 0; ring pointer; 0; 0 (block close)

const XE_SCALE = 1000000000000;   // TEMPO_GAS_PRICE_SCALING_FACTOR: gas * price / 1e12 = token units
const XE_TXCAP = 30000000;        // TEMPO_T1_TX_GAS_LIMIT_CAP
const XE_WINDOW = 300;            // MAX_EXPIRY_SECS from T11
const XE_MARGIN = 4401;           // the lane's margin: cold SLOAD 2100 + SSTORE stipend 2300 + 1
const XE_U64 = 18446744073709551615;

// The record's admission flags (word 8, bits 16 and up). Bits 4-7 of them
// (word bits 20-23) are the call's kind, as in XR's flags (src-tl/xe/
// xe_rec.tl), so the leader copies the nibble: XE_K_TRANSFER, transfer(to,
// amount) (selector 0xa9059cbb, 68 bytes of calldata; 0, a record written
// without a kind, is transfer too), or XE_K_MEMO, transferWithMemo(to,
// amount, memo) (selector 0x95777d59, 100 bytes): the same reads, writes,
// checks and order, 30 more gas of input (4 words) and, on success, its
// TransferWithMemo LOG4 after Transfer. The memo's bytes are not read
// here: no state depends on them; the receipt builder takes them
// (TransferWithMemo's third topic, the bloom) from the raw transaction.
// Any other kind, and any other admission flag (XE_RF_OTHER), is XE_SLOW.
const XE_K_SHIFT = 20;
const XE_K_TRANSFER = 1;
const XE_K_MEMO = 2;
const XE_RF_OTHER = 18446744073693757440;   // bits 16 and up but the kind's 20-23
// transferWithMemo's input words (4 x 30) and TransferWithMemo(from, to,
// amount, memo): 4 topics, 32 data bytes (375 + 4 * 375 + 8 * 32)
const XE_MEMO_IN = 120;
const XE_MEMO_LOG = 2131;

// The call's gas (node/handler_ft.tl hd_ftt_call, T12+, outside zones):
// input 90 (3 words), is_initialized's warm account read 100, the token's
// paused, the registry's token_transfer_policies[token] and the token's
// slot 7 (warm 100 each when the token is the fee token, whose lane read
// them; else cold 2100), the keychain's TLOAD 100, receive_policies[to]
// (cold 2100), balances[from] (warm when it is the fee token's payer slot)
// and its SSTORE, balances[to] (cold) and its SSTORE, and LOG3 with 32 data
// bytes (375 + 3 * 375 + 8 * 32 = 1756). transferWithMemo (XE_K_MEMO):
// input 120 (4 words) instead of 90, and after Transfer its LOG4 (2131).
@total @pre(same <= 1) fn xe_cfg_gas(same: u64) -> u64 {
    if same == 1 {
        return 300;
    }
    return 6300;
}

// SSTORE of val over cur, orig the slot's value at the transaction's start
// (EIP-2200 with Tempo's T7 table, as hd_ftt_sg): 100 when unchanged or
// already dirty, 2900 for a clean nonzero slot. (A clean zero slot is the
// 0 -> x TIP-1060 credit case: XE_SLOW before this. The refunds of that
// table are all 0 on the cases the kernel runs.)
@total @pre(eqcv <= 1 && eqoc <= 1) fn xe_sst_gas(eqcv: u64, eqoc: u64) -> u64 {
    if eqcv == 1 || eqoc == 0 {
        return 100;
    }
    return 2900;
}

// ceil(g * p / 1e12) when g * p + 1e12 - 1 fits a u64 (hd_spend's fast
// path), else XE_U64 (the caller takes the generic path).
@total fn xe_spend(g: u64, p: u64) -> u64 {
    if mulhi(g, p) != 0 {
        return XE_U64;
    }
    let x = wmul(g, p);
    if x > XE_U64 - (XE_SCALE - 1) {
        return XE_U64;
    }
    return (x + (XE_SCALE - 1)) / XE_SCALE;
}

// The 32 bytes at a and at b are equal.
@total @span(a, 32, b, 32) fn xe_eq32(a: u64, b: u64) -> u64 {
    if load64(a) != load64(b) || load64(a + 8) != load64(b + 8) || load64(a + 16) != load64(b + 16) || load64(a + 24) != load64(b + 24) {
        return 0;
    }
    return 1;
}

@total @span(a, 32) fn xe_zero32(a: u64) -> u64 {
    if (load64(a) | load64(a + 8) | load64(a + 16) | load64(a + 24)) == 0 {
        return 1;
    }
    return 0;
}

// The seen cell holding hash h (its 32 bytes at h): the cell index + 1, or
// 0 when absent.
@total @span(m, XE_BYTES, h, 32) fn xe_seen_find(m: u64, h: u64) -> u64 {
    let h0 = load64(h);
    let tag = h0 >> 22;
    let i = tag & XE_SMASK;
    let n = 0;
    while n < XE_SCAP fuel XE_SCAP {
        let cw = load64(m + XE_SEEN + 8 * i);
        if cw == 0 {
            return 0;
        }
        if (cw >> 22) == tag {
            let pos = wsub(cw & XE_PMASK, 1);
            if pos < XE_RN {
                if xe_eq32(m + XE_RING + 32 * pos, h) == 1 {
                    return i + 1;
                }
            }
        }
        i = (i + 1) & XE_SMASK;
        n = n + 1;
    }
    rt_fatal(91);                    // a full table: at most XE_RN of XE_SCAP cells are live
    return 0;
}

// The expiry of the hash seen cell i names: exp[pos], 0 for an empty cell.
@total @span(m, XE_BYTES) @pre(i < XE_SCAP) fn xe_seen_exp(m: u64, i: u64) -> u64 {
    let pos = wsub(load64(m + XE_SEEN + 8 * i) & XE_PMASK, 1);
    if pos >= XE_RN {
        return 0;
    }
    return load64(m + XE_EXP + 8 * pos);
}

// Delete seen cell i (backward shift: a later cell of the run moves into
// the hole when its home is not between the hole and it).
@total @span(m, XE_BYTES) @pre(i < XE_SCAP) fn xe_seen_del(m: u64, i: u64) -> u64 {
    let hole = i;
    let j = (i + 1) & XE_SMASK;
    let n = 0;
    while n < XE_SCAP fuel XE_SCAP {
        let cw = load64(m + XE_SEEN + 8 * j);
        if cw == 0 {
            store64(m + XE_SEEN + 8 * (hole & XE_SMASK), 0);
            return 0;
        }
        let home = (cw >> 22) & XE_SMASK;
        if (wsub(j, home) & XE_SMASK) >= (wsub(j, hole) & XE_SMASK) {
            store64(m + XE_SEEN + 8 * (hole & XE_SMASK), cw);
            hole = j;
        }
        j = (j + 1) & XE_SMASK;
        n = n + 1;
    }
    rt_fatal(91);
    return 0;
}

// seen[h] = ex (ex != 0) with its hash at ring slot pos: the existing cell
// updated to name pos (a hash reused while still in an older slot keeps
// one cell, naming the newest slot), or the first empty cell of its run
// taken; exp[pos] = ex.
@total @span(m, XE_BYTES, h, 32) @pre(pos < XE_RN) fn xe_seen_put(m: u64, h: u64, pos: u64, ex: u64) -> u64 {
    let h0 = load64(h);
    let tag = h0 >> 22;
    let i = tag & XE_SMASK;
    let n = 0;
    while n < XE_SCAP fuel XE_SCAP {
        let c = m + XE_SEEN + 8 * i;
        let cw = load64(c);
        let found = 0;
        if cw == 0 {
            found = 1;
        } else if (cw >> 22) == tag {
            let p = wsub(cw & XE_PMASK, 1);
            if p < XE_RN {
                found = xe_eq32(m + XE_RING + 32 * p, h);
            }
        }
        if found == 1 {
            store64(c, (h0 & 18446744073705357312) | (pos + 1));
            store64(m + XE_EXP + 8 * pos, ex);
            return 0;
        }
        i = (i + 1) & XE_SMASK;
        n = n + 1;
    }
    rt_fatal(91);
    return 0;
}

// ---- seen-table queries for the parallel kernel (xe_par.tl), which
// partitions the cells by home; the layout stays behind these ----

// The cell a hash whose first word is h0 probes first (its home).
@total fn xe_seen_home(h0: u64) -> u64 {
    return (h0 >> 22) & XE_SMASK;
}

// seen[h] (the expiry exp[pos] its cell names; 0 when absent).
@total @span(m, XE_BYTES, h, 32) fn xe_seen_val(m: u64, h: u64) -> u64 {
    let c = xe_seen_find(m, h);
    if c == 0 || c > XE_SCAP {
        return 0;
    }
    return xe_seen_exp(m, c - 1);
}

// The first empty cell from cell i on, below lim (lim when there is none):
// a find, put or delete of a hash homed at i touches only cells from i to
// that one (linear probing, backward-shift deletion).
@total @span(m, XE_BYTES) fn xe_seen_run(m: u64, i: u64, lim: u64) -> u64 {
    let c = i;
    while c < lim && c < XE_SCAP fuel XE_SCAP {
        if load64(m + XE_SEEN + 8 * c) == 0 {
            return c;
        }
        c = c + 1;
    }
    return lim;
}

// Cell i's ring slot + 1 (the slot holding its whole hash), 0 when empty.
@total @span(m, XE_BYTES) fn xe_seen_slot(m: u64, i: u64) -> u64 {
    if i >= XE_SCAP {
        return 0;
    }
    return load64(m + XE_SEEN + 8 * i) & XE_PMASK;
}

// Prefetch the cells a lookup of a hash whose first word is h0 starts at.
@total @span(m, XE_BYTES) fn xe_pf_seen(m: u64, h0: u64) -> u64 {
    let c = m + XE_SEEN + 8 * xe_seen_home(h0);
    prefetch(c);
    prefetch(c + 24);
    return 0;
}

// The record's out words: status | gas << 8, the fee charged.
@total @span(r, XE_REC) @pre(gas <= XE_TXCAP) fn xe_out(r: u64, st: u64, gas: u64, fee: u64) -> u64 {
    store64(r + 112, st | (gas << 8));
    store64(r + 120, fee);
    return st;
}

@total @span(m, XE_BYTES) @pre(st < XE_NSTAT) fn xe_count(m: u64, st: u64) -> u64 {
    let a = m + XE_MISC + XM_STAT + 8 * st;
    store64(a, wadd(load64(a), 1));
    return 0;
}

// Status st with nothing written.
@total @span(m, XE_BYTES, r, XE_REC) @pre(st < XE_NSTAT) fn xe_none(m: u64, r: u64, st: u64) -> u64 {
    xe_count(m, st);
    return xe_out(r, st, 0, 0);
}

// One write-set entry (four words) at w + wo.
@total @span(w, XE_WSB) @pre(wo <= XE_WSL_E) fn xe_ws4(w: u64, wo: u64, a: u64, b: u64, c: u64, d: u64) -> u64 {
    let e = w + wo;
    store64(e, a);
    store64(e + 8, b);
    store64(e + 16, c);
    store64(e + 24, d);
    return 0;
}

// One write-set balance entry at w + wo.
@total @span(w, XE_WSB) @pre(wo <= XE_WSL_E && tok < XE_NTOK && idx < XE_MAXA) fn xe_ws_bal(w: u64, wo: u64, tok: u64, idx: u64, lo: u64, hi: u64) -> u64 {
    let e = w + wo;
    store64(e, XW_BAL | (tok << 8) | (idx << 32));
    store64(e + 8, lo);
    store64(e + 16, hi);
    store64(e + 24, 0);
    return 0;
}

// One transaction: the record at r, the state at m, its write set appended
// at w + wo; returns the new write-set offset (wo + at most XE_WS_TX). Its
// status, gas used and fee go to the record's out words (xe_out).
//
// The record (XE_REC bytes, little-endian words):
//    0 sender index | recipient index << 32 (the sender pays: no sponsor)
//    8 token id | fee token id << 8 | admission flags << 16: the call's
//      kind in their bits 4-7 (XE_K_*), any other bit set means the
//      decoder saw something past this kernel (an amount of 2^128 or more,
//      a max fee or priority fee of 2^64 or more, a valid_after, a
//      signature other than secp256k1 without a keychain): XE_SLOW
//   16 amount, low 64 bits      24 amount, high 64 bits
//   32 gas limit                40 max fee per gas
//   48 max priority fee per gas 56 valid_before
//   64 intrinsic gas (21000 + signature gas + 4 per calldata token +
//      13000 for the expiring nonce)   72 the EIP-7623 floor (21000 + 10
//      per token); the tokens are the whole calldata's, memo included
//   80 the replay hash (32 bytes: keccak256(0x76 || signing payload ||
//      sender), admission's)
//  112 out: status | gas used << 8   120 out: the fee charged (token units)
//
// Budget: the serial kernel's target is 3 us/tx. Measured through xe_batch
// on a shared 5-vCPU Hand (EPYC 9554 VM, ~170 ns DRAM latency; direction
// only, scripts/engine/xe_kern.sh N=3, 1M transactions, 2 MiB pages, the
// ring full): 144-160 ns/tx at 20k accounts and 165-172 at 1M with 8-16
// records prefetched, 290 and 385 without; of that the record stream and
// loop ~55, fee ~21-25, transfer ~22-25, the expiring nonce ~90 (two random
// seen cells a transaction: the new hash's and the evicted one's).
@total @span(m, XE_BYTES, r, XE_REC, w, XE_WSB) @pre(wo <= XE_WSL_TX) fn xe_tx(m: u64, r: u64, w: u64, wo: u64) -> u64 {
    let mi = m + XE_MISC;
    let parts = load64(mi + XM_PARTS);
    let a0 = load64(r);
    let s = a0 & 4294967295;
    let t = a0 >> 32;
    let a1 = load64(r + 8);
    let tok = a1 & 255;
    let ftk = (a1 >> 8) & 255;
    let kind = (a1 >> XE_K_SHIFT) & 15;
    if s >= XE_MAXA || t >= XE_MAXA || tok >= XE_NTOK || ftk >= XE_NTOK || (a1 & XE_RF_OTHER) != 0 || kind > XE_K_MEMO || s == t {
        xe_none(m, r, XE_SLOW);
        return wo;
    }
    let amlo = load64(r + 16);
    let amhi = load64(r + 24);
    let gl = load64(r + 32);
    let maxf = load64(r + 40);
    let prio = load64(r + 48);
    let vb = load64(r + 56);
    let intr = load64(r + 64);
    let floor = load64(r + 72);
    let now = load64(mi + XM_NOW);
    let bf = load64(mi + XM_BASEFEE);
    // ---- validity (hd_aa before the fee): nothing read from state
    if prio > maxf || maxf < bf {
        xe_none(m, r, XE_INV_PRICE);
        return wo;
    }
    // hd_aa's order: the block's and the fork's gas caps (handler.tl:2282,
    // 2286), then an expired valid_before (vb != 0, now >= vb: 2303), then
    // intrinsic gas and the floor (2525); vb == 0 only after the fee check
    // (below).
    if gl > load64(mi + XM_GASLIM) || gl > XE_TXCAP {
        xe_none(m, r, XE_INV_GAS);
        return wo;
    }
    if vb != 0 && vb <= now {
        xe_none(m, r, XE_INV_TIME);
        return wo;
    }
    if gl < intr || gl < floor {
        xe_none(m, r, XE_INV_GAS);
        return wo;
    }
    let st = XE_OK;
    // price = min(max fee, base fee + priority fee)
    let price = maxf;
    if bf <= maxf - prio {
        price = bf + prio;
    }
    let same = 0;
    if tok == ftk {
        same = 1;
    }
    let fl = m + XE_FLG;
    let ft = load8(fl + t);
    let fs = load8(fl + s);
    let cfg_t = load64(mi + XM_CFG + 8 * tok);
    let cfg_f = load64(mi + XM_CFG + 8 * ftk);
    // ---- fee: resolve and check (hd_ftf_resolve), read only
    let maxw = 0;
    let coll = 0;
    let pb = m + XE_COLB * ftk + 16 * s;     // balances[payer] in the fee token
    let pblo = load64(pb);
    let pbhi = load64(pb + 8);
    if (parts & XP_FEE) != 0 {
        maxw = xe_spend(gl, maxf);
        coll = xe_spend(gl, price);
        if maxw == XE_U64 || maxw == 0 || coll == 0 || (cfg_f & XC_FEE) == 0 || (fs & (XF_SLOW | XF_WIDE)) != 0 {
            xe_none(m, r, XE_SLOW);
            return wo;
        }
        if pbhi == 0 && pblo < maxw {
            xe_none(m, r, XE_INV_FEE);
            return wo;
        }
    }
    if vb == 0 {
        xe_none(m, r, XE_INV_TIME);
        return wo;
    }
    // ---- the expiring nonce (hd_ftn_mark), read only
    let h = r + 80;
    let ptr = load64(mi + XM_PTR);
    if ptr >= XE_RN {
        rt_fatal(92);                // the pointer is always below the ring's size
        return wo;
    }
    let ring = m + XE_RING + 32 * ptr;
    let oldc = 0;                    // the evicted hash's cell + 1
    let evict = 0;
    if (parts & XP_NONCE) != 0 {
        if vb <= now || vb - now > XE_WINDOW {
            st = XE_INV_TIME;
        } else {
            let hc = xe_seen_find(m, h);
            if hc != 0 && hc <= XE_SCAP {
                if xe_seen_exp(m, hc - 1) > now {
                    st = XE_INV_REPLAY;
                }
            }
            if st == XE_OK && xe_zero32(ring) == 0 {
                evict = 1;
                oldc = xe_seen_find(m, ring);
                if oldc != 0 && oldc <= XE_SCAP {
                    if xe_seen_exp(m, oldc - 1) > now {
                        st = XE_INV_RING;
                    }
                }
            }
        }
        if st != XE_OK {
            xe_none(m, r, st);
            return wo;
        }
    }
    // ---- the call (hd_ftt_call), read only: the outcome, new balances, gas
    let fb = m + XE_COLB * tok + 16 * s;     // balances[from] in the token
    let tb = m + XE_COLB * tok + 16 * t;     // balances[to]
    // from's balance as the call reads it: after the fee's debit of coll
    // when the token is the fee token
    let flo = load64(fb);
    let fhi = load64(fb + 8);
    if same == 1 {
        flo = sbb(pblo, coll, 0);
        fhi = sbb(pbhi, 0, carry());
    }
    let nflo = 0;
    let nfhi = 0;
    let ntlo = 0;
    let nthi = 0;
    let callg = 0;
    // the call's input gas and its success logs: transfer's, or
    // transferWithMemo's (XE_K_MEMO)
    let cin = 90;
    let clog = 1756;
    if kind == XE_K_MEMO {
        cin = XE_MEMO_IN;
        clog = 1756 + XE_MEMO_LOG;
    }
    if (parts & XP_XFER) != 0 {
        if (cfg_t & XC_PLAIN) == 0 || ft != 0 || (fs & (XF_SLOW | XF_WIDE)) != 0 {
            xe_none(m, r, XE_SLOW);
            return wo;
        }
        let slf = 2100;
        if same == 1 {
            slf = 100;
        }
        // input, account read, the three config slots, TLOAD, receive policy, balances[from]
        callg = cin + 2300 + xe_cfg_gas(same) + slf;
        nflo = sbb(flo, amlo, 0);
        nfhi = sbb(fhi, amhi, carry());
        if carry() != 0 {
            st = XE_REVERT;          // InsufficientBalance: the call reverts here
        } else {
            let fz = 0;
            if (flo | fhi) == 0 {
                fz = 1;
            }
            let nfz = 0;
            if (nflo | nfhi) == 0 {
                nfz = 1;
            }
            let tlo = load64(tb);
            let thi = load64(tb + 8);
            ntlo = adc(tlo, amlo, 0);
            nthi = adc(thi, amhi, carry());
            let ovf = carry();
            let tz = 0;
            if (tlo | thi) == 0 {
                tz = 1;
            }
            let ntz = 0;
            if (ntlo | nthi) == 0 {
                ntz = 1;
            }
            if fz != nfz || tz != ntz || ovf != 0 {
                xe_none(m, r, XE_SLOW);  // a TIP-1060 credit, or Panic(0x11) past 2^128
                return wo;
            }
            let unch = 0;
            if (amlo | amhi) == 0 {
                unch = 1;
            }
            // balances[from]: dirty when the fee debited it (orig != cur)
            let ocf = 1 - same;
            callg = callg + xe_sst_gas(unch, ocf) + 2100 + xe_sst_gas(unch, 1) + clog;
        }
    }
    // gas: intrinsic + the call, no refund on these paths, at least the floor
    if gl - intr < callg + XE_MARGIN {
        xe_none(m, r, XE_SLOW);          // could run out of gas: the generic path meters it
        return wo;
    }
    let used = intr + callg;
    if used < floor {
        used = floor;
    }
    // ---- fee settlement (hd_ftf_pre then hd_ftf_post), net: the payer
    // pays actual = ceil(used * price / 1e12) <= coll; the fee manager's
    // balance and collected_fees[coinbase][fee token] gain it
    let actual = 0;
    let fm = load64(mi + XM_FM);
    if fm >= XE_MAXA {
        rt_fatal(93);
        return wo;
    }
    let fmb = m + XE_COLB * ftk + 16 * fm;
    let cl = mi + XM_COLL + 16 * ftk;
    let fmlo = 0;
    let fmhi = 0;
    let cllo = 0;
    let clhi = 0;
    if (parts & XP_FEE) != 0 {
        actual = xe_spend(used, price);
        if actual > coll {
            rt_fatal(94);            // used <= gas limit and price <= max fee
            return wo;
        }
        fmlo = adc(load64(fmb), actual, 0);
        fmhi = adc(load64(fmb + 8), 0, carry());
        let o1 = carry();
        cllo = adc(load64(cl), actual, 0);
        clhi = adc(load64(cl + 8), 0, carry());
        if o1 != 0 || carry() != 0 {
            xe_none(m, r, XE_SLOW);
            return wo;
        }
    }
    // ---- writes: nothing above wrote
    if (parts & XP_NONCE) != 0 {
        let ne = w + wo;
        store64(ne, XW_NONCE | (evict << 8) | (ptr << 32));
        store64(ne + 8, vb);
        store64(ne + 16, 0);
        store64(ne + 24, 0);
        store64(ne + 32, load64(h));
        store64(ne + 40, load64(h + 8));
        store64(ne + 48, load64(h + 16));
        store64(ne + 56, load64(h + 24));
        wo = wo + 64;
        if evict == 1 {
            store64(ne + 64, load64(ring));
            store64(ne + 72, load64(ring + 8));
            store64(ne + 80, load64(ring + 16));
            store64(ne + 88, load64(ring + 24));
            wo = wo + 32;
            if oldc != 0 && oldc <= XE_SCAP {
                xe_seen_del(m, oldc - 1);
            }
        }
        store64(ring, load64(h));
        store64(ring + 8, load64(h + 8));
        store64(ring + 16, load64(h + 16));
        store64(ring + 24, load64(h + 24));
        xe_seen_put(m, h, ptr, vb);
        let np = ptr + 1;
        if np >= XE_RN {
            np = 0;
        }
        store64(mi + XM_PTR, np);
    }
    let plo = pblo;
    let phi = pbhi;
    if (parts & XP_FEE) != 0 {
        plo = sbb(pblo, actual, 0);
        phi = sbb(pbhi, 0, carry());
        store64(fmb, fmlo);
        store64(fmb + 8, fmhi);
        store64(cl, cllo);
        store64(cl + 8, clhi);
    }
    let pw = 0;
    if (parts & XP_FEE) != 0 {
        pw = 1;
    }
    if st == XE_OK && (parts & XP_XFER) != 0 {
        if same == 1 {
            // the payer's final balance: less the fee and the amount
            plo = sbb(plo, amlo, 0);
            phi = sbb(phi, amhi, carry());
            pw = 1;
        } else {
            store64(fb, nflo);
            store64(fb + 8, nfhi);
            xe_ws_bal(w, wo, tok, s, nflo, nfhi);
            wo = wo + 32;
        }
        store64(tb, ntlo);
        store64(tb + 8, nthi);
        xe_ws_bal(w, wo, tok, t, ntlo, nthi);
        wo = wo + 32;
    }
    if pw == 1 {
        store64(pb, plo);
        store64(pb + 8, phi);
        xe_ws_bal(w, wo, ftk, s, plo, phi);
        wo = wo + 32;
    }
    if used > XE_TXCAP {
        rt_fatal(97);                // used <= gas limit <= XE_TXCAP
        return wo;
    }
    xe_count(m, st);
    xe_out(r, st, used, actual);
    return wo;
}

// Prefetch what xe_tx will read for the record at r: the three balance
// cells, the recipient's flags and the seen cell of its hash.
@total @span(m, XE_BYTES, r, XE_REC) fn xe_pf_tx(m: u64, r: u64) -> u64 {
    let a0 = load64(r);
    let s = a0 & 4294967295;
    let t = a0 >> 32;
    let a1 = load64(r + 8);
    let tok = a1 & 3;
    let ftk = (a1 >> 8) & 3;
    if s < XE_MAXA && t < XE_MAXA {
        prefetch(m + XE_COLB * ftk + 16 * s);
        prefetch(m + XE_COLB * tok + 16 * s);
        prefetch(m + XE_COLB * tok + 16 * t);
        prefetch(m + XE_FLG + t);
    }
    // the probe may run into the next line (a home in a line's last cells)
    let c = m + XE_SEEN + 8 * ((load64(r + 80) >> 22) & XE_SMASK);
    prefetch(c);
    prefetch(c + 24);
    return 0;
}

const XE_PF_RING = 64;
const XE_PFR_K = 1;

// Prefetch the seen cell of the hash in ring slot p (the one evicted when
// the pointer reaches it).
@total @span(m, XE_BYTES) @pre(p < XE_RN) fn xe_pf_ring(m: u64, p: u64) -> u64 {
    let h0 = load64(m + XE_RING + 32 * p);
    let c = m + XE_SEEN + 8 * ((h0 >> 22) & XE_SMASK);
    prefetch(c);
    prefetch(c + 24);
    // the ring slot read here XE_PF_RING transactions from now (a demand
    // load: the stream prefetcher may not run that far ahead of a strided
    // read among random ones)
    let q = p + XE_PF_RING;
    if q >= XE_RN {
        q = q - XE_RN;
    }
    if q < XE_RN {
        prefetch(m + XE_RING + 32 * q);
    }
    return 0;
}

// Run the n records at recs (n <= XE_BATCH), prefetching pf records ahead
// (0: none) among the nla at recs (n <= nla <= 2 * XE_BATCH: the batch and
// those after it, so the next batch starts prefetched); their write set
// goes to w (XE_WSB bytes). Returns its length.
@total @span(m, XE_BYTES, recs, XE_RECS2, w, XE_WSB) @pre(n <= XE_BATCH && nla <= 512 && pf <= 64) fn xe_batch(m: u64, recs: u64, n: u64, nla: u64, w: u64, pf: u64) -> u64 {
    let wo = 0;
    let i = 0;
    while i < n fuel XE_BATCH {
        if pf != 0 {
            let j = i + pf;
            if j < nla {
                xe_pf_tx(m, recs + XE_REC * j);
            }
            let p = load64(m + XE_MISC + XM_PTR);
            if p < XE_RN {
                p = p + XE_PFR_K * pf;
                if p >= XE_RN {
                    p = p - XE_RN;
                }
                if p < XE_RN {
                    xe_pf_ring(m, p);
                }
            }
        }
        if wo > XE_WSL_TX {
            rt_fatal(95);
            return wo;
        }
        wo = xe_tx(m, recs + XE_REC * i, w, wo);
        i = i + 1;
    }
    return wo;
}

// Close the block: the fee manager's balance and collected fees in every
// fee token, and the ring pointer, into the write set at w + wo (at most
// 2 * XE_NTOK + 1 entries); returns the new offset.
@total @span(m, XE_BYTES, w, XE_WSB) @pre(wo <= XE_WSL_CL) fn xe_close(m: u64, w: u64, wo: u64) -> u64 {
    let mi = m + XE_MISC;
    let fm = load64(mi + XM_FM);
    let o = wo;
    let t = 0;
    while t < XE_NTOK fuel XE_NTOK {
        if (load64(mi + XM_CFG + 8 * t) & XC_FEE) != 0 && fm < XE_MAXA && o <= XE_WSL_E - 32 {
            let b = m + XE_COLB * t + 16 * fm;
            xe_ws_bal(w, o, t, fm, load64(b), load64(b + 8));
            xe_ws4(w, o + 32, XW_COLL | (t << 8), load64(mi + XM_COLL + 16 * t), load64(mi + XM_COLL + 16 * t + 8), 0);
            o = o + 64;
        }
        t = t + 1;
    }
    if o > XE_WSL_E {
        rt_fatal(96);
        return o;
    }
    xe_ws4(w, o, XW_PTR, load64(mi + XM_PTR), 0, 0);
    return o + 32;
}
