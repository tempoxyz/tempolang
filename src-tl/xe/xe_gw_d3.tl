// xe_gw_d3.tl: the general tier's state front over xe's tip, for STATE_FILES=xe
// XE_COLD=disk3 under phase 2 (TL_XE_D3P2=1, docs/engine/state_iface.md
// section 7.1), prefix xg_. node/state_disk3.tl's bk_state_* route here
// (through node/state_disk3_gw.tl) only while phase 2 is on; with the knob
// off nothing here runs and disk3 keeps phase 1.
//
// Under phase 2 L makes no record-table version for a key: the general tier
// (the import, x3's general segment) reads and writes each key's tip here,
// x3's hot writes set the same tips (xe_nst_d3.tl xn_wr_p2: xg_sload for the
// old value, then xg_tip_set), and the block's general-tier entries go into
// the block's write-set range once, at its close (xg_emit from xn_wf_close),
// after the hot segment's. Finalize streams the range (node/state_disk3_xe.tl
// d3_xe_p2_root), one version per block, off the record table.
//
//   tip      one XG_CE-byte cell per kid (a private mapping on L, sized by the
//            key table's xs_kcap): value 32 @0 (a slot's word, an account's
//            balance) | nonce @32 | flags @40 | code hash 32 @48 (zero: the
//            account is absent) | commitment 32 @80 | block touched + 1 @112 |
//            write sequence @120. Flags: XG_F_FILL the cell holds the tip,
//            XG_F_EX the account exists, XG_F_ST it has storage, XG_F_DEL it
//            was destroyed in this block (a slot not written since reads 0).
//            A key without a tip is handed over first (d3_fill_ahead: its
//            committed value, the record entry marked xe-owned; has-storage
//            from the answer's word @112, else the store, counted).
//   journal  xg_checkpoint / xg_revert: (kid, cell before the write) per write.
//   touched  the block's general-tier kids in first-write order with their
//            cells before that write: the old values the write set carries,
//            and what a rejected block restores (xg_reject).
//   emit     xg_emit(o, b): one entry per (kid, kind) this tier changed: an
//            account as DEL when destroyed, then its group (ABAL, ANONCE,
//            ACH, and ACC when the commitment is nonzero or changed); a slot as
//            one SLOT entry, dropped when its account was destroyed after the
//            slot's last write. xw_coalesce decides across tiers.
//   reject   xg_reject(off, n): a block L closed and will not register: every
//            general-tier cell back to its block-start copy, then the range's
//            slot entries' old values, last first (the hot segment's writes).
//
// A kid's tip on L: cold -> filled (the hand-over) -> written in a block
// (touched) -> emitted at the close -> filled; a rejected block's writes go
// back to the cell before the block.

@deterministic;

// the general tier's entries go into a block's open range (xe_st.tl XwBlock)
session XwBlock {
    XwOpen: xg_put_acct;
    XwOpen: xg_emit;
}

const XG_CE = 128;
const XG_C_VAL = 0;
const XG_C_NONCE = 32;
const XG_C_FL = 40;
const XG_C_CH = 48;
const XG_C_CC = 80;
const XG_C_TB = 112;
const XG_C_SEQ = 120;

const XG_F_FILL = 1;
const XG_F_EX = 2;
const XG_F_ST = 4;
const XG_F_DEL = 8;
const XG_F_NDEL = 18446744073709551607;

const XG_JE = 136;                  // a journal or touched entry: kid @0, cell @8
const XG_JMAX = 262144;
const XG_TMAX = 262144;
const XG_JB = 35651584;             // XG_JE * XG_JMAX
const XG_TB = 35651584;             // XG_JE * XG_TMAX
const XG_KMAX = 1048576;            // kids the tip holds (est. 2-3 blocks' keys at 150k-250k tx/s)
const XG_TIPB = 134217728;          // XG_CE * XG_KMAX
const XG_CPMAX = 4096;
const XG_SITE = 36;               // xs_own's site

