// xe_adm.tl: xe's admission, prefix xad_ (public: xe_adm_*), docs/engine/
// xe_intake.md section 5. Admission takes batches of decoded records (XR,
// xe_rec.tl) and, per record:
//   (a) dedup: the replay hash against a pending table of every pooled
//       transaction (open addressing, XAD_PT cells, removal by backward shift);
//   (b) the head's checks: valid_after <= now < valid_before, valid_before -
//       now <= 300 s (the nonce precompile's MAX_EXPIRY_SECS, T11+), gas
//       limit at least the intrinsic gas and at most the head's cap, max fee
//       per gas at least the base fee (xe_adm_head);
//   (c) seen: the committed seen[replay hash] (xe_adm_seen) not above now;
//   (d) balance: the committed pathUSD balance (xe_adm_bal) covers this
//       pool's pending debits of the sender plus this transaction's max fee
//       (ceil(gas limit * max fee per gas / 10^12), as hd_spend) and, for a
//       pathUSD transfer, its amount;
//   (e) account indexes and balance columns (xe_adm_idx, xe_adm_col).
// An admitted record is copied once into the pool (XAD_POOL slots of 256
// bytes, then XAD_RAWC raw bytes per slot; the pooled record's raw_ref is the
// raw bytes' offset in the pool's memory) and its slot ref (u32) written,
// in arrival order, to the caller's array and to the in-process ready
// queue. Every record's verdict (XR_F_ADMIT, or a refusal code in flags bits
// 8-15) is written into the caller's record, where its producer reads it.
// Every table is fixed-size and faulted in by xe_adm_init, and nothing walks
// the pool: a finalized block's refs free their slots, pending cells and
// debits in O(block) (xe_adm_fin).
//
// The interface is in-process and ring-free (the processes and rings around
// it are the thread-per-core lane's):
//   xe_adm_init(mem)                  mem: XAD_MEMB bytes the caller maps
//                                     (shared, before forking readers)
//   xe_adm_head(now, base_fee, cap)   the head's facts
//   xe_adm_batch(recs, n, raw, rawn, out) -> admitted
//                                     n contiguous XR records at recs; each
//                                     one's raw bytes at raw + raw_ref
//                                     (rawn bytes); the admitted refs to out
//                                     (u32 each, n of room)
//   xe_adm_pop(out, max) -> n         refs from the ready queue (u32 each):
//                                     requeued ones first, then arrival order
//   xe_adm_requeue(ref)               a ref the kernel deferred
//   xe_adm_fin(refs, n) -> freed      refs (u32 each) leaving the pool
//   xe_adm_rec(ref), xe_adm_raw(ref)  a pooled record and its raw bytes
// Single-threaded: one process (or thread) calls all of it.
//
// Seams (link-time, defined by the build: src-tl/xe/xe_seam_node.tl in the
// node, or a test driver):
//   xe_adm_seen(slot32) -> u64         committed seen value (2^64 - 1: wider)
//   xe_adm_bal(sender20, idx, out16)   0 and the committed pathUSD balance
//                                      (u128 LE, saturated) in out16, or a
//                                      refusal code (XAD_R_ACCT)
//   xe_adm_idx(addr20) -> u32          the account index (inserted when new),
//                                      XR_NOIDX when the index is full
//                                      (xe_aix.tl's xai_insert)
//   xe_adm_col(token20) -> u16         the token's balance column (the
//                                      kernel's token id, below XAD_NTOK), or
//                                      XR_NOCOL: the transaction is admitted
//                                      as the general tier (the node's:
//                                      xe_adm_tcol below)
//   xe_adm_hot(token20) -> 0 / 1       1 when the token may run the hot kind
//                                      (its transfer policy is ALLOW_ALL at the
//                                      head); else the transaction is admitted
//                                      as the general tier: XR_F_HOT cleared,
//                                      no token column (asked once per token
//                                      per head, xad_hotq's cache)
// Reads of committed state race the kernel's writers and are advisory: the
// kernel checks everything again. A transaction whose debit was committed
// but not yet finalized counts twice (state and pending): conservative.
//
// Budget (bench box target): xe_adm_batch at most 0.5 us per record,
// xe_adm_fin and xe_adm_pop at most 0.1.
//
// Static instruction budgets (@insns, tl0c/cost.tl): each is the function's
// static bound when it was set, the largest over the builds that link this
// file (the test and bench drivers' seams, xe_seam_node.tl's), a ratchet
// that only goes down. The probes are priced (@cost) at their expected cells
// at load <= 0.5. Cost-model targets: admission 1,500 instructions a
// transaction excluding keccak and ecrecover (xe_adm_one: 13,205 static
// today, of which the node seams' priced state reads and keccak are about
// 7,400, the two account-index inserts 1,612 and the raw copy's 512-byte
// worst case 1,640), pop 60 (xad_pop1 and
// its u32 store: 53), fin 200 (xad_free: 864, its two priced probes 800).

