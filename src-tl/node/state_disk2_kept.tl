// state_disk2_kept.tl: one root per block for STATE_FILES=disk2
// (docs/DISK_NODE.md 4.1), prefix sd2k_. node/state_disk2.tl keeps each
// sealed block's rooted batch as an unfinalized delta layer
// (store/v2_wal.tl v2_keep_root) instead of dropping it, so the next block
// is staged only with what changed over it, and a finalized block whose
// state is the bottom kept layer is made durable without another root
// (v2_finalize_kept). This file holds what the binding needs to decide
// that: per kept layer, every record its batch staged, sorted by record
// pointer, with the record's value after the batch and (when known) its
// value in the base the batch was rooted over.
//
// The invariant the binding keeps: the tables' state is the store's
// committed state, then every kept layer in order, then every listed
// record at its current value (a push clears the lists; every write and
// every overlay switch lists what it changes). So a root may stage only
// the listed records whose value differs from the kept layers' (sd2k_skip),
// and a finalized block's state is the bottom layer's exactly when every
// listed record and every record of the layers above it holds the value
// the store has once only the bottom layer is applied (sd2k_chk_listed,
// sd2k_chk_layers); otherwise the binding drops every kept layer, lists
// their records again and roots the block from staging.
//
// Values are compared in one 112-byte form: an account's exists, nonce,
// balance, code hash and commitment as state.tl's record holds them from
// ST_A_EXISTS; a slot's 32-byte value, then zeros. A record's base value is
// known when a lower kept layer holds it (that layer's value after), or
// when it was first listed inside the block being kept (its journal value
// before the block, or its value now if the block's journal no longer has
// it: a reverted write).
//
// Checked: the entry arena, the scratch and the sort indices are span
// globals read through accessors that halt outside them; the record and
// journal fields come through the @trusted leaves below (rows in
// ARCHITECTURE.md's trusted table).

const SD2K_LMAX = 16;
const SD2K_E = 256;               // ptr | kind | flags (1 known, 2 from the journal) | PRE before | after 112 | before 112
const SD2K_ECAP = 4194304;
const SD2K_EB = 1073741824;       // SD2K_ECAP * SD2K_E
const SD2K_IB = 16777216;         // SD2K_ECAP u32
const SD2K_CCAP = 1048576;
const SD2K_CB = 8388608;
const SD2K_V = 112;
const SD2K_NONE = 18446744073709551615;
const SD2K_HALT = 88;

var sd2k_ready: u64;
var sd2k_e: u64;                  // SD2K_EB: the kept layers' entries, bottom layer first
var sd2k_t: u64;                  // SD2K_EB: a push's entries before the sort
var sd2k_ix: u64;                 // SD2K_IB
var sd2k_ix2: u64;                // SD2K_IB
var sd2k_cd: u64;                 // SD2K_CB: the kept layers' code entries, then a push's
@range(17) var sd2k_m: u64;
var sd2k_ls: [u64; 16];           // layer l: first entry, entries, block, first code, codes
var sd2k_ln: [u64; 16];
var sd2k_lb: [u64; 16];
var sd2k_cs: [u64; 16];
var sd2k_cn: [u64; 16];
@range(4194305) var sd2k_hw: u64;
@range(1048577) var sd2k_chw: u64;
@range(4194305) var sd2k_tn: u64;
@range(1048577) var sd2k_tcn: u64;
var sd2k_cur: [u8; 112];
var sd2k_imp: [u8; 112];
var sd2k_jb: [u8; 112];
// counters
var sd2k_pushes: u64;
var sd2k_fast: u64;
var sd2k_falls: u64;
var sd2k_skips: u64;

@total fn sd2k_halt(code: u64) -> u64 {
    exit(code);
    return 0;
}

@once fn sd2k_init() -> u64 {
    if sd2k_ready == 1 {
        return 0;
    }
    sd2k_e = mpt_block(SD2K_EB, 1);
    sd2k_t = mpt_block(SD2K_EB, 1);
    sd2k_ix = mpt_block(SD2K_IB, 1);
    sd2k_ix2 = mpt_block(SD2K_IB, 1);
    sd2k_cd = mpt_block(SD2K_CB, 1);
    sd2k_ready = 1;
    return 0;
}