// the tier on L: not asked yet, off (no key table, or one past XG_KMAX), on,
// or on with the open block refused (a capacity or invariant check failed:
// the block's close refuses it and d3_xe_p2_reject undoes it; the next
// block starts On again)
enum XgLive {
    Unasked,
    Off,
    On,
    Refused,
}
var xg_live: XgLive;
// the tip, the journal and the touched list: L's own, untouched pages
// cost nothing until a kid reaches them
var xg_tipa: [u8; 134217728];
var xg_ja: [u8; 35651584];
var xg_ta: [u8; 35651584];
@range(1048576) var xg_cap: u64;
var xg_blk: u64;
var xg_seq: u64;
@capacity(XG_JMAX, drop) var xg_jn: u64;
@capacity(XG_TMAX, drop) var xg_tn: u64;
var xg_cp: [u64; 4096];
@capacity(XG_CPMAX, drop) var xg_cpn: u64;
var xg_z: [u8; 32];
var xg_v: [u8; 32];
var xg_o1: [u8; 32];
var xg_kb: [u8; 8];
var xg_q: [u8; 128];
// fills 0, writes 1, reverts 2, entries emitted 3, slots dropped 4,
// has-storage read from the store 5, cells restored 6, rejected blocks 7,
// refusals 8, the last refusal's site 9
var xg_n: [u64; 10];
// fills one at a time 0, of them from a resident entry 1, cells
// xg_fill_many filled 2, its d3_fill_ahead calls 3, ns of all fills 4
var xg_fs: [u64; 5];
const XG_FB = 1024;                 // kids a d3_fill_ahead call of xg_fill_many
const XG_FBK = 4096;                // XG_FB * 4
const XG_FBQ = 131072;              // XG_FB * 128 (D3E_FE)
var xg_fbk: [u8; 4096];
var xg_fbq: [u8; 131072];
// a refused key's cell, journal or touched entry: written, never read back
var xg_sc: [u8; 136];

// A check failed (site): the open block is refused, not the process halted.
// The front's answers are then IfRes.Unavailable (xg_res), and the block's
// close refuses it (xg_refused: node/state_disk3_xe.tl d3_xe_p2_root and
// d3_xe_p2_seal call d3_xe_p2_reject).
fn xg_refuse(site: u64) -> u64 {
    if xg_live == XgLive.On {
        xg_live = XgLive.Refused;
    }
    xg_n[8] = wadd(xg_n[8], 1);
    xg_n[9] = site;
    return 0;
}

// 1 while the tier is live (on, or on with the block refused).
@total fn xg_up() -> u64 {
    if xg_live == XgLive.On || xg_live == XgLive.Refused {
        return 1;
    }
    return 0;
}

// 1 when the open block was refused (xg_refuse).
@total fn xg_refused() -> u64 {
    if xg_live == XgLive.Refused {
        return 1;
    }
    return 0;
}

// A front call's answer: IfRes.Ok, IfRes.Unavailable once the block is refused.
@total fn xg_res() -> u64 {
    if xg_live == XgLive.Refused {
        return IfRes.Unavailable;
    }
    return IfRes.Ok;
}

@total fn xg_count(i: u64, k: u64) -> u64 {
    if i < 8 {
        xg_n[i] = wadd(xg_n[i], k);
    }
    return 0;
}

@total fn xg_stat(i: u64) -> u64 {
    if i < 8 {
        return xg_n[i];
    }
    return 0;
}

// 1 when the tier is live on L: the key table open and owned here, the tip
// mapped (once, at the first ask: xe_nst_d3.tl xn_wfront_on, which phase 2's
// start asks before the store forks).
fn xg_active() -> u64 {
    if xg_live == XgLive.Unasked {
        xg_live = XgLive.Off;
        if xs_kcap != 0 && xs_kcap <= XG_KMAX {
            xg_cap = xs_kcap;
            xg_live = XgLive.On;
        }
    }
    return xg_up();
}

// The tip's bytes (the memory budget's line).
@total fn xg_bytes() -> u64 {
    return XG_CE * xg_cap;
}

@span(return, 128) fn xg_cellp(kid: u64) -> u64 {
    if xg_up() == 0 || kid == 0 || kid >= xg_cap || kid >= XG_KMAX {
        xg_refuse(1);
        return mpt_sl(bufaddr(xg_sc), 136, 0, XG_CE);
    }
    return mpt_sl(bufaddr(xg_tipa), XG_TIPB, XG_CE * kid, XG_CE);
}

