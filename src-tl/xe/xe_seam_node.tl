// xe_seam_node.tl: xe admission's seams (xe_adm.tl's header) in the node,
// prefix xsn_: the account index is xe_aix.tl's (xai_insert: admission is
// its one writer); until the kernel's committed columns and seen table are
// readable here, seen and balance are the reads adm_fast.tl's af_admit
// makes (tp_if_sload and tp_if_account through the node's state
// interface; the balance cached per head by sender index), and the token
// columns are admission's own (xe_adm_tcol: the kernel's token ids).
// xe_adm_plan / xe_adm_open put the pool in xe_mem.tl's region XM_R_RECS.

var xsn_ready: u64;            // 1 once xsn_init ran (xe_adm_plan, before the fork)
var xsn_path: [u8; 32];       // pathUSD 0x20c0.., the nonce precompile 0x4e4f4e4345..
var xsn_non: [u8; 32];
var xsn_ke: [u8; 32];         // keccak("")
var xsn_v: [u8; 32];
var xsn_bal: [u8; 32];
var xsn_ch: [u8; 32];
var xsn_sl: [u8; 32];
var xsn_mb: [u8; 64];
var xsn_403: [u8; 32];        // the TIP-403 registry 0x403c..
const XSN_BCM = 65535;        // the balance cache: 2^16 cells by sender index
var xsn_bc: [u64; 262144];
var xsn_hit: u64;             // its hits and misses
var xsn_miss: u64;

@insns(441)
@total fn xsn_init() -> u64 {
    if xsn_ready == 1 {
        return 0;
    }
    xsn_ready = 1;
    let p = bufaddr(xsn_path);
    let q = bufaddr(xsn_non);
    let i = 0;
    while i < 32 fuel 32 {
        store8(p + i, 0);
        store8(q + i, 0);
        i = i + 1;
    }
    store8(p, 0x20);
    store8(p + 1, 0xc0);
    store8(q, 0x4e);
    store8(q + 1, 0x4f);
    store8(q + 2, 0x4e);
    store8(q + 3, 0x43);
    store8(q + 4, 0x45);
    let g = bufaddr(xsn_403);
    i = 0;
    while i < 32 fuel 32 {
        store8(g + i, 0);
        i = i + 1;
    }
    store8(g, 0x40);
    store8(g + 1, 0x3c);
    // keccak("") = c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470
    let ke = bufaddr(xsn_ke);
    store64(ke, 0x3c23f7860146d2c5);
    store64(ke + 8, 0xc003c7dcb27d7e92);
    store64(ke + 16, 0x3b2782ca53b600e5);
    store64(ke + 24, 0x70a4855d04d8fa7b);
    return 0;
}

// The 8 big-endian bytes at p as a u64.
@insns(55)
@total @span(p, 8) fn xsn_be8(p: u64) -> u64 {
    let w = load64(p);
    return (w << 56) | ((w & 0xff00) << 40) | ((w & 0xff0000) << 24) | ((w & 0xff000000) << 8) | ((w >> 8) & 0xff000000) | ((w >> 24) & 0xff0000) | ((w >> 40) & 0xff00) | (w >> 56);
}

// --- the node's state reads: tp_if_sload and tp_if_account (exec/tempo.tl,
// the embedder's state interface over node/state_full.tl) and keccak256 (its
// JIT through call2) have no static bound, so the seams that make them
// (xe_adm_seen, xsn_bal_read, xe_adm_bal, xe_adm_hot) and admission's
// functions that call those (xad_hotq, xe_adm_one, xe_adm_batch) carry no
// @insns: nothing prices them on trust. B1's committed columns replace
// these reads.

// The committed seen[replay hash] at the NonceManager slot (32 bytes):
// its value, or 2^64 - 1 when it is wider or unreadable.
@span(slot, 32) fn xe_adm_seen(slot: u64) -> u64 {
    if xsn_ready == 0 {
        return 18446744073709551615;
    }
    let v = bufaddr(xsn_v);
    if tp_if_sload(bufaddr(xsn_non), slot, v) != IF_OK {
        return 18446744073709551615;
    }
    if xsn_be8(v) != 0 || xsn_be8(v + 8) != 0 || xsn_be8(v + 16) != 0 {
        return 18446744073709551615;
    }
    return xsn_be8(v + 24);
}