@total fn sd2k_reset() -> u64 {
    sd2k_m = 0;
    sd2k_hw = 0;
    sd2k_chw = 0;
    sd2k_tn = 0;
    sd2k_tcn = 0;
    return 0;
}

@total fn sd2k_count() -> u64 {
    return sd2k_m;
}

// --- the record and journal fields (state.tl's tables) ------------------------

@trusted("a is a state.tl account record (ST_A_SIZE bytes, ST_A_EXISTS + 112 <= ST_A_SIZE): its exists, nonce, balance, code hash and commitment words copied to the 112-byte span dst") @span(dst, 112) fn sd2k_rec_a(a: u64, dst: u64) -> u64 {
    let i = 0;
    while i < 112 fuel 14 {
        store64(dst + i, load64(a + ST_A_EXISTS + i));
        i = i + 8;
    }
    return 0;
}

@trusted("s is a state.tl slot record (ST_S_SIZE bytes): its 32-byte value at ST_S_VAL, then 80 zero bytes, to the 112-byte span dst") @span(dst, 112) fn sd2k_rec_s(s: u64, dst: u64) -> u64 {
    let i = 0;
    while i < 112 fuel 14 {
        if i < 32 {
            store64(dst + i, load64(s + ST_S_VAL + i));
        } else {
            store64(dst + i, 0);
        }
        i = i + 8;
    }
    return 0;
}

@trusted("p is a state.tl record of kind 1 (account) or 2 (slot): 1 when node/state_disk2.tl's lists hold it (ST_A_SRNEW, ST_S_PSEQ nonzero)") fn sd2k_listed(p: u64, kind: u64) -> u64 {
    if kind == 1 {
        if load64(p + ST_A_SRNEW) != 0 {
            return 1;
        }
        return 0;
    }
    if load64(p + ST_S_PSEQ) != 0 {
        return 1;
    }
    return 0;
}

@trusted("a is a state.tl account record: its ST_A_PRE word") fn sd2k_pre(a: u64) -> u64 {
    return load64(a + ST_A_PRE);
}

@trusted("state.tl's journal (st_j, st_jn records of ST_J_REC bytes): its record count") fn sd2k_jn() -> u64 {
    return st_jn;
}

@trusted("j < st_jn: journal record j's kind (1 account, 2 slot)") fn sd2k_jkind(j: u64) -> u64 {
    if j >= st_jn {
        return 0;
    }
    return load64(st_j + ST_J_REC * j);
}

@trusted("j < st_jn: journal record j's record pointer") fn sd2k_jptr(j: u64) -> u64 {
    if j >= st_jn {
        return 0;
    }
    return load64(st_j + ST_J_REC * j + 8);
}

@trusted("j < st_jn: journal record j's value before (exists, nonce, balance, code hash, commitment of an account; a slot's value, then zeros) to the 112-byte span dst, laid out as sd2k_rec_a / sd2k_rec_s") @span(dst, 112) fn sd2k_jval(j: u64, dst: u64) -> u64 {
    if j >= st_jn {
        return 0;
    }
    let r = st_j + ST_J_REC * j;
    let i = 0;
    while i < 112 fuel 14 {
        store64(dst + i, 0);
        i = i + 8;
    }
    if load64(r) == 1 {
        store64(dst, load64(r + 24) & 1);
        store64(dst + 8, load64(r + 16));
        i = 0;
        while i < 96 fuel 12 {
            store64(dst + 16 + i, load64(r + 32 + i));
            i = i + 8;
        }
    } else {
        i = 0;
        while i < 32 fuel 4 {
            store64(dst + i, load64(r + 32 + i));
            i = i + 8;
        }
    }
    return 0;
}