@span(return, 136) fn xg_jent(i: u64) -> u64 {
    if i >= XG_JMAX {
        xg_refuse(4);
        return mpt_sl(bufaddr(xg_sc), 136, 0, XG_JE);
    }
    return mpt_sl(bufaddr(xg_ja), XG_JB, XG_JE * i, XG_JE);
}

// Kid kid about to be reused (back on the key table's free stack): its key
// handed back to the record table and its cell dropped, so the key that
// reuses the kid fills from the committed state, not this tip.
fn xg_drop(kid: u64) -> u64 {
    if xg_up() == 0 || kid == 0 || kid >= xg_cap || kid >= XG_KMAX {
        return 0;
    }
    let c = xg_cellp(kid);
    let fl = load64(c + XG_C_FL);
    if (fl & XG_F_FILL) != 0 {
        // its record-table entry handed back with the final committed value
        // (the tip's: the watermark is past its last write), so the key's
        // next fill reads that, not the entry as it was filled
        if xk_kind(kid) == XsKind.Slot {
            d3_release(kid, c + XG_C_VAL);
        } else if xk_kind(kid) == XsKind.ABal {
            let ex = 0;
            if (fl & XG_F_EX) != 0 {
                ex = 1;
            }
            d3_release_acct(kid, ex, load64(c + XG_C_NONCE), c + XG_C_VAL, c + XG_C_CH, c + XG_C_CC);
        }
    }
    store64(c + XG_C_FL, 0);
    store64(c + XG_C_TB, 0);
    store64(c + XG_C_SEQ, 0);
    return 0;
}

// The journal's length and entry i's kid, 0 past it (xe_nst_d3.tl's
// xn_jn/xn_jent under phase 2: x3 reads the general tier's writes here,
// since disk3's record-table journal holds none of them).
@total fn xg_jlen() -> u64 {
    return xg_jn;
}
fn xg_jkid(i: u64) -> u64 {
    if i >= xg_jn {
        return 0;
    }
    return load64(xg_jent(i));
}

@span(return, 136) fn xg_tent(i: u64) -> u64 {
    if i >= XG_TMAX {
        xg_refuse(5);
        return mpt_sl(bufaddr(xg_sc), 136, 0, XG_JE);
    }
    return mpt_sl(bufaddr(xg_ta), XG_TB, XG_JE * i, XG_JE);
}

@span(d, 128, s, 128) fn xg_cp128(d: u64, s: u64) -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        store64(d + 8 * i, load64(s + 8 * i));
        i = i + 1;
    }
    return 0;
}

// --- the hand-over ---------------------------------------------------------------------------

// Kid's cell c taken from its fill answer q (d3_fill_ahead's D3E_FE bytes).
@span(c, 128, q, 128) fn xg_install(kid: u64, c: u64, q: u64) -> u64 {
    let fl = XG_F_FILL;
    if xk_kind(kid) == XsKind.Slot {
        std_bytes_cp32(c + XG_C_VAL, q);
    } else {
        std_bytes_zero32(c + XG_C_VAL);
        store64(c + XG_C_NONCE, 0);
        std_bytes_zero32(c + XG_C_CH);
        std_bytes_zero32(c + XG_C_CC);
        if load64(q) == 1 {
            fl = fl | XG_F_EX;
            store64(c + XG_C_NONCE, load64(q + 8));
            std_bytes_cp32(c + XG_C_VAL, q + 16);
            std_bytes_cp32(c + XG_C_CH, q + 48);
            std_bytes_cp32(c + XG_C_CC, q + 80);
            // stored storage: 1 empty, 2 not, 3 a zero root not known
            // (not empty, as has_storage takes it), 0 not known: the store
            let sr = load64(q + 112);
            if sr == 0 {
                xg_count(5, 1);
                if d3g_cold_hasst(xk_addr(kid)) == 1 {
                    fl = fl | XG_F_ST;
                }
            } else if sr != 1 {
                fl = fl | XG_F_ST;
            }
        }
    }
    store64(c + XG_C_FL, fl);
    store64(c + XG_C_TB, 0);
    store64(c + XG_C_SEQ, 0);
    xg_count(0, 1);
    return 0;
}