const XAD_HALT = 90;
const XAD_POOL = 131072;       // pool slots (2^17)
const XAD_PMK = 131071;
const XAD_SLABB = 33554432;    // XAD_POOL * XR_SZ
const XAD_RAWC = 512;          // raw bytes per slot
const XAD_MEMB = 100663296;    // XAD_SLABB + XAD_POOL * XAD_RAWC
const XAD_PT = 262144;         // pending table cells (2^18): key, ref + 1
const XAD_PTM = 262143;
const XAD_DT = 262144;         // debit table cells (2^18): idx + 1, count, lo, hi
const XAD_DTM = 262143;
const XAD_BMAX = 256;          // records per xe_adm_batch call (a front worker's batch)
const XAD_EXPIRY = 300;
const XAD_FEEDIV = 1000000000000;
const XAD_NONE = 18446744073709551615;
const XAD_NTOK = 4;            // token columns: the kernel's XE_NTOK (xe_kern.tl)

// refusal codes (XR flags bits 8-15)
const XAD_R_SHAPE = 1;         // not the hot shape, no sender, or raw bytes over XAD_RAWC or outside the batch's
const XAD_R_DUP = 2;           // already pending
const XAD_R_EARLY = 3;         // now < valid_after
const XAD_R_EXPIRED = 4;       // valid_before <= now
const XAD_R_WINDOW = 5;        // valid_before - now > 300
const XAD_R_GAS = 6;           // gas limit below the intrinsic gas or over the cap
const XAD_R_FEE = 7;           // max fee per gas below the base fee
const XAD_R_SEEN = 8;          // committed seen[replay] > now
const XAD_R_BAL = 9;           // balance below pending debits + this one
const XAD_R_FULL = 10;         // the pool is full
const XAD_R_IDX = 11;          // the account index is full
const XAD_R_ACCT = 12;         // the sender's account refused (code, unreadable)
const XAD_R_HEAD = 13;         // no head facts yet

var xad_ready: u64;
var xad_mem0: u64;             // the pool's memory (XAD_MEMB, the caller's)
var xad_pt: [u64; 524288];     // pending: key (replay hash bytes 0..8), ref + 1
var xad_dt: [u64; 1048576];    // debits: sender idx + 1, count, lo, hi
var xad_fs: [u64; 131072];     // free slots (a stack)
@range(131072) var xad_nf: u64;
var xad_live: [u64; 131072];   // the debit cell's key while pooled (0: free)
var xad_nlo: [u64; 131072];    // the debit each pooled tx holds
var xad_nhi: [u64; 131072];
var xad_rdq: [u64; 131072];    // the ready queue (FIFO of refs)
var xad_rh: u64;
var xad_rt: u64;
var xad_lq: [u64; 131072];     // requeued refs (FIFO, popped first)
var xad_lh: u64;
var xad_lt: u64;
var xad_bl: [u8; 16];          // xe_adm_bal's answer
var xad_now: u64;              // the head's facts
var xad_base: u64;
var xad_cap: u64;
var xad_hok: u64;
var xad_hgen: u64;             // heads seen (xe_adm_head calls): a seam's per-head cache key
var xad_fcol: u64;
var xad_hk0: [u64; 8];        // xad_hotq's cache: token words 0..8, 8..16, 12..20
var xad_hk1: [u64; 8];
var xad_hk2: [u64; 8];
var xad_hv: [u64; 8];         // its verdict + 1 (0: empty); cleared by a new head
var xad_path: [u8; 32];        // pathUSD, 0x20c0 then 18 zero bytes
var xad_tk0: [u64; 4];         // the token columns' addresses (xe_adm_tcol): words 0..8, 8..16, 12..20
var xad_tk1: [u64; 4];
var xad_tk2: [u64; 4];
var xad_ntk: u64;              // columns taken
var xad_n_in: u64;             // counters
var xad_n_ok: u64;
var xad_n_fin: u64;
var xad_n_rq: u64;
var xad_n_ref: [u64; 16];      // refusals by code

// ---- 128-bit helpers ----
var xad_hi: u64;               // the high word of the last xad_mul / xad_fee

// a * b: the low 64 bits; the high 64 in xad_hi.
@insns(65)
@total fn xad_mul(a: u64, b: u64) -> u64 {
    let a0 = a & 4294967295;
    let a1 = a >> 32;
    let b0 = b & 4294967295;
    let b1 = b >> 32;
    let p00 = a0 * b0;
    let p01 = a0 * b1;
    let p10 = a1 * b0;
    let p11 = a1 * b1;
    let mid = (p00 >> 32) + (p01 & 4294967295) + (p10 & 4294967295);
    xad_hi = wadd(wadd(p11, p01 >> 32), wadd(p10 >> 32, mid >> 32));
    return wmul(a, b);
}