// The record's value now, in the 112-byte form, at dst.
@span(dst, 112) fn sd2k_now(p: u64, kind: u64, dst: u64) -> u64 {
    if kind == 1 {
        return sd2k_rec_a(p, dst);
    }
    return sd2k_rec_s(p, dst);
}

// --- entries ---------------------------------------------------------------------

@span(return, SD2K_E) fn sd2k_ep(i: u64) -> u64 {
    if sd2k_e == 0 || i >= SD2K_ECAP {
        exit(SD2K_HALT);
    }
    return mpt_sl(sd2k_e, SD2K_EB, i * SD2K_E, SD2K_E);
}

@span(return, SD2K_E) fn sd2k_tp(i: u64) -> u64 {
    if sd2k_t == 0 || i >= SD2K_ECAP {
        exit(SD2K_HALT);
    }
    return mpt_sl(sd2k_t, SD2K_EB, i * SD2K_E, SD2K_E);
}

fn sd2k_ixr(a: u64, i: u64) -> u64 {
    if i >= SD2K_ECAP {
        exit(SD2K_HALT);
    }
    if a == 0 {
        if sd2k_ix == 0 {
            exit(SD2K_HALT);
        }
        return pf_r32(sd2k_ix, SD2K_IB, 4 * i);
    }
    if sd2k_ix2 == 0 {
        exit(SD2K_HALT);
    }
    return pf_r32(sd2k_ix2, SD2K_IB, 4 * i);
}

fn sd2k_ixw(a: u64, i: u64, v: u64) -> u64 {
    if i >= SD2K_ECAP {
        exit(SD2K_HALT);
    }
    if a == 0 {
        if sd2k_ix == 0 {
            exit(SD2K_HALT);
        }
        return pf_w32(sd2k_ix, SD2K_IB, 4 * i, v & 0xFFFFFFFF);
    }
    if sd2k_ix2 == 0 {
        exit(SD2K_HALT);
    }
    return pf_w32(sd2k_ix2, SD2K_IB, 4 * i, v & 0xFFFFFFFF);
}

fn sd2k_cdr(i: u64) -> u64 {
    if sd2k_cd == 0 || i >= SD2K_CCAP {
        exit(SD2K_HALT);
    }
    return pf_r64(sd2k_cd, SD2K_CB, 8 * i);
}

fn sd2k_cdw(i: u64, v: u64) -> u64 {
    if sd2k_cd == 0 || i >= SD2K_CCAP {
        exit(SD2K_HALT);
    }
    return pf_w64(sd2k_cd, SD2K_CB, 8 * i, v);
}

@span(e, SD2K_E) fn sd2k_ptr(e: u64) -> u64 {
    return pf_r64(e, SD2K_E, 0);
}

@span(e, SD2K_E, return, 112) fn sd2k_after(e: u64) -> u64 {
    return mpt_sl(e, SD2K_E, 32, SD2K_V);
}

@span(e, SD2K_E, return, 112) fn sd2k_before(e: u64) -> u64 {
    return mpt_sl(e, SD2K_E, 144, SD2K_V);
}

// Layer l's entry of record p, or SD2K_NONE.
fn sd2k_find(l: u64, p: u64) -> u64 {
    if l >= sd2k_m || l >= SD2K_LMAX {
        return SD2K_NONE;
    }
    let lo = sd2k_ls[l];
    let hi = wadd(lo, sd2k_ln[l]);
    let it = 0;
    while lo < hi && it < 64 fuel 64 {
        it = it + 1;
        let mid = wadd(lo, wsub(hi, lo) / 2);
        let q = sd2k_ptr(sd2k_ep(mid));
        if q == p {
            return mid;
        }
        if q < p {
            lo = wadd(mid, 1);
        } else {
            hi = mid;
        }
    }
    return SD2K_NONE;
}

// The entry of record p in the highest kept layer that holds it, or
// SD2K_NONE.
fn sd2k_top(p: u64) -> u64 {
    let l = sd2k_m;
    while l > 0 fuel SD2K_LMAX {
        l = l - 1;
        let i = sd2k_find(l, p);
        if i != SD2K_NONE {
            return i;
        }
    }
    return SD2K_NONE;
}