// Kid's cell, filled at its first touch from its record-table entry
// (d3_fill_res): resident, else the record table's miss path (the nonce
// tables, admission's side answers, then the store), with no one-key
// admission batch. xg_fill_many batches the keys a block will touch ahead
// of it. Counted on the XP line (xg_fill_print).
fn xg_filled(o: XsOwn, kid: u64) -> u64 {
    let c = xg_cellp(kid);
    if (load64(c + XG_C_FL) & XG_F_FILL) != 0 {
        return c;
    }
    let t0 = r3s_now();
    let q = bufaddr(xg_q);
    if d3_fill_res(kid, q, 128, 1) == 1 {
        xg_fs[1] = wadd(xg_fs[1], 1);
    }
    xg_install(kid, c, q);
    xg_fs[0] = wadd(xg_fs[0], 1);
    xg_fs[4] = wadd(xg_fs[4], wsub(r3s_now(), t0));
    return c;
}

// The cells of the n u32 kids at kids (kn bytes) that are not filled yet,
// filled with one d3_fill_ahead call a XG_FB kids (it batches the keys the
// record table lacks through admission's d3_prefetch); filled cells and kids
// the tip cannot hold are left alone. The kids filled.
@span(kids, kn) fn xg_fill_many(o: XsOwn, kids: u64, kn: u64) -> u64 {
    if xg_up() == 0 {
        return 0;
    }
    let t0 = r3s_now();
    let got = 0;
    let off = 0;
    let fb = bufaddr(xg_fbk);
    let fq = bufaddr(xg_fbq);
    while off < kn && kn - off >= 4 fuel 18446744073709551615 {
        // up to XG_FB kids not filled yet, at fb
        let mo = 0;
        while off < kn && kn - off >= 4 && mo < XG_FBK fuel 18446744073709551615 {
            let kid = load32(mpt_sl(kids, kn, off, 4));
            if kid != 0 && kid < xg_cap && kid < XG_KMAX {
                let c = xg_cellp(kid);
                if (load64(c + XG_C_FL) & XG_F_FILL) == 0 {
                    store32(mpt_sl(fb, XG_FBK, mo, 4), kid);
                    mo = mo + 4;
                }
            }
            off = off + 4;
        }
        if mo > XG_FBK {
            mo = XG_FBK;
        }
        if mo > 0 {
            d3_fill_ahead(fb, mo, fq, XG_FBQ);
            xg_fs[3] = wadd(xg_fs[3], 1);
            let jo = 0;
            let qo = 0;
            while jo < mo && jo < XG_FBK && qo < XG_FBQ fuel XG_FB {
                let kid = load32(mpt_sl(fb, XG_FBK, jo, 4));
                let c = xg_cellp(kid);
                if (load64(c + XG_C_FL) & XG_F_FILL) == 0 {
                    xg_install(kid, c, mpt_sl(fq, XG_FBQ, qo, 128));
                    got = wadd(got, 1);
                }
                jo = jo + 4;
                qo = qo + 128;
            }
        }
    }
    xg_fs[2] = wadd(xg_fs[2], got);
    xg_fs[4] = wadd(xg_fs[4], wsub(r3s_now(), t0));
    return got;
}