// ceil(gl * mf / 10^12): the max fee in pathUSD's units (hd_spend); the
// high word in xad_hi.
@insns(542)
@total fn xad_fee(gl: u64, mf: u64) -> u64 {
    let lo = xad_mul(gl, mf);
    let hi = xad_hi;
    if hi == 0 && lo <= 18446744073709551615 - XAD_FEEDIV {
        xad_hi = 0;
        return (lo + XAD_FEEDIV - 1) / XAD_FEEDIV;
    }
    // hi:lo + 10^12 - 1, then long division by 10^12 in 16-bit digits
    let s = wadd(lo, XAD_FEEDIV - 1);
    if s < lo {
        hi = wadd(hi, 1);
    }
    let qh = 0;
    let ql = 0;
    let rem = 0;
    let k = 0;
    while k < 8 fuel 8 {
        let d = 0;
        if k < 4 {
            d = (hi >> (48 - 16 * k)) & 65535;
        } else {
            d = (s >> (48 - 16 * (k - 4))) & 65535;
        }
        let cur = (rem << 16) | d;
        let q = cur / XAD_FEEDIV;
        rem = cur % XAD_FEEDIV;
        qh = (qh << 16) | (ql >> 48);
        ql = (ql << 16) | (q & 65535);
        k = k + 1;
    }
    xad_hi = qh;
    return ql;
}

// ---- tables ----

@insns(14)
@total fn xad_ph(key: u64) -> u64 {
    return wmul(key, 0x9E3779B97F4A7C15) >> 46;     // 2^18 cells
}

@insns(14)
@total fn xad_dh(key: u64) -> u64 {
    return wmul(key, 0xC2B2AE3D27D4EB4F) >> 46;
}

// The pool's memory: XAD_POOL records, then their raw bytes.
@trusted("xad_mem0 is 0 or the XAD_MEMB-byte block passed to xe_adm_init (its @span, proven at that call; its only assignment), which its caller keeps mapped; halts on 0") @span(return, XAD_MEMB) fn xad_mem() -> u64 {
    if xad_mem0 == 0 {
        exit(XAD_HALT);
    }
    return xad_mem0;
}

// The pool record of slot ref.
@insns(24)
@span(return, XR_SZ) fn xad_rec(ref: u64) -> u64 {
    return xad_mem() + XR_SZ * (ref & XAD_PMK);
}

// Its raw bytes (XAD_RAWC).
@insns(25)
@span(return, XAD_RAWC) fn xad_raw(ref: u64) -> u64 {
    return xad_mem() + XAD_SLABB + XAD_RAWC * (ref & XAD_PMK);
}

// 1 when the 32 bytes at a and b are equal.
@insns(36)
@total @span(a, 32, b, 32) fn xad_eq32(a: u64, b: u64) -> u64 {
    return load64(a) == load64(b) && load64(a + 8) == load64(b + 8) && load64(a + 16) == load64(b + 16) && load64(a + 24) == load64(b + 24);
}

// The pending cell of record r's replay hash: its index with a live cell
// (a duplicate), or XAD_PT + the empty cell where it would go.
@cost(380, "pending-table probe: at most 2^17 live of 2^18 cells (load <= 0.5), linear probing expects 2.5 cells a miss and 1.5 a hit (Knuth); priced at 3 cells of 107 instructions (the loop body, build0 insns) plus 45 around it")
@span(r, XR_SZ) fn xad_pfind(r: u64) -> u64 {
    let key = load64(r + XR_REPLAY);
    let i = xad_ph(key);
    let n = 0;
    while n < XAD_PT && xad_pt[2 * i + 1] != 0 fuel 262144 {
        if xad_pt[2 * i] == key {
            let o = xad_rec(wsub(xad_pt[2 * i + 1], 1));
            if xad_eq32(o + XR_REPLAY, r + XR_REPLAY) {
                return i;
            }
        }
        i = (i + 1) & XAD_PTM;
        n = n + 1;
    }
    if n == XAD_PT {
        exit(XAD_HALT);              // never: at most XAD_POOL of XAD_PT cells live
    }
    return XAD_PT + i;
}

@insns(34)
@total fn xad_pput(i: u64, key: u64, ref: u64) -> u64 {
    let c = i & XAD_PTM;
    if xad_pt[2 * c + 1] == 0 {
        xad_pt[2 * c] = key;
        xad_pt[2 * c + 1] = ref + 1;
    }
    return 0;
}