// Record p's value once only the bottom kept layer is applied, to dst: 1,
// or 0 when it is not known.
@span(dst, 112) fn sd2k_imp1(p: u64, dst: u64) -> u64 {
    let i = sd2k_find(0, p);
    if i != SD2K_NONE {
        rlp_copy_from(dst, 112, 0, sd2k_after(sd2k_ep(i)), 112, 0, 112);
        return 1;
    }
    let l = 1;
    while l < sd2k_m && l < SD2K_LMAX fuel SD2K_LMAX {
        let j = sd2k_find(l, p);
        if j != SD2K_NONE {
            let e = sd2k_ep(j);
            if (pf_r64(e, SD2K_E, 16) & 1) == 0 {
                return 0;
            }
            rlp_copy_from(dst, 112, 0, sd2k_before(e), 112, 0, 112);
            return 1;
        }
        l = l + 1;
    }
    return 0;
}

// 1 when record p (kind) holds the value the kept layers give it: staging
// it again would change nothing.
fn sd2k_skip(p: u64, kind: u64) -> u64 {
    if sd2k_m == 0 {
        return 0;
    }
    let i = sd2k_top(p);
    if i == SD2K_NONE {
        return 0;
    }
    let cur = bufaddr(sd2k_cur);
    sd2k_now(p, kind, cur);
    if mem_eq(cur, sd2k_after(sd2k_ep(i)), SD2K_V) == 1 {
        sd2k_skips = wadd(sd2k_skips, 1);
        return 1;
    }
    return 0;
}

// --- a push -----------------------------------------------------------------------

// A new push: its entries and codes collected by sd2k_add and sd2k_code.
@total fn sd2k_begin() -> u64 {
    sd2k_tn = 0;
    sd2k_tcn = 0;
    return 0;
}

// Record p (kind 1 account, 2 slot), staged by the batch being kept; inb 1
// when it was first listed inside the block: 0, or 1 when there is no room.
fn sd2k_add(p: u64, kind: u64, inb: u64) -> u64 {
    sd2k_init();
    if sd2k_tn >= SD2K_ECAP || wadd(sd2k_hw, sd2k_tn) >= SD2K_ECAP {
        return 1;
    }
    let e = sd2k_tp(sd2k_tn);
    pf_zero(e, SD2K_E);
    pf_w64(e, SD2K_E, 0, p);
    pf_w64(e, SD2K_E, 8, kind);
    if kind == 1 {
        pf_w64(e, SD2K_E, 24, sd2k_pre(p));
    }
    let a = sd2k_after(e);
    sd2k_now(p, kind, a);
    let t = sd2k_top(p);
    if t != SD2K_NONE {
        rlp_copy_from(sd2k_before(e), 112, 0, sd2k_after(sd2k_ep(t)), 112, 0, 112);
        pf_w64(e, SD2K_E, 16, 1);
    } else if inb == 1 {
        rlp_copy_from(sd2k_before(e), 112, 0, a, 112, 0, 112);
        pf_w64(e, SD2K_E, 16, 3);
    }
    sd2k_tn = sd2k_tn + 1;
    return 0;
}

// Code entry c staged by the batch being kept: 0, or 1 when there is no room.
fn sd2k_code(c: u64) -> u64 {
    sd2k_init();
    if sd2k_tcn >= SD2K_CCAP || wadd(sd2k_chw, sd2k_tcn) >= SD2K_CCAP {
        return 1;
    }
    sd2k_cdw(wadd(sd2k_chw, sd2k_tcn), c);
    sd2k_tcn = sd2k_tcn + 1;
    return 0;
}