// " xg_fill=.. xg_fres=.. xg_fbat=.. xg_fbc=.. xg_fill_us=..": the cells
// filled one at a time and of them from a resident entry, the cells
// xg_fill_many filled and its d3_fill_ahead calls, and the us of both
// (totals since start; a block's is two lines' difference).
fn xg_fill_print() -> u64 {
    if xg_up() == 0 {
        return 0;
    }
    put(' '); put('x'); put('g'); put('_'); put('f'); put('i'); put('l'); put('l'); put('=');
    put_num(xg_fs[0]);
    put(' '); put('x'); put('g'); put('_'); put('f'); put('r'); put('e'); put('s'); put('=');
    put_num(xg_fs[1]);
    put(' '); put('x'); put('g'); put('_'); put('f'); put('b'); put('a'); put('t'); put('=');
    put_num(xg_fs[2]);
    put(' '); put('x'); put('g'); put('_'); put('f'); put('b'); put('c'); put('=');
    put_num(xg_fs[3]);
    put(' '); put('x'); put('g'); put('_'); put('f'); put('i'); put('l'); put('l'); put('_'); put('u'); put('s'); put('=');
    put_num(xg_fs[4] / 1000);
    put(' '); put('d'); put('3'); put('_'); put('s'); put('t'); put('o'); put('r'); put('e'); put('=');
    put_num(wadd(d3_stat(10), d3_stat(11)));
    put(' '); put('d'); put('3'); put('_'); put('u'); put('n'); put('k'); put('=');
    put_num(d3_stat(5));
    put(' '); put('d'); put('3'); put('_'); put('k'); put('p'); put('o'); put('p'); put('s'); put('=');
    put_num(d3_stat(8));
    return 0;
}

@span(addr20, 20, slot32, 32) fn xg_kid(o: XsOwn, addr20: u64, slot32: u64, kind: XsKind) -> u64 {
    let kid = xk_intern(o, addr20, slot32, kind);
    if kid == 0 {
        // the key table refused it (full, or its probe): this block is refused
        xg_refuse(3);
    }
    return kid;
}

@span(addr20, 20) fn xg_akid(o: XsOwn, addr20: u64) -> u64 {
    return xg_kid(o, addr20, bufaddr(xg_z), XsKind.ABal);
}

// --- writes: journal and touched ---------------------------------------------------------

fn xg_prewrite(kid: u64, c: u64) -> u64 {
    if xg_blk == 0 {
        // no block open (before xg_begin_block, or after the close): a
        // write here would be journaled to no block and lost at the next
        // begin, so it is refused instead
        return xg_refuse(11);
    }
    if xg_jn >= XG_JMAX {
        return xg_refuse(4);
    }
    let at = xg_jn;
    xg_jn = xg_jn + 1;
    let j = xg_jent(at);
    store64(j, kid);
    xg_cp128(mpt_sl(j, XG_JE, 8, XG_CE), c);
    if load64(c + XG_C_TB) != xg_blk {
        if xg_tn >= XG_TMAX {
            return xg_refuse(5);
        }
        let tt = xg_tn;
        xg_tn = xg_tn + 1;
        let t = xg_tent(tt);
        store64(t, kid);
        xg_cp128(mpt_sl(t, XG_JE, 8, XG_CE), c);
        store64(c + XG_C_TB, xg_blk);
    }
    xg_seq = wadd(xg_seq, 1);
    store64(c + XG_C_SEQ, xg_seq);
    xg_count(1, 1);
    return 0;
}

fn xg_checkpoint() -> u64 {
    if xg_cpn >= XG_CPMAX {
        return xg_refuse(6);
    }
    xg_cp[xg_cpn] = xg_jn;
    xg_cpn = xg_cpn + 1;
    return xg_cpn;
}

// Every write since checkpoint id (1-based) undone, newest first. The touch
// stays: a kid whose writes were all undone is emitted unchanged (an
// account's group is then skipped; a slot's entry has value == old).
fn xg_revert(id: u64) -> u64 {
    if id == 0 || id > xg_cpn {
        return IfRes.Invalid;
    }
    let to = xg_cp[id - 1];
    let i = xg_jn;
    while i > to fuel XG_JMAX {
        i = i - 1;
        let j = xg_jent(i);
        let c = xg_cellp(load64(j));
        let tb = load64(c + XG_C_TB);
        xg_cp128(c, mpt_sl(j, XG_JE, 8, XG_CE));
        store64(c + XG_C_TB, tb);
    }
    xg_jn = to;
    xg_cpn = id - 1;
    xg_count(2, 1);
    return xg_res();
}

// --- the state front ----------------------------------------------------------------------

