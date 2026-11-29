// xe_fp.tl: general-tier footprints on the leader (prefix xfp_;
// docs/engine/xe_state_iface.md "Footprints"). Admission (xe_adm.tl
// xe_adm_fps) keeps a general-tier record's footprint, gen0's depth-0
// storage keys of the spec-defined op its one call runs, in a slot of
// region XM_R_FP (xe_rec.tl's layout) and the slot id at the record's
// XR_FP_SLOT. Before a block's general transactions run, the leader (the
// owner of xe's key table, xe_st.tl) interns each record's entries
// (xfp_intern: xk_intern_fp), so every key the op touches has a kid, and
// L's fill can read it from the cold tier, before the op runs. The kids
// stay in this block's array (xfp_kid: kid | the entry's flag byte << 32,
// as xk_intern_fp gives them) for the scheduler: record j's (in the order
// interned) are xfp_rec_first(j) .. + xfp_rec_count(j). Execution is
// unchanged: nothing reads them yet.
//
//   xfp_begin()             a block's arrays and counters reset
//   xfp_on() -> 0 / 1       1 when this process owns xe's key table
//                           (xs_isown) and region XM_R_FP is mapped
//   xfp_intern(o, rec)      a general record's footprint interned: its kids
//   xfp_skip(n)             n general records not interned (xfp_on 0)
//   xfp_summary(), xfp_result()
//                           the XP line's (the block's) and the RESULT
//                           line's (the run's) " xfp_n= xfp_keys= xfp_none=
//                           xfp_skip= xfp_full=": general records with a
//                           footprint interned, the keys interned, general
//                           records without a footprint, general records
//                           not interned (no key table here), keys the key
//                           table had no room for
//
// The node's pipeline (xe_pipe.tl xpp_fp) asks this before each block's
// general segment. Its records are xe_src.tl's (the v0 feed, not
// admission's, and TL_XE=3 keeps its mark in the same word: xe_x3.tl
// x3_mark) and it opens no key table, so there every general record counts
// as xfp_skip until admission feeds the pipeline with the key table open.

const XFP_KN = 262144;               // kids a block keeps: XFP_RN x XFP_EMAX
const XFP_RN = 32768;                // general records a block (PR_MAXTX)
const XFP_SITE = 1401;               // xs_own's site

var xfp_buf: [u8; 6144];             // a slot's entries, as xk_intern_fp takes them
var xfp_kb: [u8; 384];               // its kids
var xfp_kid: [u64; 262144];          // the block's kids, in the order interned
var xfp_ro: [u64; 32769];            // record j's first kid in xfp_kid; xfp_ro[xfp_nr] = xfp_nk
@range(32768) var xfp_nr: u64;       // records kept this block
@range(262144) var xfp_nk: u64;      // kids kept this block
var xfp_l_n: u64;                    // this block's counters
var xfp_l_keys: u64;
var xfp_l_none: u64;
var xfp_l_skip: u64;
var xfp_l_full: u64;
var xfp_t_n: u64;                    // the run's
var xfp_t_keys: u64;
var xfp_t_none: u64;
var xfp_t_skip: u64;
var xfp_t_full: u64;
var xfp_w: [u8; 64] = "xfp_n xfp_keys xfp_none xfp_skip xfp_full ";
var xfp_touched: u64;                // 1 once xfp_touch wrote the arrays' pages

// 1 when this process owns xe's key table and region XM_R_FP is mapped.
@total fn xfp_on() -> u64 {
    if xs_isown() == 0 || xm_isopen() == 0 || xm_len(XM_R_FP) < XFP_REGB {
        return 0;
    }
    return 1;
}

// Writes every 4 KiB page of the block's arrays once (each word with its
// own value), the first time the key table is here, so their faults happen
// then, not in a later block.
@total fn xfp_touch() -> u64 {
    if xfp_touched == 1 || xfp_on() == 0 {
        return 0;
    }
    xfp_touched = 1;
    let i = 0;
    while i < XFP_KN fuel 512 {
        xfp_kid[i] = xfp_kid[i];
        i = i + 512;
    }
    i = 0;
    while i < XFP_RN fuel 64 {
        xfp_ro[i] = xfp_ro[i];
        i = i + 512;
    }
    return 0;
}

// A block: its kids and counters from zero.
@total fn xfp_begin() -> u64 {
    xfp_touch();
    xfp_nr = 0;
    xfp_nk = 0;
    xfp_ro[0] = 0;
    xfp_l_n = 0;
    xfp_l_keys = 0;
    xfp_l_none = 0;
    xfp_l_skip = 0;
    xfp_l_full = 0;
    return 0;
}