// The push's entries sorted by record pointer (indices in sd2k_ix).
fn sd2k_sort(n: u64) -> u64 {
    if n > SD2K_ECAP {
        return sd2k_halt(SD2K_HALT);
    }
    let i = 0;
    while i < n && i < SD2K_ECAP fuel SD2K_ECAP {
        sd2k_ixw(0, i, i);
        i = i + 1;
    }
    let w = 1;
    let src = 0;
    let it = 0;
    while w < n && it < 64 fuel 64 {
        it = it + 1;
        let lo = 0;
        let it2 = 0;
        while lo < n && it2 < SD2K_ECAP fuel SD2K_ECAP {
            it2 = it2 + 1;
            let mid = wadd(lo, w);
            if mid > n {
                mid = n;
            }
            let hi = wadd(mid, w);
            if hi > n {
                hi = n;
            }
            let a = lo;
            let b = mid;
            let k = lo;
            while k < hi && k < SD2K_ECAP fuel SD2K_ECAP {
                let take = 0;
                if a < mid && b < hi {
                    if sd2k_ptr(sd2k_tp(sd2k_ixr(src, b))) < sd2k_ptr(sd2k_tp(sd2k_ixr(src, a))) {
                        take = 1;
                    }
                } else if b < hi {
                    take = 1;
                }
                if take == 1 {
                    sd2k_ixw(1 - src, k, sd2k_ixr(src, b));
                    b = wadd(b, 1);
                } else {
                    sd2k_ixw(1 - src, k, sd2k_ixr(src, a));
                    a = wadd(a, 1);
                }
                k = k + 1;
            }
            lo = hi;
        }
        src = 1 - src;
        w = wmul(w, 2);
    }
    if src == 1 {
        let q = 0;
        while q < n && q < SD2K_ECAP fuel SD2K_ECAP {
            sd2k_ixw(0, q, sd2k_ixr(1, q));
            q = q + 1;
        }
    }
    return 0;
}

// The push kept as the newest layer, block's, once the engine kept its
// rooted batch (v2_keep_root): 0, or the engine's code (nothing kept).
fn sd2k_commit(block: u64) -> u64 {
    sd2k_init();
    if sd2k_m >= SD2K_LMAX {
        return 9;
    }
    let rc = sl2_keep(block);
    if rc != 0 {
        return rc;
    }
    let n = sd2k_tn;
    if n > SD2K_ECAP || sd2k_hw > SD2K_ECAP - n {
        return sd2k_halt(SD2K_HALT);
    }
    sd2k_sort(n);
    let base = sd2k_hw;
    let i = 0;
    while i < n && i < SD2K_ECAP fuel SD2K_ECAP {
        rlp_copy_from(sd2k_ep(wadd(base, i)), SD2K_E, 0, sd2k_tp(sd2k_ixr(0, i)), SD2K_E, 0, SD2K_E);
        i = i + 1;
    }
    let l = sd2k_m;
    sd2k_ls[l] = base;
    sd2k_ln[l] = n;
    sd2k_lb[l] = block;
    sd2k_cs[l] = sd2k_chw;
    sd2k_cn[l] = sd2k_tcn;
    sd2k_m = l + 1;
    // the base value of a record first listed in the block: the journal's
    // value before it, where the journal still holds the record
    let jb = bufaddr(sd2k_jb);
    let jn = sd2k_jn();
    let j = 0;
    while j < jn && j < 1099511627776 fuel 1099511627776 {
        let x = sd2k_find(l, sd2k_jptr(j));
        if x != SD2K_NONE {
            let e = sd2k_ep(x);
            if pf_r64(e, SD2K_E, 16) == 3 && pf_r64(e, SD2K_E, 8) == sd2k_jkind(j) {
                sd2k_jval(j, jb);
                rlp_copy_from(sd2k_before(e), 112, 0, jb, 112, 0, 112);
                pf_w64(e, SD2K_E, 16, 1);
            }
        }
        j = j + 1;
    }
    let nh = wadd(base, n);
    let nc = wadd(sd2k_chw, sd2k_tcn);
    if nh > SD2K_ECAP || nc > SD2K_CCAP {
        return sd2k_halt(SD2K_HALT);
    }
    sd2k_hw = nh;
    sd2k_chw = nc;
    sd2k_tcn = 0;
    sd2k_tn = 0;
    sd2k_pushes = wadd(sd2k_pushes, 1);
    return 0;
}