// Removes ref's pending cell (key its replay hash's first word): backward
// shift, so no tombstones.
@cost(300, "pending-table delete at load <= 0.5: about 1.5 cells to find (25 instructions each) and a cluster tail of about 2.5 cells to shift (58 each), priced at 3 + 3 cells plus 50 around them")
fn xad_pdel(key: u64, ref: u64) -> u64 {
    let i = xad_ph(key);
    let n = 0;
    while n < XAD_PT && xad_pt[2 * i + 1] != ref + 1 fuel 262144 {
        if xad_pt[2 * i + 1] == 0 {
            return 0;               // not there
        }
        i = (i + 1) & XAD_PTM;
        n = n + 1;
    }
    if n == XAD_PT {
        return 0;
    }
    let j = i;
    n = 0;
    while n < XAD_PT fuel 262144 {
        j = (j + 1) & XAD_PTM;
        if xad_pt[2 * j + 1] == 0 {
            break;
        }
        let d = wsub(j, xad_ph(xad_pt[2 * j])) & XAD_PTM;
        let g = wsub(j, i) & XAD_PTM;
        if d >= g {
            xad_pt[2 * i] = xad_pt[2 * j];
            xad_pt[2 * i + 1] = xad_pt[2 * j + 1];
            i = j;
        }
        n = n + 1;
    }
    xad_pt[2 * i] = 0;
    xad_pt[2 * i + 1] = 0;
    return 0;
}

// The debit cell of key (sender idx + 1): its index (live or the empty
// cell where it would go).
@cost(100, "debit-table probe: at most 2^17 live senders of 2^18 cells (load <= 0.5), priced at 3 cells of 21 instructions plus 32 around them")
fn xad_dfind(key: u64) -> u64 {
    let i = xad_dh(key);
    let n = 0;
    while n < XAD_DT && xad_dt[4 * i] != 0 fuel 262144 {
        if xad_dt[4 * i] == key {
            return i;
        }
        i = (i + 1) & XAD_DTM;
        n = n + 1;
    }
    if n == XAD_DT {
        exit(XAD_HALT);              // never: at most XAD_POOL of XAD_DT cells live
    }
    return i;
}

// Adds lo:hi to key's debit (a new cell when it has none).
@insns(83)
@total fn xad_dadd(i: u64, key: u64, lo: u64, hi: u64) -> u64 {
    let c = i & XAD_DTM;
    if xad_dt[4 * c] == 0 {
        xad_dt[4 * c] = key;
        xad_dt[4 * c + 1] = 0;
        xad_dt[4 * c + 2] = 0;
        xad_dt[4 * c + 3] = 0;
    }
    if xad_dt[4 * c] != key {
        return 0;
    }
    let l = wadd(xad_dt[4 * c + 2], lo);
    let h = wadd(xad_dt[4 * c + 3], hi);
    if l < lo {
        h = wadd(h, 1);
    }
    xad_dt[4 * c + 1] = wadd(xad_dt[4 * c + 1], 1);
    xad_dt[4 * c + 2] = l;
    xad_dt[4 * c + 3] = h;
    return 0;
}

// Takes lo:hi off key's debit; the cell goes (backward shift) with its
// last transaction.
@cost(500, "debit-table probe (xad_dfind's 100) and, for a sender's last pooled tx, a backward shift at load <= 0.5 priced at 3 cells of 79 instructions, plus 160 around them")
fn xad_dsub(key: u64, lo: u64, hi: u64) -> u64 {
    let i = xad_dfind(key) & XAD_DTM;
    if xad_dt[4 * i] != key {
        return 0;
    }
    let cnt = xad_dt[4 * i + 1];
    if cnt > 1 {
        let l = xad_dt[4 * i + 2];
        let h = wsub(xad_dt[4 * i + 3], hi);
        if l < lo {
            h = wsub(h, 1);
        }
        xad_dt[4 * i + 1] = cnt - 1;
        xad_dt[4 * i + 2] = wsub(l, lo);
        xad_dt[4 * i + 3] = h;
        return 0;
    }
    let j = i;
    let n = 0;
    while n < XAD_DT fuel 262144 {
        j = (j + 1) & XAD_DTM;
        if xad_dt[4 * j] == 0 {
            break;
        }
        let d = wsub(j, xad_dh(xad_dt[4 * j])) & XAD_DTM;
        let g = wsub(j, i) & XAD_DTM;
        if d >= g {
            xad_dt[4 * i] = xad_dt[4 * j];
            xad_dt[4 * i + 1] = xad_dt[4 * j + 1];
            xad_dt[4 * i + 2] = xad_dt[4 * j + 2];
            xad_dt[4 * i + 3] = xad_dt[4 * j + 3];
            i = j;
        }
        n = n + 1;
    }
    xad_dt[4 * i] = 0;
    xad_dt[4 * i + 1] = 0;
    xad_dt[4 * i + 2] = 0;
    xad_dt[4 * i + 3] = 0;
    return 0;
}

// ---- setup ----

