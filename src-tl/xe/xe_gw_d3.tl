// xe_gw_d3.tl: the general tier's state front over xe's arenas and write
// set, for STATE_FILES=xe XE_COLD=disk3 under phase 2 (TL_XE_D3P2=1,
// docs/engine/state_iface.md section 7.1), prefix xg_. With the knob off
// nothing here runs: node/state_disk3.tl's bk_state_* keep phase 1.
//
// Under phase 2 L makes no record-table version for a key xe holds: the
// general tier (imp_execute: the general segment and the import) reads and
// writes the key's tip here, and the block's coalesced entries reach xe's
// write-set ring once, at xn_block_close (xg_emit), in program order after
// the hot segment's. One version per block is made off L, at finalize,
// from the range after xw_coalesce (xe_st.tl).
//
//   tip      one 128-byte cell per kid in region XM_R_GTIP:
//              value 32 @0 (a slot's word, or an account's balance) |
//              nonce @32 | flags @40 | code hash 32 @48 | commitment 32 @80 |
//              block touched + 1 @112 | write sequence @120
//            flags: XG_F_FILL (the cell holds the tip), XG_F_EX (the
//            account exists), XG_F_ST (it has storage), XG_F_DEL (destroyed
//            in this block; a slot older than the destroy reads zero).
//            A key not filled is handed over first (xc_fill, section 2).
//            IFACE's xn_wr sets the cell beside its xw_put (xg_tip_set,
//            tip first, then the entry), so the general tier sees the hot
//            segment's writes of the same block.
//   journal  xg_checkpoint / xg_revert: (kid, cell before the write) per
//            write, truncated by a revert to its checkpoint.
//   touched  the block's written kids in first-write order with their
//            cells at the block's start (the old values the write set
//            carries: the committed value before the block when this tier
//            writes the key first; xw_coalesce keeps the first entry's).
//   emit     xg_emit(o, b) from xn_block_close: one entry per (kid, kind)
//            this tier wrote: an account as DEL when destroyed in the
//            block, then its group (ABAL, ANONCE, ACH, and ACC when the
//            commitment is nonzero or changed); a slot as one SLOT entry,
//            dropped when its account was destroyed after the slot's last
//            write (xw_coalesce drops those too; dropping here saves ring).
//
// States of a kid's tip on L:
//   cold -> filled (xc_fill) -> written (the block's first write: touched)
//        -> emitted (xg_emit) -> filled (the next block)
//
// WIP (not linked): the region id (XM_RMAX), the cell size against ALLOC's
// budget, has_storage in the fill answer (W8: xc_fill_hasst below).

@deterministic;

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

const XG_JE = 136;                  // a journal or touched entry: kid @0, cell @8
const XG_JMAX = 1048576;
const XG_TMAX = 1048576;
const XG_CPMAX = 4096;
const XG_HALT = 78;
const XG_SITE = 40;                 // xs_own site

var xg_on: u64;
var xg_tip: u64;
var xg_blk: u64;
var xg_seq: u64;
var xg_j: u64;
var xg_jn: u64;
var xg_t: u64;
var xg_tn: u64;
var xg_cp: [u64; 4096];
var xg_cpn: u64;
var xg_o1: [u8; 32];
var xg_z: [u8; 32];
var xg_v: [u8; 32];
var xg_n: [u64; 8];                 // fills 0, writes 1, reverts 2, emitted 3, slots dropped 4

@halts("halt primitive: stops the process") fn xg_bad(site: u64) -> ! {
    flush();
    put('x');
    put('g');
    put(' ');
    put_num(site);
    put(10);
    flush();
    exit(XG_HALT);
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

fn xg_plan(kcap: u64) -> u64 {
    return xm_plan(XM_R_GTIP, XG_CE * kcap, 2097152);
}

fn xg_open(on: u64) -> u64 {
    if on == 0 {
        return 0;
    }
    xg_tip = xm_at(XM_R_GTIP, XG_CE * xs_kcap);
    xg_j = xs_pmap(XG_JE * XG_JMAX);
    xg_t = xs_pmap(XG_JE * XG_TMAX);
    xg_on = 1;
    return 0;
}

@total fn xg_active() -> u64 {
    return xg_on;
}

@span(return, 128) fn xg_cellp(kid: u64) -> u64 {
    if kid == 0 || kid >= xs_kcap {
        xg_bad(1);
    }
    return xg_tip + XG_CE * kid;
}

@span(d, 128, s, 128) fn xg_cp128(d: u64, s: u64) -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        store64(d + 8 * i, load64(s + 8 * i));
        i = i + 1;
    }
    return 0;
}

