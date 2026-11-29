// xe_seam_node.tl: xe admission's seams (xe_adm.tl's header) in the node,
// prefix xsn_: the account index is xe_aix.tl's (xai_insert: admission is
// its one writer); until the kernel's committed columns and seen table are
// readable here, seen and balance are the reads adm_fast.tl's af_admit
// makes (tp_if_sload and tp_if_account through the node's state
// interface; the balance cached per head by sender index), and the token
// columns are the kernel's (xe_adm_col). xe_adm_plan / xe_adm_open put the pool in xe_mem.tl's region
// XM_R_RECS.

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
var xsn_tn: u64;              // token columns 2 and 3 taken (0..2), their bytes 8..16 and 12..20
var xsn_t2a: u64;
var xsn_t2b: u64;
var xsn_t3a: u64;
var xsn_t3b: u64;
var xsn_miss: u64;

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
@insns(62)
@total @span(p, 8) fn xsn_be8(p: u64) -> u64 {
    let w = load64(p);
    return (w << 56) | ((w & 0xff00) << 40) | ((w & 0xff0000) << 24) | ((w & 0xff000000) << 8) | ((w >> 8) & 0xff000000) | ((w >> 24) & 0xff0000) | ((w >> 40) & 0xff00) | (w >> 56);
}

// --- priced state reads (@cost: tl0c's cost.tl takes N on trust for the
// callers' @insns). The full state's reads go through the node's state
// interface (exec/tempo.tl tp_if_sload / tp_if_account over node/state_full.tl);
// "est." marks a figure not measured yet.

@cost(400, "the full state's sload through the node's state interface: a hash-table probe of the in-memory state, then the 32-byte copy (est., as disk3's record-table probe: 265-274 instructions, disk3.md section 2, plus the interface)")
@span(a, 20, sl, 32, v, 32) fn xsn_sload(a: u64, sl: u64, v: u64) -> u64 {
    return tp_if_sload(a, sl, v);
}

@cost(400, "the full state's account read through the node's state interface: one hash-table probe, balance and code hash copied (est., as xsn_sload)")
@span(a, 20, bal, 32, ch, 32) fn xsn_account(a: u64, bal: u64, ch: u64) -> u64 {
    return tp_if_account(a, bal, ch);
}

@cost(2500, "keccak256 of a 64-byte mapping key: one keccak-f[1600] permutation plus the padding and the squeeze (est.; the cost model leaves keccak out of admission's 1,500)")
fn xsn_keccak64(src: u64, dst: u64) -> u64 {
    keccak256(src, 64, dst);
    return 0;
}

@cost(90, "account-index insert (xe_aix.tl xai_insert) at load <= 0.5: one 32-byte cell a probe (half a line), at most 2 probes expected, plus the publish of a new index")
@span(a, 20) fn xsn_aix_insert(a: u64) -> u64 {
    return xai_insert(a);
}

// The committed seen[replay hash] at the NonceManager slot (32 bytes):
// its value, or 2^64 - 1 when it is wider or unreadable.
@insns(653)
@span(slot, 32) fn xe_adm_seen(slot: u64) -> u64 {
    if xsn_ready == 0 {
        return 18446744073709551615;
    }
    let v = bufaddr(xsn_v);
    if xsn_sload(bufaddr(xsn_non), slot, v) != IF_OK {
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
@insns(4116)
@span(a, 20, out, 16) fn xsn_bal_read(a: u64, out: u64) -> u64 {
    store64(out, 0);
    store64(out + 8, 0);
    if xsn_ready == 0 {
        return XAD_R_ACCT;
    }
    let ch = bufaddr(xsn_ch);
    if xsn_account(a, bufaddr(xsn_bal), ch) != IF_OK {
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
    xsn_keccak64(mb, sl);
    let v = bufaddr(xsn_v);
    if xsn_sload(bufaddr(xsn_path), sl, v) != IF_OK {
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
@insns(4225)
@span(a, 20, out, 16) fn xe_adm_bal(a: u64, idx: u64, out: u64) -> u64 {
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

@insns(105)
@span(a, 20) fn xe_adm_idx(a: u64) -> u64 {
    return xsn_aix_insert(a);
}

// The kernel's token columns (xe_kern.tl, XE_NTOK = 4): 0 pathUSD
// (0x20c0 and 18 zero bytes), 1 AlphaUSD (0x20c0...01), 2 and 3 the next two
// TIP-20 tokens admission sees (0x20c0 and 10 zero bytes, then the id),
// first come and fixed for the node's life; any other token XR_NOCOL (the
// general tier). O(1): two compares and at most two 12-byte ones.
@insns(89)
@span(a, 20) fn xe_adm_col(a: u64) -> u64 {
    let w0 = load64(a);
    let w1 = load64(a + 8);
    let w2 = load64(a + 12);
    if w0 != 0xc020 || (w1 & 4294967295) != 0 {
        return XR_NOCOL;
    }
    if w1 == 0 && w2 == 0 {
        return 0;
    }
    if w1 == 0 && w2 == 72057594037927936 {
        return 1;
    }
    if xsn_tn >= 1 && xsn_t2a == w1 && xsn_t2b == w2 {
        return 2;
    }
    if xsn_tn >= 2 && xsn_t3a == w1 && xsn_t3b == w2 {
        return 3;
    }
    if xsn_tn == 0 {
        xsn_t2a = w1;
        xsn_t2b = w2;
        xsn_tn = 1;
        return 2;
    }
    if xsn_tn == 1 {
        xsn_t3a = w1;
        xsn_t3b = w2;
        xsn_tn = 2;
        return 3;
    }
    return XR_NOCOL;
}

// Before xm_open: the pool's region (XM_R_RECS, XAD_MEMB bytes on its own
// huge pages). 0, or 1.
fn xe_adm_plan() -> u64 {
    xsn_init();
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
@insns(3951)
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
    xsn_keccak64(mb, sl);
    let v = bufaddr(xsn_v);
    if xsn_sload(bufaddr(xsn_403), sl, v) != IF_OK {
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
    if xsn_sload(t, sl, v) != IF_OK {
        return 0;
    }
    return xsn_be8(v + 4) == 1;
}