// Sets admission up over the caller's XAD_MEMB bytes (shared memory when
// other processes read the pool) and faults in its own tables. Once.
@span(mem, XAD_MEMB) fn xe_adm_init(mem: u64) -> u64 {
    if xad_ready == 1 {
        return 0;
    }
    xad_ready = 1;
    xad_mem0 = mem;
    let p = bufaddr(xad_path);
    store64(p, 0xc020);
    store64(p + 8, 0);
    store64(p + 16, 0);
    store64(p + 24, 0);
    let i = 0;
    while i < XAD_POOL fuel 131072 {
        xad_fs[i] = XAD_PMK - i;      // slot 0 on top
        i = i + 1;
    }
    xad_nf = XAD_POOL;
    // token columns 0 and 1: pathUSD and AlphaUSD (0x20c0..01)
    xad_tk0[0] = 0xc020;
    xad_tk0[1] = 0xc020;
    xad_tk2[1] = 0x0100000000000000;
    xad_ntk = 2;
    xad_fcol = xe_adm_col(p) & 65535;
    xad_touch();
    return 0;
}

// Writes every 4 KiB page of admission's own tables once (each word with
// its own value), so their faults happen here, not on the hot path.
@total fn xad_touch() -> u64 {
    let i = 0;
    while i < 524288 fuel 1024 {
        xad_pt[i] = xad_pt[i];
        i = i + 512;
    }
    i = 0;
    while i < 1048576 fuel 2048 {
        xad_dt[i] = xad_dt[i];
        i = i + 512;
    }
    i = 0;
    while i < XAD_POOL fuel 256 {
        xad_live[i] = xad_live[i];
        xad_nlo[i] = xad_nlo[i];
        xad_nhi[i] = xad_nhi[i];
        xad_rdq[i] = xad_rdq[i];
        xad_lq[i] = xad_lq[i];
        i = i + 512;
    }
    return 0;
}

// The head admission checks against: its timestamp (s), base fee and the
// per-transaction gas cap (0: none).
@insns(67)
@total fn xe_adm_head(now: u64, base_fee: u64, gas_cap: u64) -> u64 {
    xad_hgen = wadd(xad_hgen, 1);
    let i = 0;
    while i < 8 fuel 8 {
        xad_hv[i] = 0;
        i = i + 1;
    }
    xad_now = now;
    xad_base = base_fee;
    xad_cap = gas_cap;
    xad_hok = 1;
    return 0;
}

// ---- u32 arrays ----

@insns(30)
@total @span(p, n * 4) @pre(i < n) fn xad_st32(p: u64, n: u64, i: u64, v: u64) -> u64 {
    let a = p + i * 4;
    store8(a, v & 255);
    store8(a + 1, (v >> 8) & 255);
    store8(a + 2, (v >> 16) & 255);
    store8(a + 3, (v >> 24) & 255);
    return 0;
}

@insns(32)
@total @span(p, n * 4) @pre(i < n) fn xad_ld32(p: u64, n: u64, i: u64) -> u64 {
    let a = p + i * 4;
    return load8(a) | (load8(a + 1) << 8) | (load8(a + 2) << 16) | (load8(a + 3) << 24);
}

// ---- admission ----

@insns(44)
@total @span(r, XR_SZ) fn xad_refuse(r: u64, code: u64) -> u64 {
    let f = (xr_flags(r) & 4294901755) | ((code & 255) << 8);
    store64(r + XR_COLF, (load64(r + XR_COLF) & 4294967295) | (f << 32));
    xad_n_ref[code & 15] = wadd(xad_n_ref[code & 15], 1);
    return XAD_NONE;
}

// Copies len bytes (len <= sn) from s to d.
@insns(1640)
@span(d, XAD_RAWC, s, sn) fn xad_copy(d: u64, s: u64, sn: u64, len: u64) -> u64 {
    if len > sn || len > XAD_RAWC {
        return 0;
    }
    let i = 0;
    while i < len && len - i >= 8 && i < XAD_RAWC && XAD_RAWC - i >= 8 && i < sn && sn - i >= 8 fuel 64 {
        store64(d + i, load64(s + i));
        i = i + 8;
    }
    // the tail: under 8 bytes (len <= XAD_RAWC and len <= sn, checked above,
    // so the word loop stopped at len - i < 8)
    let t = 0;
    while i < len && i < XAD_RAWC && i < sn && t < 8 fuel 8 {
        store8(d + i, load8(s + i));
        i = i + 1;
        t = t + 1;
    }
    return 0;
}

// Copies the 256-byte record s to d.
@insns(239)
@total @span(d, XR_SZ, s, XR_SZ) fn xad_copyr(d: u64, s: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store64(d + 8 * i, load64(s + 8 * i));
        i = i + 1;
    }
    return 0;
}