// --- fill ----------------------------------------------------------------------------------

fn xg_filled(o: XsOwn, kid: u64) -> u64 {
    let c = xg_cellp(kid);
    if (load64(c + XG_C_FL) & XG_F_FILL) != 0 {
        return c;
    }
    let fl = XG_F_FILL;
    if xk_kind(kid) == XsKind.Slot {
        if xc_fill(o, kid, XsKind.Slot, c + XG_C_VAL) != IfRes.Ok {
            xg_bad(2);
        }
    } else {
        xc_fill(o, kid, XsKind.ABal, c + XG_C_VAL);
        xc_fill(o, kid, XsKind.ANonce, bufaddr(xg_v));
        store64(c + XG_C_NONCE, xc_unword(bufaddr(xg_v)));
        xc_fill(o, kid, XsKind.ACh, c + XG_C_CH);
        xc_fill(o, kid, XsKind.Acc, c + XG_C_CC);
        if v3t_zero(c + XG_C_CH) == 0 {
            fl = fl | XG_F_EX;
        }
        if xc_fill_hasst(kid) == 1 {
            fl = fl | XG_F_ST;
        }
    }
    store64(c + XG_C_FL, fl);
    store64(c + XG_C_TB, 0);
    store64(c + XG_C_SEQ, 0);
    xg_count(0, 1);
    return c;
}

@span(addr20, 20, slot32, 32) fn xg_kid(o: XsOwn, addr20: u64, slot32: u64, kind: XsKind) -> u64 {
    let kid = xk_intern(o, addr20, slot32, kind);
    if kid == 0 {
        xg_bad(3);
    }
    return kid;
}

@span(addr20, 20) fn xg_acell(o: XsOwn, addr20: u64) -> u64 {
    return xg_filled(o, xg_kid(o, addr20, bufaddr(xg_z), XsKind.ABal));
}

// --- writes: journal and touched ---------------------------------------------------------

fn xg_prewrite(kid: u64, c: u64) -> u64 {
    if xg_jn >= XG_JMAX {
        xg_bad(4);
    }
    let j = xg_j + XG_JE * xg_jn;
    store64(j, kid);
    xg_cp128(j + 8, c);
    xg_jn = xg_jn + 1;
    if load64(c + XG_C_TB) != xg_blk {
        if xg_tn >= XG_TMAX {
            xg_bad(5);
        }
        let t = xg_t + XG_JE * xg_tn;
        store64(t, kid);
        xg_cp128(t + 8, c);
        xg_tn = xg_tn + 1;
        store64(c + XG_C_TB, xg_blk);
    }
    xg_seq = wadd(xg_seq, 1);
    store64(c + XG_C_SEQ, xg_seq);
    xg_count(1, 1);
    return 0;
}

fn xg_checkpoint() -> u64 {
    if xg_cpn >= XG_CPMAX {
        xg_bad(6);
    }
    xg_cp[xg_cpn] = xg_jn;
    xg_cpn = xg_cpn + 1;
    return xg_cpn;
}

// Undo every write since checkpoint id (1-based), newest first. The
// block's touch stays: a kid whose every write was undone is emitted with
// value == old, which xw_coalesce and r3 take as no change.
fn xg_revert(id: u64) -> u64 {
    if id == 0 || id > xg_cpn {
        xg_bad(7);
    }
    let to = xg_cp[id - 1];
    let i = xg_jn;
    while i > to fuel XG_JMAX {
        i = i - 1;
        let j = xg_j + XG_JE * i;
        let c = xg_cellp(load64(j));
        let tb = load64(c + XG_C_TB);
        xg_cp128(c, j + 8);
        store64(c + XG_C_TB, tb);
    }
    xg_jn = to;
    xg_cpn = id - 1;
    xg_count(2, 1);
    return 0;
}

// --- the state front (bk_state_*'s d3_xe_on() branches) -------------------------------

@span(addr20, 20, slot32, 32, out32, 32) fn xg_sload(o: XsOwn, addr20: u64, slot32: u64, out32: u64) -> u64 {
    let c = xg_filled(o, xg_kid(o, addr20, slot32, XsKind.Slot));
    let ak = xk_find(o, addr20, bufaddr(xg_z), XsKind.ABal);
    if ak != 0 {
        let a = xg_cellp(ak);
        if (load64(a + XG_C_FL) & XG_F_DEL) != 0 && load64(c + XG_C_SEQ) < load64(a + XG_C_SEQ) {
            xs_zero32(out32);
            return IfRes.Ok;
        }
    }
    xs_cp32(out32, c + XG_C_VAL);
    return IfRes.Ok;
}

