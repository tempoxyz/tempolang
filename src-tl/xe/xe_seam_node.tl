// xe_seam_node.tl: xe admission's seams (xe_adm.tl's header) in the node,
// prefix xsn_: the account index is xe_aix.tl's (xai_insert: admission is
// its one writer); until the kernel's committed columns and seen table are
// readable here, seen and balance are the reads adm_fast.tl's af_admit
// makes (tp_if_sload and tp_if_account through the node's state
// interface), and there are no balance columns (XR_NOCOL: the general
// tier). xe_adm_plan / xe_adm_open put the pool in xe_mem.tl's region
// XM_R_RECS.

var xsn_ready: u64;
var xsn_path: [u8; 32];       // pathUSD 0x20c0.., the nonce precompile 0x4e4f4e4345..
var xsn_non: [u8; 32];
var xsn_ke: [u8; 32];         // keccak("")
var xsn_v: [u8; 32];
var xsn_bal: [u8; 32];
var xsn_ch: [u8; 32];
var xsn_sl: [u8; 32];
var xsn_mb: [u8; 64];
var xsn_403: [u8; 32];        // the TIP-403 registry 0x403c..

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
    keccak256(bufaddr(xsn_mb), 0, bufaddr(xsn_ke));
    return 0;
}

// The 8 big-endian bytes at p as a u64.
@total @span(p, 8) fn xsn_be8(p: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 8 fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

// The committed seen[replay hash] at the NonceManager slot (32 bytes):
// its value, or 2^64 - 1 when it is wider or unreadable.
@span(slot, 32) fn xe_adm_seen(slot: u64) -> u64 {
    xsn_init();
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
// 0, or XAD_R_ACCT when the sender has code or a read failed.
@span(a, 20, out, 16) fn xe_adm_bal(a: u64, idx: u64, out: u64) -> u64 {
    xsn_init();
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
    while i < 64 fuel 64 {
        store8(mb + i, 0);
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

@span(a, 20) fn xe_adm_idx(a: u64) -> u64 {
    return xai_insert(a);
}

@span(a, 20) fn xe_adm_col(a: u64) -> u64 {
    return XR_NOCOL;
}

// Before xm_open: the pool's region (XM_R_RECS, XAD_MEMB bytes on its own
// huge pages). 0, or 1.
fn xe_adm_plan() -> u64 {
    return xm_plan(XM_R_RECS, XAD_MEMB, 2097152);
}

// After xm_open (and xai_init), in the admission process: admission over
// the region.
fn xe_adm_open() -> u64 {
    return xe_adm_init(xm_at(XM_R_RECS, XAD_MEMB));
}

// 1 when the token at t may run the hot kind: its transfer policy is
// ALLOW_ALL (1), read as af_facts reads pathUSD's: the TIP-403 registry's
// binding (slot keccak(pad32(t) || pad32(4)): is_set byte 23, id bytes
// 24..31) when set, else the token's slot 7 bytes 4..11. A failed read: 0
// (the general tier).
@span(t, 20) fn xe_adm_hot(t: u64) -> u64 {
    xsn_init();
    let mb = bufaddr(xsn_mb);
    let i = 0;
    while i < 64 fuel 64 {
        store8(mb + i, 0);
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
    i = 0;
    while i < 32 fuel 32 {
        store8(sl + i, 0);
        i = i + 1;
    }
    store8(sl + 31, 7);
    if tp_if_sload(t, sl, v) != IF_OK {
        return 0;
    }
    return xsn_be8(v + 4) == 1;
}