// The kernel's token column of the TIP-20 at t (its token id: the
// balance column, XM_CFG and XM_COLL index of xe_kern.tl): 0 pathUSD,
// 1 AlphaUSD (set by xe_adm_init), 2 and 3 the next two distinct tokens
// asked for (first come, fixed for the pool's life), else XR_NOCOL (the
// general tier). At most XAD_NTOK compares. The node's xe_adm_col.
@insns(113)
@span(t, 20) fn xe_adm_tcol(t: u64) -> u64 {
    let w0 = load64(t);
    let w1 = load64(t + 8);
    let w2 = load64(t + 12);
    let n = xad_ntk;
    let i = 0;
    while i < n && i < XAD_NTOK fuel 4 {
        if xad_tk0[i] == w0 && xad_tk1[i] == w1 && xad_tk2[i] == w2 {
            return i;
        }
        i = i + 1;
    }
    if n >= XAD_NTOK {
        return XR_NOCOL;
    }
    xad_tk0[n] = w0;
    xad_tk1[n] = w1;
    xad_tk2[n] = w2;
    xad_ntk = n + 1;
    return n;
}

// 1 when the token at t may run the hot kind at this head (xe_adm_hot,
// cached per head in 8 cells).
@insns(3635)
@span(t, 20) fn xad_hotq(t: u64) -> u64 {
    let w0 = load64(t);
    let w1 = load64(t + 8);
    let w2 = load64(t + 12);
    let i = wmul(w0 ^ w1 ^ w2, 0x9E3779B97F4A7C15) >> 61;
    if xad_hv[i] != 0 && xad_hk0[i] == w0 && xad_hk1[i] == w1 && xad_hk2[i] == w2 {
        return wsub(xad_hv[i], 1);
    }
    let v = 0;
    if xe_adm_hot(t) != 0 {
        v = 1;
    }
    xad_hk0[i] = w0;
    xad_hk1[i] = w1;
    xad_hk2[i] = w2;
    xad_hv[i] = v + 1;
    return v;
}

// One record r (its raw bytes at raw + raw_ref, rawn bytes there): its
// verdict written into r; the pool ref, or XAD_NONE when refused.
@insns(13205)
@span(r, XR_SZ, raw, rawn) fn xe_adm_one(r: u64, raw: u64, rawn: u64) -> u64 {
    xad_n_in = wadd(xad_n_in, 1);
    let fl = xr_flags(r);
    let len = xr_raw_len(r);
    let off = load64(r + XR_RAW);
    if (fl & (XR_F_HOT | XR_F_SENDER)) != (XR_F_HOT | XR_F_SENDER) || len > XAD_RAWC || off > rawn || len > rawn - off {
        return xad_refuse(r, XAD_R_SHAPE);
    }
    // (a) dedup
    let pc = xad_pfind(r);
    if pc < XAD_PT {
        return xad_refuse(r, XAD_R_DUP);
    }
    // (b) the head's checks
    if xad_hok == 0 {
        return xad_refuse(r, XAD_R_HEAD);
    }
    let now = xad_now;
    let va = load64(r + XR_VA);
    let vb = load64(r + XR_VB);
    if va != 0 && now < va {
        return xad_refuse(r, XAD_R_EARLY);
    }
    if vb <= now {
        return xad_refuse(r, XAD_R_EXPIRED);
    }
    if vb - now > XAD_EXPIRY {
        return xad_refuse(r, XAD_R_WINDOW);
    }
    let gl = load64(r + XR_GAS);
    if gl < xr_igas(r) || (xad_cap != 0 && gl > xad_cap) {
        return xad_refuse(r, XAD_R_GAS);
    }
    let mf = load64(r + XR_MAXFEE);
    if mf < xad_base {
        return xad_refuse(r, XAD_R_FEE);
    }
    // (c) seen
    if xe_adm_seen(r + XR_SEEN) > now {
        return xad_refuse(r, XAD_R_SEEN);
    }
    // (e) the sender's index
    let si = xe_adm_idx(r + XR_SENDER);
    if si >= XR_NOIDX {
        return xad_refuse(r, XAD_R_IDX);
    }
    // (d) balance: committed - pending >= fee (+ amount for pathUSD)
    let nlo = xad_fee(gl, mf);
    let nhi = xad_hi;
    let tok = r + XR_TOKEN;
    let path = bufaddr(xad_path);
    if load64(tok) == load64(path) && load64(tok + 8) == 0 && load64(tok + 12) == 0 {
        let al = load64(r + XR_AMT);
        let ah = load64(r + XR_AMT + 8);
        let l = wadd(nlo, al);
        let h = wadd(nhi, ah);
        if l < nlo {
            h = wadd(h, 1);
        }
        if h < nhi || (h == nhi && l < nlo) {
            return xad_refuse(r, XAD_R_BAL);
        }
        nlo = l;
        nhi = h;
    }
    let dk = si + 1;
    let dc = xad_dfind(dk) & XAD_DTM;
    let tlo = nlo;
    let thi = nhi;
    if xad_dt[4 * dc] == dk {
        let pl = xad_dt[4 * dc + 2];
        tlo = wadd(nlo, pl);
        thi = wadd(nhi, xad_dt[4 * dc + 3]);
        if tlo < pl {
            thi = wadd(thi, 1);
        }
        if thi < nhi {
            return xad_refuse(r, XAD_R_BAL);
        }
    }
    let bl = bufaddr(xad_bl);
    if xe_adm_bal(r + XR_SENDER, si, bl) != 0 {
        return xad_refuse(r, XAD_R_ACCT);
    }
    let blo = load64(bl);
    let bhi = load64(bl + 8);
    if bhi < thi || (bhi == thi && blo < tlo) {
        return xad_refuse(r, XAD_R_BAL);
    }
    // a pool slot
    if xad_nf == 0 {
        return xad_refuse(r, XAD_R_FULL);
    }
    let ri = xe_adm_idx(r + XR_TO);
    let tc = XR_NOCOL;
    let hot = xad_hotq(tok);
    if hot == 1 {
        tc = xe_adm_col(tok) & 65535;
        if tc >= XAD_NTOK || xad_fcol >= XAD_NTOK {
            hot = 0;                        // no kernel column: the general tier
            tc = XR_NOCOL;
        }
    }
    let top = xad_nf;
    if top == 0 {
        return xad_refuse(r, XAD_R_FULL);     // never: the seams leave the pool alone
    }
    xad_nf = top - 1;
    let ref = xad_fs[top - 1] & XAD_PMK;
    let d = xad_rec(ref);
    let nf = (fl & 4294901755) | XR_F_ADMIT;
    if hot == 0 {
        nf = nf & 4294967054;               // the general tier: no hot bit, no hot kind (bits 4-7)
    }
    xr_set_colf(r, xr_token_col(r), xr_fee_col(r), nf);
    xad_copyr(d, r);
    xad_copy(xad_raw(ref), raw + off, rawn - off, len);
    store64(d + XR_RAW, XAD_SLABB + XAD_RAWC * ref);
    xr_set_idx(d, si, ri);
    xr_set_colf(d, tc, xad_fcol, nf);
    xad_pput(pc, load64(r + XR_REPLAY), ref);
    xad_dadd(dc, dk, nlo, nhi);
    xad_live[ref] = dk;
    xad_nlo[ref] = nlo;
    xad_nhi[ref] = nhi;
    xad_rdq[xad_rt & XAD_PMK] = ref;
    xad_rt = wadd(xad_rt, 1);
    xad_n_ok = wadd(xad_n_ok, 1);
    return ref;
}