@span(addr20, 20, slot32, 32, val32, 32) fn xg_sstore(o: XsOwn, addr20: u64, slot32: u64, val32: u64) -> u64 {
    let kid = xg_kid(o, addr20, slot32, XsKind.Slot);
    let c = xg_filled(o, kid);
    xg_prewrite(kid, c);
    xs_cp32(c + XG_C_VAL, val32);
    let ak = xg_kid(o, addr20, bufaddr(xg_z), XsKind.ABal);
    let a = xg_filled(o, ak);
    if (load64(a + XG_C_FL) & XG_F_ST) == 0 && v3t_zero(val32) == 0 {
        xg_prewrite(ak, a);
        store64(a + XG_C_FL, load64(a + XG_C_FL) | XG_F_ST);
    }
    return IfRes.Ok;
}

@span(addr20, 20, bal32, 32, codehash32, 32) fn xg_account(o: XsOwn, addr20: u64, bal32: u64, codehash32: u64) -> u64 {
    let c = xg_acell(o, addr20);
    if (load64(c + XG_C_FL) & XG_F_EX) == 0 {
        xs_zero32(bal32);
        xs_zero32(codehash32);
        return IfRes.Unavailable;
    }
    xs_cp32(bal32, c + XG_C_VAL);
    xs_cp32(codehash32, c + XG_C_CH);
    return IfRes.Ok;
}

@span(addr20, 20) fn xg_nonce(o: XsOwn, addr20: u64) -> u64 {
    return load64(xg_acell(o, addr20) + XG_C_NONCE);
}

@span(addr20, 20, bal32, 32, codehash32, 32) fn xg_set_account(o: XsOwn, addr20: u64, nonce: Nonce, bal32: u64, codehash32: u64) -> u64 {
    let kid = xg_kid(o, addr20, bufaddr(xg_z), XsKind.ABal);
    let c = xg_filled(o, kid);
    xg_prewrite(kid, c);
    xs_cp32(c + XG_C_VAL, bal32);
    store64(c + XG_C_NONCE, nonce);
    xs_cp32(c + XG_C_CH, codehash32);
    store64(c + XG_C_FL, load64(c + XG_C_FL) | XG_F_EX);
    return IfRes.Ok;
}

@span(addr20, 20, h32, 32) fn xg_set_cc(o: XsOwn, addr20: u64, h32: u64) -> u64 {
    let kid = xg_kid(o, addr20, bufaddr(xg_z), XsKind.ABal);
    let c = xg_filled(o, kid);
    xg_prewrite(kid, c);
    xs_cp32(c + XG_C_CC, h32);
    return IfRes.Ok;
}

@span(addr20, 20, out32, 32) fn xg_cc(o: XsOwn, addr20: u64, out32: u64) -> u64 {
    xs_cp32(out32, xg_acell(o, addr20) + XG_C_CC);
    return IfRes.Ok;
}

@span(addr20, 20) fn xg_exists(o: XsOwn, addr20: u64) -> u64 {
    if (load64(xg_acell(o, addr20) + XG_C_FL) & XG_F_EX) != 0 {
        return 1;
    }
    return 0;
}

@span(addr20, 20) fn xg_has_storage(o: XsOwn, addr20: u64) -> u64 {
    if (load64(xg_acell(o, addr20) + XG_C_FL) & XG_F_ST) != 0 {
        return 1;
    }
    return 0;
}

@span(addr20, 20) fn xg_destroy(o: XsOwn, addr20: u64) -> u64 {
    let kid = xg_kid(o, addr20, bufaddr(xg_z), XsKind.ABal);
    let c = xg_filled(o, kid);
    xg_prewrite(kid, c);
    xs_zero32(c + XG_C_VAL);
    store64(c + XG_C_NONCE, 0);
    xs_zero32(c + XG_C_CH);
    xs_zero32(c + XG_C_CC);
    store64(c + XG_C_FL, XG_F_FILL | XG_F_DEL);
    return IfRes.Ok;
}