// The sender's committed pathUSD balance into out (u128 LE, saturated):
// 0, or XAD_R_ACCT when the sender has code or a read failed. The state's
// reads: the account (no code), then balances[a].
@span(a, 20, out, 16) fn xsn_bal_read(a: u64, out: u64) -> u64 {
    store64(out, 0);
    store64(out + 8, 0);
    if xsn_ready == 0 {
        return XAD_R_ACCT;
    }
    let ch = bufaddr(xsn_ch);
    if tp_if_account(a, bufaddr(xsn_bal), ch) != IF_OK {
        return XAD_R_ACCT;
    }
    let ke = bufaddr(xsn_ke);
    if load64(ch) != load64(ke) || load64(ch + 8) != load64(ke + 8) || load64(ch + 16) != load64(ke + 16) || load64(ch + 24) != load64(ke + 24) {
        return XAD_R_ACCT;
    }
    // balances[a]: keccak(pad32(a) || pad32(HD_T20_BALANCES))
    let mb = bufaddr(xsn_mb);
    let i = 0;
    while i < 8 fuel 8 {
        store64(mb + 8 * i, 0);
        i = i + 1;
    }
    i = 0;
    while i < 20 fuel 20 {
        store8(mb + 12 + i, load8(a + i));
        i = i + 1;
    }
    store8(mb + 63, HD_T20_BALANCES);
    let sl = bufaddr(xsn_sl);
    keccak256(mb, 64, sl);
    let v = bufaddr(xsn_v);
    if tp_if_sload(bufaddr(xsn_path), sl, v) != IF_OK {
        return XAD_R_ACCT;
    }
    if xsn_be8(v) != 0 || xsn_be8(v + 8) != 0 {
        store64(out, 18446744073709551615);
        store64(out + 8, 18446744073709551615);
        return 0;
    }
    store64(out, xsn_be8(v + 24));
    store64(out + 8, xsn_be8(v + 16));
    return 0;
}

// xe_adm_bal: xsn_bal_read cached per head (as adm_fast.tl's af_sc) in
// XSN_BC cells by sender index: head generation, idx + 1 | code << 32, lo,
// hi. Within one head the committed balance does not change (admission's
// pending debits cover the pool), so a sender's later transactions in the
// same head cost one line instead of two state reads and a keccak.
@span(a, 20, out, 16) fn xe_adm_bal(a: u64, idx: u64, out: u64) -> u64 {
    if idx >= XR_NOIDX {
        return xsn_bal_read(a, out) & 255;  // no account index: not cached
    }
    let g = xe_adm_hgen();
    let c = 4 * (idx & XSN_BCM);
    let k = wadd(idx, 1) & 4294967295;
    if g != 0 && xsn_bc[c] == g && (xsn_bc[c + 1] & 4294967295) == k {
        store64(out, xsn_bc[c + 2]);
        store64(out + 8, xsn_bc[c + 3]);
        xsn_hit = wadd(xsn_hit, 1);
        return xsn_bc[c + 1] >> 32;
    }
    let rc = xsn_bal_read(a, out) & 255;
    xsn_bc[c] = g;
    xsn_bc[c + 1] = k | (rc << 32);
    xsn_bc[c + 2] = load64(out);
    xsn_bc[c + 3] = load64(out + 8);
    xsn_miss = wadd(xsn_miss, 1);
    return rc;
}

@insns(1415)
@span(a, 20) fn xe_adm_idx(a: u64) -> u64 {
    return xai_insert(a);
}

// The kernel's token column (xe_adm.tl xe_adm_tcol: pathUSD 0, AlphaUSD 1,
// then the next two distinct tokens, first come; else XR_NOCOL).
@insns(113)
@span(a, 20) fn xe_adm_col(a: u64) -> u64 {
    return xe_adm_tcol(a);
}

// Before xm_open: the pool's region (XM_R_RECS, XAD_MEMB bytes on its own
// huge pages) and the general tier's footprints (XM_R_FP, XFP_REGB bytes:
// xe_rec.tl's layout), prefaulted with the rest by xm_open. 0, or 1.
@insns(551)
fn xe_adm_plan() -> u64 {
    xsn_init();
    if xm_plan(XM_R_RECS, XAD_MEMB, 2097152) != 0 {
        return 1;
    }
    return xm_plan(XM_R_FP, XFP_REGB, 2097152);
}

// After xm_open (and xai_init), in the admission process: admission over
// the regions.
@insns(884977)
fn xe_adm_open() -> u64 {
    xe_adm_init(xm_at(XM_R_RECS, XAD_MEMB));
    return xe_adm_fp_init();
}

// A general-tier op's storage footprint for admission (xe_adm.tl
// xe_adm_fps): node/import.tl's imp_fp_call, gen0's entries of the
// spec-defined TIP-20 op the call runs, XAD_NONE (PXS_NONE) when none.
@insns(321264)
@total @span(c20, 20, snd, 20, inp, n, out, 6144) fn xe_adm_fpc(c20: u64, snd: u64, inp: u64, n: u64, out: u64) -> u64 {
    return imp_fp_call(c20, snd, inp, n, out);
}