// A batch: n records at recs (contiguous, XR_SZ each; at most XAD_BMAX),
// their raw bytes in raw (rawn bytes, each at its record's raw_ref). The
// admitted refs go to out (u32 each, in arrival order) and to the ready
// queue; every record gets its verdict. The number admitted.
@insns(3391006)
@span(recs, n * XR_SZ, raw, rawn, out, n * 4) fn xe_adm_batch(recs: u64, n: u64, raw: u64, rawn: u64, out: u64) -> u64 {
    let k = 0;
    let i = 0;
    while i < n && i < XAD_BMAX fuel 256 {
        let ref = xe_adm_one(recs + i * XR_SZ, raw, rawn);
        if ref != XAD_NONE && k < n {
            xad_st32(out, n, k, ref);
            k = k + 1;
        }
        i = i + 1;
    }
    return k;
}

// Frees pool slot ref (included in a finalized block, or dropped): its
// pending cell, its debit and the slot. 0, or 1 when ref was not pooled.
@insns(864)
fn xad_free(ref: u64) -> u64 {
    if ref >= XAD_POOL {
        return 1;
    }
    let dk = xad_live[ref];
    if dk == 0 {
        return 1;
    }
    let d = xad_rec(ref);
    xad_pdel(load64(d + XR_REPLAY), ref);
    xad_dsub(dk, xad_nlo[ref], xad_nhi[ref]);
    xad_live[ref] = 0;
    let nf = xad_nf;
    if nf < XAD_POOL {
        xad_fs[nf] = ref;
        xad_nf = nf + 1;
    }
    xad_n_fin = wadd(xad_n_fin, 1);
    return 0;
}

// A popped ref struck from a block (invalid at execution): it leaves the
// pool without inclusion. 0, or 1 when ref was not pooled.
@insns(878)
fn xe_adm_drop(ref: u64) -> u64 {
    return xad_free(ref);
}

// The n refs at refs (u32 each) leave the pool (a finalized block's, or
// dropped): O(n). The number freed (a ref not pooled is skipped).
@span(refs, n * 4) fn xe_adm_fin(refs: u64, n: u64) -> u64 {
    let k = 0;
    let i = 0;
    while i < n && i < XAD_POOL fuel 131072 {
        if xad_free(xad_ld32(refs, n, i)) == 0 {
            k = wadd(k, 1);
        }
        i = i + 1;
    }
    return k;
}