// IFACE's xn_wr, behind TL_XE_D3P2, before its xw_put: the hot segment's
// write of kid's field kind. A slot's cell takes the value as its tip; an
// account field fills the account first (its other fields committed).
@span(v32, 32) fn xg_tip_set(kid: u64, kind: XsKind, v32: u64) -> u64 {
    if xg_on == 0 {
        return 0;
    }
    let c = xg_cellp(kid);
    if kind == XsKind.Slot {
        if (load64(c + XG_C_FL) & XG_F_FILL) == 0 {
            store64(c + XG_C_FL, XG_F_FILL);
            store64(c + XG_C_TB, 0);
        }
        xs_cp32(c + XG_C_VAL, v32);
    } else {
        let o = xs_own(XG_SITE);
        xg_filled(o, kid);
        if kind == XsKind.ABal {
            xs_cp32(c + XG_C_VAL, v32);
        } else if kind == XsKind.ANonce {
            store64(c + XG_C_NONCE, xc_unword(v32));
        } else if kind == XsKind.ACh {
            xs_cp32(c + XG_C_CH, v32);
        } else if kind == XsKind.Acc {
            xs_cp32(c + XG_C_CC, v32);
        } else {
            xg_bad(9);
        }
    }
    xg_seq = wadd(xg_seq, 1);
    store64(c + XG_C_SEQ, xg_seq);
    return 0;
}

// --- blocks ----------------------------------------------------------------------------------

fn xg_begin_block(number: BlockNum) -> u64 {
    xg_blk = wadd(number, 1);
    xg_jn = 0;
    xg_cpn = 0;
    xg_tn = 0;
    return 0;
}

fn xg_abort() -> u64 {
    let i = xg_jn;
    while i > 0 fuel XG_JMAX {
        i = i - 1;
        let j = xg_j + XG_JE * i;
        xg_cp128(xg_cellp(load64(j)), j + 8);
    }
    xg_jn = 0;
    xg_cpn = 0;
    xg_tn = 0;
    xg_blk = 0;
    return 0;
}

@span(c, 128, old, 128) fn xg_put_acct(b: XwOpen, kid: u64, c: u64, old: u64) -> u64 {
    let r = xw_put(b, kid, XsKind.ABal, c + XG_C_VAL, old + XG_C_VAL);
    xc_word(bufaddr(xg_v), load64(c + XG_C_NONCE));
    xc_word(bufaddr(xg_o1), load64(old + XG_C_NONCE));
    r = r | xw_put(b, kid, XsKind.ANonce, bufaddr(xg_v), bufaddr(xg_o1));
    r = r | xw_put(b, kid, XsKind.ACh, c + XG_C_CH, old + XG_C_CH);
    if v3t_zero(c + XG_C_CC) == 0 || v3t_eq32(c + XG_C_CC, 32, 0, old + XG_C_CC, 32, 0) == 0 {
        r = r | xw_put(b, kid, XsKind.Acc, c + XG_C_CC, old + XG_C_CC);
    }
    return r;
}

fn xg_emit(o: XsOwn, b: XwOpen) -> u64 {
    if xg_on == 0 || xg_blk == 0 {
        return 0;
    }
    let i = 0;
    while i < xg_tn fuel XG_TMAX {
        let t = xg_t + XG_JE * i;
        let kid = load64(t);
        let old = t + 8;
        let c = xg_cellp(kid);
        let r = 0;
        if xk_kind(kid) == XsKind.Slot {
            let ak = xk_find(o, xk_addr(kid), bufaddr(xg_z), XsKind.ABal);
            let dead = 0;
            if ak != 0 {
                let a = xg_cellp(ak);
                if (load64(a + XG_C_FL) & XG_F_DEL) != 0 && load64(c + XG_C_SEQ) < load64(a + XG_C_SEQ) {
                    dead = 1;
                }
            }
            if dead == 1 {
                xg_count(4, 1);
            } else {
                r = xw_put(b, kid, XsKind.Slot, c + XG_C_VAL, old + XG_C_VAL);
                xg_count(3, 1);
            }
        } else {
            if (load64(c + XG_C_FL) & XG_F_DEL) != 0 {
                r = xw_put(b, kid, XsKind.Del, bufaddr(xg_z), bufaddr(xg_z));
            }
            r = r | xg_put_acct(b, kid, c, old);
            xg_count(3, 1);
        }
        if r != 0 {
            xg_bad(8);
        }
        i = i + 1;
    }
    let k = 0;
    while k < xg_tn fuel XG_TMAX {
        let c2 = xg_cellp(load64(xg_t + XG_JE * k));
        store64(c2 + XG_C_FL, load64(c2 + XG_C_FL) & (18446744073709551615 - XG_F_DEL));
        k = k + 1;
    }
    xg_tn = 0;
    xg_jn = 0;
    xg_cpn = 0;
    return 0;
}