// --- finalize -------------------------------------------------------------------

// The bottom kept layer's block, or SD2K_NONE.
fn sd2k_bottom_block() -> u64 {
    if sd2k_m == 0 {
        return SD2K_NONE;
    }
    return sd2k_lb[0];
}

// Listed record p (kind): 1 when its value now is the one it has once only
// the bottom kept layer is applied.
fn sd2k_chk_listed(p: u64, kind: u64) -> u64 {
    let imp = bufaddr(sd2k_imp);
    if sd2k_imp1(p, imp) == 0 {
        return 0;
    }
    let cur = bufaddr(sd2k_cur);
    sd2k_now(p, kind, cur);
    return mem_eq(cur, imp, SD2K_V);
}

// 1 when every unlisted record of a kept layer holds the value it has once
// only the bottom one is applied (the listed ones sd2k_chk_listed checks).
fn sd2k_chk_layers() -> u64 {
    let imp = bufaddr(sd2k_imp);
    let l = 0;
    while l < sd2k_m && l < SD2K_LMAX fuel SD2K_LMAX {
        let s = sd2k_ls[l];
        let n = sd2k_ln[l];
        let i = 0;
        while i < n && i < SD2K_ECAP fuel SD2K_ECAP {
            let e = sd2k_ep(wadd(s, i));
            let p = sd2k_ptr(e);
            if sd2k_listed(p, pf_r64(e, SD2K_E, 8)) == 0 {
                let t = sd2k_top(p);
                if t == SD2K_NONE || sd2k_imp1(p, imp) == 0 {
                    return 0;
                }
                if mem_eq(sd2k_after(sd2k_ep(t)), imp, SD2K_V) == 0 {
                    return 0;
                }
            }
            i = i + 1;
        }
        l = l + 1;
    }
    return 1;
}

// The bottom kept layer gone (its block final): the layers above move down.
fn sd2k_drop_bottom() -> u64 {
    if sd2k_m == 0 {
        return 0;
    }
    let n0 = sd2k_ln[0];
    let c0 = sd2k_cn[0];
    if n0 > sd2k_hw || c0 > sd2k_chw {
        return sd2k_halt(SD2K_HALT);
    }
    let rest = sd2k_hw - n0;
    let i = 0;
    while i < rest && i < SD2K_ECAP fuel SD2K_ECAP {
        rlp_copy_from(sd2k_ep(i), SD2K_E, 0, sd2k_ep(wadd(i, n0)), SD2K_E, 0, SD2K_E);
        i = i + 1;
    }
    let crest = sd2k_chw - c0;
    let k = 0;
    while k < crest && k < SD2K_CCAP fuel SD2K_CCAP {
        sd2k_cdw(k, sd2k_cdr(wadd(k, c0)));
        k = k + 1;
    }
    let l = 1;
    while l < sd2k_m && l < SD2K_LMAX fuel SD2K_LMAX {
        sd2k_ls[l - 1] = wsub(sd2k_ls[l], n0);
        sd2k_ln[l - 1] = sd2k_ln[l];
        sd2k_lb[l - 1] = sd2k_lb[l];
        sd2k_cs[l - 1] = wsub(sd2k_cs[l], c0);
        sd2k_cn[l - 1] = sd2k_cn[l];
        l = l + 1;
    }
    sd2k_m = sd2k_m - 1;
    sd2k_hw = rest;
    sd2k_chw = crest;
    sd2k_fast = wadd(sd2k_fast, 1);
    return 0;
}

// --- pop (the binding lists the top layer's records again first) -------------

@total fn sd2k_top_n() -> u64 {
    if sd2k_m == 0 || sd2k_m > SD2K_LMAX {
        return 0;
    }
    return sd2k_ln[sd2k_m - 1];
}

@span(return, SD2K_E) fn sd2k_top_e(j: u64) -> u64 {
    if sd2k_m == 0 || sd2k_m > SD2K_LMAX {
        return sd2k_halt(SD2K_HALT);
    }
    return sd2k_ep(wadd(sd2k_ls[sd2k_m - 1], j));
}