// The next ref of the ready queue (the requeued ones first), or XAD_NONE.
@insns(23)
@total fn xad_pop1() -> u64 {
    if xad_lh != xad_lt {
        let r = xad_lq[xad_lh & XAD_PMK];
        xad_lh = wadd(xad_lh, 1);
        return r;
    }
    if xad_rh != xad_rt {
        let q = xad_rdq[xad_rh & XAD_PMK];
        xad_rh = wadd(xad_rh, 1);
        return q;
    }
    return XAD_NONE;
}

// Up to max refs into out (u32 each): the requeued ones first, in the
// order requeued, then the ready queue's in arrival order.
@span(out, max * 4) fn xe_adm_pop(out: u64, max: u64) -> u64 {
    let k = 0;
    while k < max && k < XAD_POOL fuel 131072 {
        let r = xad_pop1();
        if r == XAD_NONE {
            break;
        }
        xad_st32(out, max, k, r);
        k = k + 1;
    }
    return k;
}

// A popped ref the kernel deferred: popped again before anything else.
@insns(37)
@total fn xe_adm_requeue(ref: u64) -> u64 {
    if wsub(xad_lt, xad_lh) >= XAD_POOL {
        exit(XAD_HALT);              // never: at most XAD_POOL refs exist
    }
    xad_lq[xad_lt & XAD_PMK] = ref & XAD_PMK;
    xad_lt = wadd(xad_lt, 1);
    xad_n_rq = wadd(xad_n_rq, 1);
    return 0;
}

// The pooled record and raw bytes of slot ref (the kernel, the sealer).
@insns(24)
@span(return, XR_SZ) fn xe_adm_rec(ref: u64) -> u64 {
    return xad_rec(ref);
}

@insns(25)
@span(return, XAD_RAWC) fn xe_adm_raw(ref: u64) -> u64 {
    return xad_raw(ref);
}

// The bytes xe_adm_init takes.
@total fn xe_adm_bytes() -> u64 {
    return XAD_MEMB;
}

// ---- counters and audits (tests) ----

// Sender idx's pending debit: the low word (the high in xad_hi); 0 when it
// has none.
fn xe_adm_debit(idx: u64) -> u64 {
    let k = wadd(idx, 1);
    let i = xad_dfind(k) & XAD_DTM;
    if xad_dt[4 * i] != k {
        xad_hi = 0;
        return 0;
    }
    xad_hi = xad_dt[4 * i + 3];
    return xad_dt[4 * i + 2];
}

var xad_aud_bad: u64;          // xe_adm_audit: cells a probe from home would not reach
var xad_aud_deb: u64;          // live debit cells

// Walks both tables (tests only, O(table)): the live pending cells;
// xad_aud_deb the live debit cells, xad_aud_bad the cells of either table
// that a probe from their home cell would miss (an empty cell between).
fn xe_adm_audit() -> u64 {
    let np = 0;
    let bad = 0;
    let i = 0;
    while i < XAD_PT fuel 262144 {
        if xad_pt[2 * i + 1] != 0 {
            np = wadd(np, 1);
            let j = xad_ph(xad_pt[2 * i]);
            let n = 0;
            while j != i && n < XAD_PT fuel 262144 {
                if xad_pt[2 * j + 1] == 0 {
                    bad = wadd(bad, 1);
                    break;
                }
                j = (j + 1) & XAD_PTM;
                n = n + 1;
            }
        }
        i = i + 1;
    }
    let nd = 0;
    i = 0;
    while i < XAD_DT fuel 262144 {
        if xad_dt[4 * i] != 0 {
            nd = wadd(nd, 1);
            let j = xad_dh(xad_dt[4 * i]);
            let n = 0;
            while j != i && n < XAD_DT fuel 262144 {
                if xad_dt[4 * j] == 0 {
                    bad = wadd(bad, 1);
                    break;
                }
                j = (j + 1) & XAD_DTM;
                n = n + 1;
            }
        }
        i = i + 1;
    }
    xad_aud_bad = bad;
    xad_aud_deb = nd;
    return np;
}

// The heads seen: a seam's per-head cache key (xe_seam_node.tl).
@total fn xe_adm_hgen() -> u64 {
    return xad_hgen;
}

@total fn xe_adm_pooled() -> u64 {
    return XAD_POOL - xad_nf;
}

@total fn xe_adm_count(k: u64) -> u64 {
    if k == 0 {
        return xad_n_in;
    }
    if k == 1 {
        return xad_n_ok;
    }
    if k == 2 {
        return xad_n_fin;
    }
    if k == 3 {
        return xad_n_rq;
    }
    return xad_n_ref[k & 15];
}