@span(addr20, 20, slot32, 32, out32, 32) fn xg_sload(o: XsOwn, addr20: u64, slot32: u64, out32: u64) -> u64 {
    let c = xg_filled(o, xg_kid(o, addr20, slot32, XsKind.Slot));
    let ak = xk_find(o, addr20, bufaddr(xg_z), XsKind.ABal);
    if ak != 0 && ak < xg_cap {
        let a = xg_cellp(ak);
        if (load64(a + XG_C_FL) & XG_F_DEL) != 0 && load64(c + XG_C_SEQ) < load64(a + XG_C_SEQ) {
            std_bytes_zero32(out32);
            return xg_res();
        }
    }
    std_bytes_cp32(out32, c + XG_C_VAL);
    return xg_res();
}

@span(addr20, 20, slot32, 32, val32, 32) fn xg_sstore(o: XsOwn, addr20: u64, slot32: u64, val32: u64) -> u64 {
    let kid = xg_kid(o, addr20, slot32, XsKind.Slot);
    let c = xg_filled(o, kid);
    xg_prewrite(kid, c);
    std_bytes_cp32(c + XG_C_VAL, val32);
    if std_bytes_is_zero32(val32) == 0 {
        let ak = xg_akid(o, addr20);
        let a = xg_filled(o, ak);
        if (load64(a + XG_C_FL) & XG_F_ST) == 0 {
            xg_prewrite(ak, a);
            store64(a + XG_C_FL, load64(a + XG_C_FL) | XG_F_ST);
        }
    }
    return xg_res();
}

// An account's fields (bk_state_account's contract: if_nonce, the balance and
// code hash; absent: nonce 0, balance 0, keccak("")).
@unspecced("if_nonce is the account nonce xe's tip holds: no term names a tip cell") @span(addr20, 20, bal32, 32, codehash32, 32, kempty, 32) fn xg_account(o: XsOwn, addr20: u64, bal32: u64, codehash32: CodeHash, kempty: u64) -> u64 {
    let c = xg_filled(o, xg_akid(o, addr20));
    if (load64(c + XG_C_FL) & XG_F_EX) == 0 {
        if_nonce = 0;
        std_bytes_zero32(bal32);
        std_bytes_cp32(codehash32, kempty);
        return xg_res();
    }
    if_nonce = load64(c + XG_C_NONCE);
    std_bytes_cp32(bal32, c + XG_C_VAL);
    std_bytes_cp32(codehash32, c + XG_C_CH);
    return xg_res();
}

@span(addr20, 20, bal32, 32, codehash32, 32) fn xg_set_account(o: XsOwn, addr20: u64, nonce: Nonce, bal32: u64, codehash32: CodeHash) -> u64 {
    let kid = xg_akid(o, addr20);
    let c = xg_filled(o, kid);
    xg_prewrite(kid, c);
    std_bytes_cp32(c + XG_C_VAL, bal32);
    store64(c + XG_C_NONCE, nonce + 0);
    std_bytes_cp32(c + XG_C_CH, codehash32);
    store64(c + XG_C_FL, load64(c + XG_C_FL) | XG_F_EX);
    return xg_res();
}

// The code hash of an existing account (set_code: the bytes are the code
// cache's, node/state_disk3.tl).
@span(addr20, 20, ch32, 32) fn xg_set_ch(o: XsOwn, addr20: u64, ch32: u64) -> u64 {
    let kid = xg_akid(o, addr20);
    let c = xg_filled(o, kid);
    xg_prewrite(kid, c);
    std_bytes_cp32(c + XG_C_CH, ch32);
    store64(c + XG_C_FL, load64(c + XG_C_FL) | XG_F_EX);
    return xg_res();
}

@span(addr20, 20, h32, 32) fn xg_set_cc(o: XsOwn, addr20: u64, h32: u64) -> u64 {
    let kid = xg_akid(o, addr20);
    let c = xg_filled(o, kid);
    xg_prewrite(kid, c);
    std_bytes_cp32(c + XG_C_CC, h32);
    return xg_res();
}