// 1 when the token at t may run the hot kind: its transfer policy is
// ALLOW_ALL (1), read as af_facts reads pathUSD's: the TIP-403 registry's
// binding (slot keccak(pad32(t) || pad32(4)): is_set byte 23, id bytes
// 24..31) when set, else the token's slot 7 bytes 4..11. A failed read: 0
// (the general tier).
@span(t, 20) fn xe_adm_hot(t: u64) -> u64 {
    if xsn_ready == 0 {
        return 0;
    }
    let mb = bufaddr(xsn_mb);
    let i = 0;
    while i < 8 fuel 8 {
        store64(mb + 8 * i, 0);
        i = i + 1;
    }
    i = 0;
    while i < 20 fuel 20 {
        store8(mb + 12 + i, load8(t + i));
        i = i + 1;
    }
    store8(mb + 63, 4);
    let sl = bufaddr(xsn_sl);
    keccak256(mb, 64, sl);
    let v = bufaddr(xsn_v);
    if tp_if_sload(bufaddr(xsn_403), sl, v) != IF_OK {
        return 0;
    }
    if load8(v + 23) != 0 {
        return xsn_be8(v + 24) == 1;
    }
    store64(sl, 0);
    store64(sl + 8, 0);
    store64(sl + 16, 0);
    store64(sl + 24, 0);
    store8(sl + 31, 7);
    if tp_if_sload(t, sl, v) != IF_OK {
        return 0;
    }
    return xsn_be8(v + 4) == 1;
}

// ---- admission's reads ahead (xe_in.tl xin_drain1) ---------------------------
// Before a worker's run is admitted, xe_adm_pf queues for each record the
// state keys xe_adm_one will read on xe_nst.tl's prefetch seam (xn_pf,
// xn_pf_acct), and xin_drain1 issues them in one xn_pf_flush: over disk3
// (xe_nst_d3.tl) one io_uring batch for the keys the record table lacks,
// so the reads that follow find them resident; on the in-memory state
// every call is a no-op (xn_pf_on 0: xin_drain1 skips the pass). The keys:
// the seen slot (xe_adm_seen); the sender's account and pathUSD balance
// slot (xsn_bal_read) unless xe_adm_bal's cache holds the sender for this
// head; the token's policy slots (xe_adm_hot: its TIP-403 binding and its
// slot 7) unless admission's verdict cache (xad_hotq) holds the token.
// Hints only: every read returns what it would without them.
var xsn_pm: [u8; 64];          // a mapping slot's preimage
var xsn_ps: [u8; 32];          // the slot queued

// keccak(pad32(a) || pad32(tag)) into xsn_ps: the slot of mapping slot tag
// at key a.
@span(a, 20) fn xsn_pf_mslot(a: u64, tag: u64) -> u64 {
    let mb = bufaddr(xsn_pm);
    let i = 0;
    while i < 8 fuel 8 {
        store64(mb + 8 * i, 0);
        i = i + 1;
    }
    i = 0;
    while i < 20 fuel 20 {
        store8(mb + 12 + i, load8(a + i));
        i = i + 1;
    }
    store8(mb + 63, tag & 255);
    keccak256(mb, 64, bufaddr(xsn_ps));
    return 0;
}

// 1 when xe_adm_bal would answer the sender with index si from its cache.
@total fn xsn_pf_bc(si: u64) -> u64 {
    if si >= XAD_NOIX || si >= XR_NOIDX {
        return 0;
    }
    let g = xe_adm_hgen();
    let c = 4 * (si & XSN_BCM);
    if g != 0 && xsn_bc[c] == g && (xsn_bc[c + 1] & 4294967295) == (wadd(si, 1) & 4294967295) {
        return 1;
    }
    return 0;
}

// 1 when xad_hotq would answer the token at t from its cache.
@total @span(t, 20) fn xsn_pf_hc(t: u64) -> u64 {
    let w0 = load64(t);
    let w1 = load64(t + 8);
    let w2 = load64(t + 12);
    let i = wmul(w0 ^ w1 ^ w2, 0x9E3779B97F4A7C15) >> 61;
    if xad_hv[i] != 0 && xad_hk0[i] == w0 && xad_hk1[i] == w1 && xad_hk2[i] == w2 {
        return 1;
    }
    return 0;
}

// Record r's keys queued (above); a record xe_adm_one refuses by its shape
// queues none.
@span(r, XR_SZ) fn xe_adm_pf(r: u64) -> u64 {
    if xsn_ready == 0 || (xr_flags(r) & (XR_F_HOT | XR_F_SENDER)) != (XR_F_HOT | XR_F_SENDER) {
        return 0;
    }
    let ps = bufaddr(xsn_ps);
    xn_pf(bufaddr(xsn_non), r + XR_SEEN);
    let a = r + XR_SENDER;
    if xsn_pf_bc(xai_find(a)) == 0 {
        xn_pf_acct(a);
        xsn_pf_mslot(a, HD_T20_BALANCES);
        xn_pf(bufaddr(xsn_path), ps);
    }
    let t = r + XR_TOKEN;
    if xsn_pf_hc(t) == 0 {
        xsn_pf_mslot(t, 4);
        xn_pf(bufaddr(xsn_403), ps);
        store64(ps, 0);
        store64(ps + 8, 0);
        store64(ps + 16, 0);
        store64(ps + 24, 0);
        store8(ps + 31, 7);
        xn_pf(t, ps);
    }
    return 0;
}