// n general records of the block not interned (no key table here).
@total fn xfp_skip(n: u64) -> u64 {
    xfp_l_skip = wadd(xfp_l_skip, n);
    xfp_t_skip = wadd(xfp_t_skip, n);
    return 0;
}

// A general record without a footprint: 0.
@total fn xfp_none1() -> u64 {
    xfp_l_none = wadd(xfp_l_none, 1);
    xfp_t_none = wadd(xfp_t_none, 1);
    return 0;
}

// Record rec's footprint into xe's key table (o: its owner), before its
// transaction runs: its kids, kept as the block's next record's; 0 for a
// hot record, and 0 counted as none for a record without a slot (or no
// region).
@span(rec, XR_SZ) fn xfp_intern(o: XsOwn, rec: u64) -> u64 {
    if (xr_flags(rec) & XR_F_HOT) != 0 {
        return 0;                    // the hot shape: the word is its seen kid
    }
    let s = xr_fp_slot(rec);
    if s >= XFP_NS || xm_isopen() == 0 || xm_len(XM_R_FP) < XFP_REGB {
        return xfp_none1();
    }
    let reg = xm_at(XM_R_FP, XFP_REGB);
    let n = load64(reg + 8 * s);
    if n == 0 || n > XFP_EMAX {
        return xfp_none1();
    }
    let e = reg + XFP_CW + XFP_SLB * s;
    let b = bufaddr(xfp_buf);
    let w = 0;
    while w < 16 * n && w < 128 fuel 128 {
        store64(b + 8 * w, load64(e + 8 * w));
        w = w + 1;
    }
    let kb = bufaddr(xfp_kb);
    let got = xk_intern_fp(o, b, n, kb);
    if got > n {
        got = n;
    }
    // the block's array (a record past XFP_RN, or kids past XFP_KN, is
    // interned but not kept)
    let r = xfp_nr;
    let k = xfp_nk;
    if r < XFP_RN && k <= XFP_KN - XFP_EMAX {
        let i = 0;
        while i < got && i < XFP_EMAX fuel 8 {
            xfp_kid[k + i] = load64(kb + 8 * i);
            i = i + 1;
        }
        xfp_nk = k + got;
        xfp_nr = r + 1;
        xfp_ro[r + 1] = k + got;
    }
    xfp_l_n = wadd(xfp_l_n, 1);
    xfp_t_n = wadd(xfp_t_n, 1);
    xfp_l_keys = wadd(xfp_l_keys, got);
    xfp_t_keys = wadd(xfp_t_keys, got);
    if got < n {
        xfp_l_full = wadd(xfp_l_full, n - got);
        xfp_t_full = wadd(xfp_t_full, n - got);
    }
    return got;
}

// The block's records kept, record j's first kid and kid count, and kid i
// (kid | the entry's flag byte << 32).
@total fn xfp_rec_n() -> u64 {
    return xfp_nr;
}

@total fn xfp_rec_first(j: u64) -> u64 {
    if j >= xfp_nr {
        return xfp_nk;
    }
    return xfp_ro[j];
}

@total fn xfp_rec_count(j: u64) -> u64 {
    if j >= xfp_nr {
        return 0;
    }
    return wsub(xfp_ro[j + 1], xfp_ro[j]);
}

@total fn xfp_kid_at(i: u64) -> u64 {
    if i >= xfp_nk {
        return 0;
    }
    return xfp_kid[i];
}

// Word k of xfp_w, then "=" v.
fn xfp_kv(k: u64, v: u64) -> u64 {
    put(' ');
    let i = 0;
    let wd = 0;
    while i < 64 && wd <= k fuel 64 {
        let c = xfp_w[i];
        if c == ' ' {
            wd = wd + 1;
        } else if wd == k {
            put(c);
        }
        i = i + 1;
    }
    put('=');
    put_num(v);
    return 0;
}

// The XP line's: the last block's counters.
fn xfp_summary() -> u64 {
    xfp_kv(0, xfp_l_n);
    xfp_kv(1, xfp_l_keys);
    xfp_kv(2, xfp_l_none);
    xfp_kv(3, xfp_l_skip);
    xfp_kv(4, xfp_l_full);
    return 0;
}

// The RESULT line's: the run's.
fn xfp_result() -> u64 {
    xfp_kv(0, xfp_t_n);
    xfp_kv(1, xfp_t_keys);
    xfp_kv(2, xfp_t_none);
    xfp_kv(3, xfp_t_skip);
    xfp_kv(4, xfp_t_full);
    return 0;
}