@span(addr20, 20, out32, 32) fn xg_cc(o: XsOwn, addr20: u64, out32: u64) -> u64 {
    let c = xg_filled(o, xg_akid(o, addr20));
    if (load64(c + XG_C_FL) & XG_F_EX) == 0 {
        return std_bytes_zero32(out32);
    }
    std_bytes_cp32(out32, c + XG_C_CC);
    return xg_res();
}

@span(addr20, 20) fn xg_exists(o: XsOwn, addr20: u64) -> u64 {
    if (load64(xg_filled(o, xg_akid(o, addr20)) + XG_C_FL) & XG_F_EX) != 0 {
        return 1;
    }
    return 0;
}

@span(addr20, 20) fn xg_has_storage(o: XsOwn, addr20: u64) -> u64 {
    let fl = load64(xg_filled(o, xg_akid(o, addr20)) + XG_C_FL);
    if (fl & XG_F_EX) != 0 && (fl & XG_F_ST) != 0 {
        return 1;
    }
    return 0;
}

// The account and its storage gone (an absent one: nothing).
@span(addr20, 20) fn xg_destroy(o: XsOwn, addr20: u64) -> u64 {
    let kid = xg_akid(o, addr20);
    let c = xg_filled(o, kid);
    if (load64(c + XG_C_FL) & XG_F_EX) == 0 {
        return xg_res();
    }
    xg_prewrite(kid, c);
    std_bytes_zero32(c + XG_C_VAL);
    store64(c + XG_C_NONCE, 0);
    std_bytes_zero32(c + XG_C_CH);
    std_bytes_zero32(c + XG_C_CC);
    store64(c + XG_C_FL, XG_F_FILL | XG_F_DEL);
    return xg_res();
}

// x3's hot write of kid (xe_nst_d3.tl xn_wr_p2, after its xg_sload filled the
// cell, before its xw_put): the tip takes the value.
@span(v32, 32) fn xg_tip_set(kid: u64, kind: XsKind, v32: u64) -> u64 {
    if xg_up() == 0 {
        return 0;
    }
    let c = xg_cellp(kid);
    if kind != XsKind.Slot {
        return xg_refuse(9);
    }
    // xn_wr_p2's xg_sload filled it just before
    if (load64(c + XG_C_FL) & XG_F_FILL) == 0 {
        return xg_refuse(10);
    }
    std_bytes_cp32(c + XG_C_VAL, v32);
    xg_seq = wadd(xg_seq, 1);
    store64(c + XG_C_SEQ, xg_seq);
    return 0;
}

// --- blocks ----------------------------------------------------------------------------------

fn xg_begin_block(number: BlockNum) -> u64 {
    if xg_live == XgLive.Refused {
        xg_live = XgLive.On;
    }
    xg_blk = wadd(number + 0, 1);
    xg_jn = 0;
    xg_cpn = 0;
    xg_tn = 0;
    return 0;
}

@span(c, 128, old, 128) fn xg_put_acct(b: XwOpen, kid: u64, c: u64, old: u64) -> u64 {
    let r = xw_put(b, kid, XsKind.ABal, c + XG_C_VAL, old + XG_C_VAL);
    hd_u64_32(bufaddr(xg_v), load64(c + XG_C_NONCE));
    hd_u64_32(bufaddr(xg_o1), load64(old + XG_C_NONCE));
    r = r | xw_put(b, kid, XsKind.ANonce, bufaddr(xg_v), bufaddr(xg_o1));
    r = r | xw_put(b, kid, XsKind.ACh, c + XG_C_CH, old + XG_C_CH);
    if std_bytes_is_zero32(c + XG_C_CC) == 0 || std_bytes_eq32(c + XG_C_CC, old + XG_C_CC) == 0 {
        r = r | xw_put(b, kid, XsKind.Acc, c + XG_C_CC, old + XG_C_CC);
    }
    return r;
}

// 1 when account cell c's fields differ from old's.
@span(c, 128, old, 128) fn xg_acct_changed(c: u64, old: u64) -> u64 {
    if load64(c + XG_C_NONCE) != load64(old + XG_C_NONCE) || std_bytes_eq32(c + XG_C_VAL, old + XG_C_VAL) == 0 || std_bytes_eq32(c + XG_C_CH, old + XG_C_CH) == 0 || std_bytes_eq32(c + XG_C_CC, old + XG_C_CC) == 0 {
        return 1;
    }
    return 0;
}