fn sd2k_top_ptr(j: u64) -> u64 {
    return pf_r64(sd2k_top_e(j), SD2K_E, 0);
}

fn sd2k_top_kind(j: u64) -> u64 {
    return pf_r64(sd2k_top_e(j), SD2K_E, 8);
}

fn sd2k_top_pre(j: u64) -> u64 {
    return pf_r64(sd2k_top_e(j), SD2K_E, 24);
}

@total fn sd2k_top_cn() -> u64 {
    if sd2k_m == 0 || sd2k_m > SD2K_LMAX {
        return 0;
    }
    return sd2k_cn[sd2k_m - 1];
}

fn sd2k_top_code(j: u64) -> u64 {
    if sd2k_m == 0 || sd2k_m > SD2K_LMAX {
        return sd2k_halt(SD2K_HALT);
    }
    return sd2k_cdr(wadd(sd2k_cs[sd2k_m - 1], j));
}

// The top kept layer's place in the arenas (its first entry, its entries,
// its first code, its codes), which sd2k_drop_top leaves as they are until
// the next push: state_disk2.tl's sd2_rekeep keeps a pending block again
// from them after a finalization from staging dropped every layer.
@total fn sd2k_top_first() -> u64 {
    if sd2k_m == 0 || sd2k_m > SD2K_LMAX {
        return 0;
    }
    return sd2k_ls[sd2k_m - 1];
}

@total fn sd2k_top_cfirst() -> u64 {
    if sd2k_m == 0 || sd2k_m > SD2K_LMAX {
        return 0;
    }
    return sd2k_cs[sd2k_m - 1];
}

@total fn sd2k_top_block() -> u64 {
    if sd2k_m == 0 || sd2k_m > SD2K_LMAX {
        return SD2K_NONE;
    }
    return sd2k_lb[sd2k_m - 1];
}

// Entry i of a dropped layer (its arena place, not yet reused) added to the
// push being made, its value after as the layer had it, its value before
// the record's value now (known: the base it is kept over is the state the
// tables hold): 0, or 1 when there is no room.
fn sd2k_readd(i: u64) -> u64 {
    sd2k_init();
    if sd2k_tn >= SD2K_ECAP || wadd(sd2k_hw, sd2k_tn) >= SD2K_ECAP {
        return 1;
    }
    let e = sd2k_tp(sd2k_tn);
    rlp_copy_from(e, SD2K_E, 0, sd2k_ep(i), SD2K_E, 0, SD2K_E);
    let p = sd2k_ptr(e);
    let kind = pf_r64(e, SD2K_E, 8);
    if kind == 1 {
        pf_w64(e, SD2K_E, 24, sd2k_pre(p));
    }
    sd2k_now(p, kind, sd2k_before(e));
    pf_w64(e, SD2K_E, 16, 1);
    sd2k_tn = sd2k_tn + 1;
    return 0;
}

// The top kept layer gone (the engine popped its batch).
fn sd2k_drop_top() -> u64 {
    if sd2k_m == 0 || sd2k_m > SD2K_LMAX {
        return 0;
    }
    let l = sd2k_m - 1;
    let h = sd2k_ls[l];
    let c = sd2k_cs[l];
    if h > SD2K_ECAP || c > SD2K_CCAP {
        return sd2k_halt(SD2K_HALT);
    }
    sd2k_hw = h;
    sd2k_chw = c;
    sd2k_m = l;
    sd2k_falls = wadd(sd2k_falls, 1);
    return 0;
}

// Counters: 0 pushes, 1 blocks finalized from a kept layer, 2 layers
// dropped, 3 records not staged again.
@total fn sd2k_stat(i: u64) -> u64 {
    if i == 0 {
        return sd2k_pushes;
    }
    if i == 1 {
        return sd2k_fast;
    }
    if i == 2 {
        return sd2k_falls;
    }
    return sd2k_skips;
}