// The block's close (xe_nst_d3.tl xn_wf_close, before the kids are sealed
// and the range ends): the general tier's entries into the open range b.
fn xg_emit(o: XsOwn, b: XwOpen) -> u64 {
    if xg_up() == 0 || xg_blk == 0 {
        return 0;
    }
    let i = 0;
    while i < xg_tn fuel XG_TMAX {
        let t = xg_tent(i);
        let kid = load64(t);
        let old = mpt_sl(t, XG_JE, 8, XG_CE);
        let c = xg_cellp(kid);
        let r = 0;
        if xk_kind(kid) == XsKind.Slot {
            let ak = xk_find(o, xk_addr(kid), bufaddr(xg_z), XsKind.ABal);
            let dead = 0;
            if ak != 0 && ak < xg_cap {
                let a = xg_cellp(ak);
                if (load64(a + XG_C_FL) & XG_F_DEL) != 0 && load64(c + XG_C_SEQ) < load64(a + XG_C_SEQ) {
                    dead = 1;
                }
            }
            if dead == 1 {
                // gone with its account: the next block reads it as zero
                std_bytes_zero32(c + XG_C_VAL);
                xg_count(4, 1);
            } else {
                r = xw_put(b, kid, XsKind.Slot, c + XG_C_VAL, old + XG_C_VAL);
                xg_count(3, 1);
            }
        } else {
            let del = load64(c + XG_C_FL) & XG_F_DEL;
            if del != 0 {
                r = xw_put(b, kid, XsKind.Del, bufaddr(xg_z), bufaddr(xg_z));
            }
            if del != 0 || xg_acct_changed(c, old) == 1 {
                r = r | xg_put_acct(b, kid, c, old);
                xg_count(3, 1);
            }
            store64(c + XG_C_FL, load64(c + XG_C_FL) & XG_F_NDEL);
        }
        if r != 0 {
            xg_refuse(8);
        }
        i = i + 1;
    }
    // the journal stays until the next block's begin (xg_begin_block):
    // x3_after1 reads the block's writes from it after the root's close
    // (xe_nst_d3.tl xn_jn / xn_jent), and no revert follows the close
    xg_cpn = 0;
    // no block open until the next begin: xg_prewrite refuses a write
    xg_blk = 0;
    return 0;
}

// Ring entry e's old value back into its slot's tip (xg_reject).
fn xg_undo1(e: u64) -> u64 {
    if xw_kind(e) != XsKind.Slot {
        return 0;
    }
    let kid = xw_kid(e);
    if kid == 0 || kid >= xg_cap {
        return 0;
    }
    let c = xg_cellp(kid);
    if (load64(c + XG_C_FL) & XG_F_FILL) != 0 {
        let v = bufaddr(xg_v);
        std_bytes_cp32(v, xw_oldp(e));
        std_bytes_cp32(c, v);
    }
    return 0;
}

// A block L closed and will not register (node/state_disk3_xe.tl
// d3_xe_p2_reject, its range [off, off + n)): every cell it wrote back to the
// block's start. The general tier's cells from their copies, then every slot
// entry's old value, last first: the first entry of a key holds its value
// before the block.
fn xg_reject(off: Off, n: Len) -> u64 {
    if xg_up() == 0 {
        return 0;
    }
    let i = xg_tn;
    while i > 0 fuel XG_TMAX {
        i = i - 1;
        let t = xg_tent(i);
        xg_cp128(xg_cellp(load64(t)), mpt_sl(t, XG_JE, 8, XG_CE));
        xg_count(6, 1);
    }
    let end = wadd(off, n);
    let e = end;
    let g = 0;
    while e > off && g < 268435456 fuel 268435456 {
        e = e - 1;
        xg_undo1(e);
        g = g + 1;
    }
    xg_tn = 0;
    xg_jn = 0;
    xg_cpn = 0;
    xg_blk = 0;
    if xg_live == XgLive.Refused {
        xg_live = XgLive.On;
    }
    xg_count(7, 1);
    return 0;
}
