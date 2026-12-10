// xe_seam_node.tl: xe admission's seams (xe_adm.tl's header) in the node,
// prefix xsn_: the account index is xe_aix.tl's (xai_insert: admission is
// its one writer); until the kernel's committed columns and seen table are
// readable here, seen and balance are the reads adm_fast.tl's af_admit
// makes (tp_if_sload and tp_if_account through the node's state
// interface; the balance cached per head by sender index), and the token
// columns are admission's own (xe_adm_tcol: the kernel's token ids).
// xe_adm_plan / xe_adm_open put the pool in xe_mem.tl's region XM_R_RECS.
//
// Admission in a process of its own (src-tl/xe/xe_in.tl, TL_XE_ADM_PROC=1)
// holds no state: there (xsn_ap 1) the seams read what the consensus
// process (the leader, which holds the state) publishes in shared memory,
// each block of it with one writer, the leader, and a sequence word (odd
// while written) that a reader checks before and after:
//   seen     the seen values of the transactions admission admitted that
//            the leader finalized: admission's process puts each as it
//            frees the ref (xe_in.tl xin_fins; its one writer and reader):
//            replay key -> valid_before, 3 cells a bucket, XSN_SB buckets;
//            a key with no cell reads 0
//   balance  per account index (admission's xe_aix.tl index): the code
//            check and pathUSD balance xsn_bal_read gives, and the head
//            number it was read at; filled on admission's ask (the request
//            ring, xsn_ask) and again for each sender whose transaction the
//            leader finalized, before it gives the ref back. A cell never
//            filled, torn or older than XSN_BAGE heads is not known:
//            xe_adm_bal says so in xsn_unk and the caller waits. A sender
//            with no index yet (admission indexes it only once it pays)
//            has a cell by address instead (XSN_NB buckets of XSN_NW,
//            asked for with XsnRk.New), the same until it has an index
//   mempool  the hashes of the transactions today's path took into the
//            mempool (the leader's xin_mfeed, kept XSN_MPT seconds): one
//            admission meets is sent today's path again, as the in-process
//            admission's mp_find check answers "already known" from the
//            mempool itself
//   tokens   up to XSN_TOKN tokens' transfer policy (xsn_hot_read), asked
//            for once and read again at each new head; a token not there
//            yet is not hot (the general tier: still admitted)
// Every read is advisory, as before: the kernel checks it all again.

@deterministic;

machine XsnReady {
    Unset, Ready;
    Unset -> Ready;
    Ready -> Ready;
}
var xsn_ready: XsnReady;            // 1 once xsn_init ran (xe_adm_plan, before the fork)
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
    if xsn_ready == XsnReady.Ready {
        return 0;
    }
    xsn_ready = XsnReady.Ready;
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
// its value, or 2^64 - 1 when it is wider or unreadable. In admission's
// own process: the seen table's (finalized transactions it admitted).
@span(slot, 32) fn xe_adm_seen(slot: u64) -> u64 {
    if xsn_ap == 1 {
        // the cache holds no cell for the key, but its bucket overwrote a
        // cell whose valid_before is at or past this record's (xad_vb, the
        // record's own: a repeat's seen value is its valid_before), so the
        // record may repeat an included transaction whose cell is gone: not
        // known (xsn_sunk 1; xe_in.tl xin_dup sends it today's path, whose
        // pl_admit reads the committed seen value)
        let v = xsn_kv_get(XSN_T_SEEN, slot);
        xsn_sunk = 0;
        if xsn_kv_wm != 0 && xad_vb <= xsn_kv_wm {
            xsn_sunk = 1;
            return 18446744073709551615;
        }
        return v;
    }
    if xsn_ready == XsnReady.Unset {
        return 18446744073709551615;
    }
    let v = bufaddr(xsn_v);
    if tp_if_sload(bufaddr(xsn_non), slot, v) != IfRes.Ok {
        return 18446744073709551615;
    }
    if xsn_be8(v) != 0 || xsn_be8(v + 8) != 0 || xsn_be8(v + 16) != 0 {
        return 18446744073709551615;
    }
    return xsn_be8(v + 24);
}

// The sender's committed pathUSD balance into out (u128 LE, saturated):
// 0, or XadRej.Acct when the sender has code or a read failed. The state's
// reads: the account (no code), then balances[a].
@span(a, 20, out, 16) fn xsn_bal_read(a: u64, out: u64) -> u64 {
    return xsn_bal_read_k(a, 0, out);
}

// xsn_bal_read with balances[a]'s slot at bk (32 bytes, xe_idx.tl's
// XA_BKEY for a), or hashed here when bk is 0.
@span(a, 20, out, 16) fn xsn_bal_read_k(a: u64, bk: u64, out: u64) -> u64 {
    store64(out, 0);
    store64(out + 8, 0);
    if xsn_ready == XsnReady.Unset {
        return XadRej.Acct;
    }
    let ch = bufaddr(xsn_ch);
    if tp_if_account(a, bufaddr(xsn_bal), ch) != IfRes.Ok {
        return XadRej.Acct;
    }
    let ke = bufaddr(xsn_ke);
    if load64(ch) != load64(ke) || load64(ch + 8) != load64(ke + 8) || load64(ch + 16) != load64(ke + 16) || load64(ch + 24) != load64(ke + 24) {
        return XadRej.Acct;
    }
    // balances[a]: keccak(pad32(a) || pad32(HD_T20_BALANCES))
    let sl = bufaddr(xsn_sl);
    if bk != 0 {
        mem_copy(sl, bk, 32);
    } else {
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
        keccak256(mb, 64, sl);
    }
    let v = bufaddr(xsn_v);
    // the committed head's value: while the head is lazy (a sealed block
    // left applied, node/state_full.tl ovl_home_lazy) from the applied
    // overlay that wrote the slot, which a finalized sender's usually
    // did, rather than putting the whole head back (bk_state_home_s)
    let hv = 0;
    if bk_home_due != 0 {
        hv = bk_state_head_sload(bufaddr(xsn_path), sl, v);
    }
    if hv == 0 {
        if tp_if_sload(bufaddr(xsn_path), sl, v) != IfRes.Ok {
            return XadRej.Acct;
        }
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
    if xsn_ap == 1 {
        return xsn_bal_get(a, idx, out);
    }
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

// The account index has one writer: admission (shard 0 of xe_in.tl's
// admission shards, TL_XE_ADM_K); the other shards (xsn_shard != 0) only find,
// asking shard 0 to insert what they miss (xsn_ixget: XAD_IXASK
// until it answered, and the record waits as for a balance).
@insns(2330)
@span(a, 20) fn xe_adm_idx(a: u64) -> u64 {
    if xsn_shard != 0 {
        return xsn_ixget(a);
    }
    return xai_insert(a);
}

// The kernel's token column (xe_adm.tl xe_adm_tcol: pathUSD 0, AlphaUSD 1,
// then the next two distinct tokens, first come; else XR_NOCOL). In
// admission's own process, which numbers only the first two (xe_adm_tfix),
// a later token's column is the one the leader numbered and published with
// its policy (xsn_tok_col), so its transfers are admitted hot rather than
// as the general tier that x3_prep walks again.
@span(a, 20) fn xe_adm_col(a: u64) -> u64 {
    let c = xe_adm_tcol(a);
    if c >= XAD_NTOK && xsn_ap == 1 {
        c = xsn_tok_col(a);
    }
    return c;
}

// The pool's size, chosen once at startup (xe_adm_size, from xe_adm_plan):
// its slots and why (XsnPw).
var xsn_pn: u64;
var xsn_pwhy: XsnPw;
var xsn_prate: u64;            // the rate it was sized for (tx/s; 0: TL_XE_POOL_RATE not set)
var xsn_prv: u64;              // the target rate xe_adm_size used (for xe_in.tl's log line)
var xsn_pmem: u64;             // memory.max (bytes; 0: unlimited or unreadable)
var xsn_k_pool: [u8; 16] = "TL_XE_POOL=";
var xsn_k_prate: [u8; 24] = "TL_XE_POOL_RATE=";
var xsn_cgp: [u8; 32] = "/sys/fs/cgroup/memory.max";   // the cgroup root's (also the mount's prefix, 14 bytes, and suffix)
var xsn_cgb: [u8; 64];
var xsn_cgs: [u8; 24] = "/proc/self/cgroup";
var xsn_cgl: [u8; 4096];       // /proc/self/cgroup's lines
var xsn_cgq: [u8; 512];        // this process's cgroup's memory.max path, NUL-ended
var xsn_m_pool: [u8; 32] = "node: xe pool slots=";
var xsn_m_by: [u8; 8] = " by=";
var xsn_m_w0: [u8; 8] = "floor";
var xsn_m_w1: [u8; 8] = "rate";
var xsn_m_w2: [u8; 8] = "memory";
var xsn_m_w3: [u8; 16] = "TL_XE_POOL";
var xsn_m_rate: [u8; 16] = " rate=";
var xsn_m_mem: [u8; 24] = " memory_max=";
var xsn_m_mb: [u8; 16] = " slab_mb=";
const XSN_PSECS = 2;           // seconds of the target rate the pool holds
const XSN_PMEMDIV = 50;        // the pool spends at most 1/50 (2%) of memory.max
const XSN_POMIN = 65536;       // TL_XE_POOL at least (room for the leader's general slots and a worker's ring)
enum XsnPw {
    Floor, // the floor (XAD_PMIN): the default without TL_XE_POOL_RATE, also when memory.max is unlimited or unreadable
    Rate, // XSN_PSECS of TL_XE_POOL_RATE
    Mem, // capped by memory.max
    Env, // TL_XE_POOL
}

// The memory.max file at path p (NUL-ended) in bytes, 0 when unlimited
// ("max"), 2^64 - 1 when it is unreadable.
fn xsn_mm_read(p: u64) -> u64 {
    let b = bufaddr(xsn_cgb);
    let n = sys_read_file(p, b, 64);
    if n == 18446744073709551615 || n == 0 || n > 63 {
        return 18446744073709551615;
    }
    let v = 0;
    let i = 0;
    while i < n && i < 64 fuel 64 {
        let c = xsn_cgb[i];
        if c < '0' || c > '9' {
            break;
        }
        if v > 100000000000000000 {
            return 0;
        }
        v = v * 10 + (c - '0');
        i = i + 1;
    }
    return v;
}

// This process's cgroup's memory.max path into xsn_cgq: /sys/fs/cgroup,
// the path of /proc/self/cgroup's cgroup v2 line ("0::<path>"), then
// /memory.max. 1, or 0 when there is none to read (no such line, the root
// cgroup "/", or a path that does not fit).
fn xsn_cgpath() -> u64 {
    let n = sys_read_file(bufaddr(xsn_cgs), bufaddr(xsn_cgl), 4095);
    if n == 18446744073709551615 || n == 0 || n > 4095 {
        return 0;
    }
    // the v2 line: "0::" at a line's start
    let s = 0;
    let i = 0;
    while i + 3 < n && i < 4092 fuel 4096 {
        if (i == 0 || xsn_cgl[i - 1] == 10) && xsn_cgl[i] == '0' && xsn_cgl[i + 1] == ':' && xsn_cgl[i + 2] == ':' {
            s = i + 3;
            break;
        }
        i = i + 1;
    }
    let b = s;                 // the path's first byte
    if b == 0 || b >= n || b > 4094 || xsn_cgl[b] != '/' {
        return 0;
    }
    let q = b;
    while q < n && q < 4095 && xsn_cgl[q] != 10 fuel 4096 {
        q = q + 1;
    }
    let m = wsub(q, b);        // the path's bytes
    // the root cgroup's is the root file; the path's room: 14 + it + 11 + NUL
    if m < 2 || m > 480 {
        return 0;
    }
    let k = 0;
    while k < 14 fuel 14 {
        xsn_cgq[k] = xsn_cgp[k];
        k = k + 1;
    }
    let j = 0;
    while j < m && j < 480 && b + j < 4095 fuel 4096 {
        xsn_cgq[(14 + j) & 511] = xsn_cgl[(b + j) & 4095];
        j = j + 1;
    }
    k = 14 + j;
    let t = 14;
    while t < 25 && k < 510 fuel 11 {
        xsn_cgq[k & 511] = xsn_cgp[t & 31];
        k = k + 1;
        t = t + 1;
    }
    xsn_cgq[k & 511] = 0;
    return 1;
}

// This process's cgroup's memory.max in bytes (cgroup v2): its own
// cgroup's file, which /proc/self/cgroup names; when that is unlimited
// ("max") or unreadable, the cgroup root's; 0 when that is unlimited or
// unreadable too.
fn xsn_memmax() -> u64 {
    let v = 18446744073709551615;
    if xsn_cgpath() == 1 {
        v = xsn_mm_read(bufaddr(xsn_cgq));
    }
    if v == 0 || v == 18446744073709551615 {
        v = xsn_mm_read(bufaddr(xsn_cgp));
    }
    if v == 18446744073709551615 {
        return 0;
    }
    return v;
}

// The pool's slots: TL_XE_POOL when set (XSN_POMIN .. XAD_PMAX); else,
// when TL_XE_POOL_RATE is set, XSN_PSECS seconds of that rate, at most
// what 1/XSN_PMEMDIV of the cgroup's memory.max buys at XAD_SLOTCOST bytes
// a slot (shared slab and rings, admission's and the leader's private
// tables), at least XAD_PMIN; else XAD_PMIN (the default, also when
// memory.max is unlimited or unreadable); at most XAD_PMAX. Once; logged.
fn xe_adm_size() -> u64 {
    if xsn_pn != 0 {
        return xsn_pn;
    }
    let want = imp_env(bufaddr(xsn_k_pool), 11, 0);
    // a rate only when TL_XE_POOL_RATE sets one: without it the floor
    // (larger pools measured no tx/s or memory difference at 150k-200k
    // offered)
    let rate = imp_env(bufaddr(xsn_k_prate), 16, 0);
    if rate > 1000000000 {
        rate = 1000000000;
    }
    xsn_prate = rate;
    xsn_pmem = xsn_memmax();
    let n = XAD_PMIN;
    let why = XsnPw.Floor;
    if want != 0 {
        n = want;
        if n < XSN_POMIN {
            n = XSN_POMIN;
        }
        why = XsnPw.Env;
    } else if rate != 0 && xsn_pmem != 0 {
        let r = XSN_PSECS * rate;
        let m = xsn_pmem / XSN_PMEMDIV / XAD_SLOTCOST;
        if r > XAD_PMIN || m > XAD_PMIN {
            if r <= m {
                n = r;
                why = XsnPw.Rate;
            } else {
                n = m;
                why = XsnPw.Mem;
            }
        }
        if n < XAD_PMIN {
            n = XAD_PMIN;
            why = XsnPw.Floor;
        }
    }
    if n > XAD_PMAX {
        n = XAD_PMAX;
    }
    xsn_pn = n;
    xsn_pwhy = why;
    xsn_prv = rate;
    return n;
}

// Before xm_open, after xe_adm_size: the pool's region (XM_R_RECS, its slots * XAD_SLOTB
// bytes on its own huge pages) and the general tier's footprints (XM_R_FP,
// XFP_REGB bytes: xe_rec.tl's layout), prefaulted with the rest by
// xm_open. 0, or 1.
@insns(557)
fn xe_adm_plan() -> u64 {
    xsn_init();
    let n = xsn_pn;
    if n < XAD_PMIN0 || n > XAD_PMAX || xm_plan(XM_R_RECS, n * XAD_SLOTB, 2097152) != 0 {
        return 1;
    }
    return xm_plan(XM_R_FP, XFP_REGB, 2097152);
}

// After xm_open (and xai_init), in the admission process: admission over
// the regions, with xe_adm_plan's slots.
@insns(5342429)
fn xe_adm_open() -> u64 {
    let n = xsn_pn;
    let b = xm_len(XM_R_RECS);
    if xe_adm_init(xm_at(XM_R_RECS, b), b, n) != 0 {
        // left unready: the pool's first access halts (xe_adm.tl xad_at)
        return 1;
    }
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
    if xsn_ap == 1 {
        return xsn_tok_get(t);
    }
    return xsn_hot_read(t);
}

// xe_adm_hot's read of the node's state (the consensus process).
@span(t, 20) fn xsn_hot_read(t: u64) -> u64 {
    if xsn_ready == XsnReady.Unset {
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
    if tp_if_sload(bufaddr(xsn_403), sl, v) != IfRes.Ok {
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
    if tp_if_sload(t, sl, v) != IfRes.Ok {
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
    if xsn_ready == XsnReady.Unset || (xr_flags(r) & (XR_F_HOT | XR_F_SENDER)) != (XR_F_HOT | XR_F_SENDER) {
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

// ---- admission in a process of its own (the header's caches) ----

const XSN_SB = 524288;         // seen buckets, 64 bytes each: seq, then 3 cells of key and valid_before, then
                               // the latest valid_before of a cell of another key the bucket overwrote (@56)
const XSN_SBM = 524287;
const XSN_SEENB = 33554432;    // XSN_SB * 64
const XSN_T_SEEN = 0;          // key tables (xsn_kv): the seen values of sealed blocks' admitted transactions
const XSN_T_MP = 1;            // the transactions today's path took into the mempool (hash -> head time + XSN_MPT)
const XSN_MPT = 600;           // seconds a mempool transaction stays in XSN_T_MP (the expiring window is 300)
const XSN_BAGE = 256;          // heads a balance cell stays known for
const XSN_TOKN = 8;            // tokens the leader keeps a policy for
const XSN_TOKB = 512;          // the token table: seq @0, count @8, entries @64 + 32 i (words 0..8, 8..16, 12..20, verdict + 1)
const XSN_RQE = 32;            // a request: kind | idx << 8 @0, the address @8
enum XsnRk {
    Bal = 1, // account idx's balance cell
    Tok, // a token's transfer policy
    New, // a balance by address, for a sender with no account index yet
}
const XSN_NB = 8192;           // new senders' balance cells: XSN_NB buckets of XSN_NW cells (64 bytes)
const XSN_NW = 4;
const XSN_NBB = 2097152;       // their bytes: XSN_NB * XSN_NW * 64
const XSN_RQN = 1024;          // admission's asks remembered (a direct-mapped table)
const XSN_RQMS = 20;           // an ask repeated at most this often (ms)

var xsn_ap: u64;               // 1 in admission's own process: the seams read the caches
var xsn_seen0: u64;            // the caches' shared mappings (xe_in.tl maps them before its forks)
var xsn_mp0: u64;              // the mempool's transactions (xsn_kv table XSN_T_MP)
var xsn_bal0: u64;
var xsn_baln: u64;             // balance cells: admission's account cap
var xsn_new0: u64;             // new senders' balance cells (by address)
var xsn_nst: u64;              // the leader: their fill stamp
var xsn_tok0: u64;
var xsn_rq: u64;               // the request ring (admission -> the leader, XSN_RQE bytes an entry)
var xsn_hd: u64;               // admission: the head number it checks against
var xsn_unk: u64;              // admission: 1 when xe_adm_bal found no known cell (the record waits)
var xsn_rqk: [u64; 1024];      // admission's asks: key + 1, time (ms)
var xsn_rqt: [u64; 1024];
var xsn_tb: [u8; 32];          // a token's address rebuilt from its words
var xsn_fb: [u8; 16];          // a fill's balance
var xsn_n_ask: u64;            // admission: asks sent, dropped (ring full)
var xsn_n_askd: u64;
var xsn_n_fill: u64;           // the leader: cells filled on asks, refreshed at finalization, tokens read
var xsn_n_ref: u64;
var xsn_dl0: u64;              // admission: its accounts' finalized debits its cells may not show yet (xsn_dlc)
var xsn_fk: u64;               // admission: fin ring words taken so far (xe_in.tl xin_fins)
var xsn_n_fdeb: u64;           // admission: finalized debits held against a cell, ones a cell already showed
var xsn_n_rfw: u64;            // admission: balance refusals parked for a fill at the head (xsn_refused)
var xsn_n_fcov: u64;
var xsn_n_tok: u64;
var xsn_n_put: u64;            // this process's key table cells put, taken back
var xsn_n_del: u64;
var xsn_n_ev: u64;             // seen cells overwritten before their expiry
var xsn_sbm: u64;              // the seen table's bucket mask (XSN_SBM; TL_XE_SEEN_SB, a test's, fewer)
var xsn_kv_wm: u64;            // xsn_kv_get: its bucket's @56 word when the key has no cell, else 0 (2^64 - 1: torn)
var xsn_sunk: u64;             // admission: 1 when xe_adm_seen could not know the record's seen value
var xsn_n_sx: u64;             // admission: records it sent today's path for that (xe_in.tl xin_dup)

// xe_in.tl, before its forks (once): the caches mapped shared (seen
// XSN_SEENB bytes, cap balance cells of 64 bytes, the XSN_TOKB-byte token
// table), and the request ring's id. 0, or 1 when mapped already. cap is
// admission's account cap (a power of two, at most 2^25). sb: the seen
// table's buckets, XSN_SB unless a power of two below it (a test's small
// cache, TL_XE_SEEN_SB).
var xsn_mapped: u64;
@once fn xsn_ap_map(cap: u64, rq: u64, sb: u64) -> u64 {
    if xsn_mapped == 1 {
        return 1;
    }
    xsn_mapped = 1;
    xsn_sbm = XSN_SBM;
    if sb != 0 && sb < XSN_SB && (sb & (sb - 1)) == 0 {
        xsn_sbm = sb - 1;
    }
    xsn_baln = cap & 67108863;
    xsn_seen0 = xo_map(XSN_SEENB, XO_POP);
    xsn_mp0 = xo_map(XSN_SEENB, XO_POP);
    xsn_bal0 = xo_map(64 * xsn_baln, XO_POP);
    xsn_new0 = xo_map(XSN_NBB, XO_POP);
    xsn_tok0 = xo_map(XSN_TOKB, XO_POP);
    // admission's finalized debits (xsn_dlc): private, so each of its
    // processes holds its own after the forks; untouched pages cost nothing
    xsn_dl0 = xo_map(32 * xsn_baln, XO_PRIV);
    xsn_rq = rq;
    return 0;
}

// Admission shards but 0 (xe_in.tl, TL_XE_ADM_K): their asks to shard 0,
// the account index's one writer. xe_in.tl sets the ring (xsn_ap_shard)
// and, each pass, how far shard 0 answered (xsn_ixdone).
const XSN_IXC = 1024;          // a shard's index asks remembered (direct-mapped)
var xsn_ixq: u64;              // the ask ring (xe_in.tl xin_ixq[j]): 32-byte entries, seq and address
var xsn_ixdone: u64;           // the last ask shard 0 answered (xe_in.tl xin_astep reads it each pass)
var xsn_ixk: [u64; 1024];      // this shard's asks: the address's key, its seq
var xsn_ixs: [u64; 1024];
var xsn_ixseq: u64;            // its last ask's seq
var xsn_n_ixa: u64;            // asks sent

// Admission shards but 0 (xe_in.tl, TL_XE_ADM_K; xe_adm_idx): the account index of the
// address at a: its index when it has one; else, while shard 0 has not
// answered an ask for it, XAD_IXASK with xsn_unk = 1 (asked now, unless
// asked before: the record is parked and decided again, xe_in.tl xin_wretry); else
// (shard 0 answered and it still has none: the index full) XAI_NONE, as
// shard 0's own insert answers it.
@span(a, 20) fn xsn_ixget(a: u64) -> u64 {
    let i = xai_find(a);
    if i != XAI_NONE {
        return i;
    }
    if xsn_ixneed(a) == 1 {
        xsn_unk = 1;
        return XAD_IXASK;
    }
    return XAI_NONE;
}

// Shards but 0: 1 while the address at a has no account index and shard 0
// has not answered an ask for it yet (asked now, unless asked before and
// still unanswered); 0 when it has one, or shard 0 answered and it still
// has none (the index full: no index, the general tier, as shard 0's own
// insert answers it). The account index has one writer, shard 0, as it had
// one in a single admission process: no two processes ever insert.
@span(a, 20) fn xsn_ixneed(a: u64) -> u64 {
    if xai_find(a) != XAI_NONE {
        return 0;
    }
    let key = xai_home(a) | 1;
    let h = (key >> 40) & (XSN_IXC - 1);
    if xsn_ixq == 0 {
        return 0;
    }
    let done = xsn_ixdone;
    if xsn_ixk[h] == key {
        if xsn_ixs[h] <= done {
            return 0;
        }
        return 1;
    }
    let p = xq_prod(xsn_ixq, 43);
    let f = xq_reserve(p, 1);
    if f == 0 {
        return 1;                    // the ring full: asked again at a later try
    }
    if xq_free_n(f) == 0 {
        xq_pub(p, f, 0);
        return 1;
    }
    let seq = wadd(xsn_ixseq, 1);
    let d = xq_slot(p, f, 0, 32);
    store64(d, seq);
    mem_copy(d + 8, a, 20);
    xq_pub(p, f, 1);
    xsn_ixseq = seq;
    xsn_ixk[h] = key;
    xsn_ixs[h] = seq;
    xsn_n_ixa = wadd(xsn_n_ixa, 1);
    return 1;
}

// Admission shard j's process (xe_in.tl, TL_XE_ADM_K), after its fork and
// xsn_ap_on: its asks on its own request ring rq; and the other shards
// (j > 0) find in the account index, never insert, and keep a seen table
// of their own (the table has one writer; each shard's records are its own
// senders', so only its own finalized transactions can repeat in them).
var xsn_shard: u64;          // this admission process's shard (0 the index's writer)
fn xsn_ap_shard(rq: u64, j: u64, ixq: u64) -> u64 {
    xsn_rq = rq;
    xsn_shard = j;
    if j != 0 {
        xsn_ixq = ixq;
        xsn_seen0 = xo_map(XSN_SEENB, XO_PRIV | XO_POP);
        if xsn_seen0 == 0 {
            return 1;
        }
    }
    return 0;
}

// Admission's process, after its fork: the seams read the caches.
fn xsn_ap_on() -> u64 {
    if xsn_seen0 == 0 || xsn_bal0 == 0 || xsn_new0 == 0 || xsn_tok0 == 0 {
        return 1;
    }
    xsn_ap = 1;
    return 0;
}

// Bucket i of key table t: XSN_T_SEEN the seen values, XSN_T_MP the
// transactions today's path took into the mempool.
@span(return, 64) fn xsn_kvb(t: u64, i: u64) -> u64 {
    if t == XSN_T_MP {
        if xsn_mp0 == 0 {
            rt_fatal(97);
        }
        return mem_sl(xsn_mp0, XSN_SEENB, 64 * (i & XSN_SBM), 64);
    }
    if xsn_seen0 == 0 {
        rt_fatal(97);
    }
    return mem_sl(xsn_seen0, XSN_SEENB, 64 * (i & xsn_sbm & XSN_SBM), 64);
}

// 1 when key table t is mapped (the leader's writes skip it otherwise).
@total fn xsn_kv_on(t: u64) -> u64 {
    if (t == XSN_T_MP && xsn_mp0 != 0) || (t == XSN_T_SEEN && xsn_seen0 != 0) {
        return 1;
    }
    return 0;
}

@span(return, 64) fn xsn_balc(idx: u64) -> u64 {
    if xsn_bal0 == 0 || idx >= xsn_baln {
        rt_fatal(97);
    }
    return xsn_bal0 + idx * 64;
}

// Admission: account idx's finalized debits its balance cell may not
// show yet, 32 bytes: lo @0, hi @8, the fin ring index + 1 of the last
// one @16 (0: none held); the fill head + 1 a refusal waits for @24
// (xsn_refused; 0: none).
// Every caller checks xsn_dl0 != 0 and idx < xsn_baln first; one that
// did not gets xsn_dlz, 32 bytes nothing reads as an account's.
var xsn_dlz: [u8; 32];
@span(return, 32) fn xsn_dlc(idx: u64) -> u64 {
    if xsn_dl0 == 0 || idx >= xsn_baln {
        return bufaddr(xsn_dlz);
    }
    return xsn_dl0 + idx * 32;
}

// Admission: the fill stamp of account idx's cell c (64 bytes) read as s1
// was: how many of this shard's fin ring words the leader had sent when it
// read the state the cell holds (@40, its shard + 1 @48); 0 for another
// shard's, or a cell torn since.
@span(c, 64) fn xsn_bstamp(c: u64, s1: u64) -> u64 {
    let st = load64(c + 40);
    let sj = load64(c + 48);
    if load64(c) != s1 || sj != wadd(xsn_shard, 1) {
        return 0;
    }
    return st;
}

// Admission (xe_in.tl xin_fins): its q-th fin ring word (from 0) finalized
// a transaction of account idx whose debit (lo, hi) admission's pool held
// and now frees. The leader no longer reads the sender again before it
// sends the word back, so the cell may still show the balance from before
// the block: the debit is held against the cell (xsn_bal_get takes it off
// the balance) until a fill stamped past q shows it. A cell stamped past q
// already shows it: nothing held.
fn xsn_fin(idx: u64, q: u64, lo: u64, hi: u64) -> u64 {
    if xsn_ap != 1 || xsn_dl0 == 0 || idx >= xsn_baln {
        return 0;
    }
    let c = xsn_balc(idx);
    let s1 = load64(c);
    let st = 0;
    if (s1 & 1) == 0 {
        st = xsn_bstamp(c, s1);
    }
    let d = xsn_dlc(idx);
    let m = load64(d + 16);
    if m != 0 && st >= m {
        // the cell shows every debit held: none left
        store64(d, 0);
        store64(d + 8, 0);
        store64(d + 16, 0);
    }
    if st > q {
        xsn_n_fcov = wadd(xsn_n_fcov, 1);
        return 0;
    }
    let l = load64(d);
    let nl = wadd(l, lo);
    let nh = wadd(load64(d + 8), hi);
    if nl < l {
        nh = wadd(nh, 1);
    }
    store64(d, nl);
    store64(d + 8, nh);
    store64(d + 16, wadd(q, 1));
    xsn_n_fdeb = wadd(xsn_n_fdeb, 1);
    return 1;
}

// Admission: account idx's held debits (xsn_fin) off the balance at out
// (16 bytes, at least 0), for a cell stamped st; held debits a cell
// stamped at or past the last of them shows are dropped.
unitless xsn_fin_off "a store into out: its result is a status (0), not an offset";
@span(out, 16) fn xsn_fin_off(idx: u64, st: u64, out: u64) -> u64 {
    if xsn_dl0 == 0 || idx >= xsn_baln {
        return 0;
    }
    let d = xsn_dlc(idx);
    let m = load64(d + 16);
    if m == 0 {
        return 0;
    }
    if st >= m {
        store64(d, 0);
        store64(d + 8, 0);
        store64(d + 16, 0);
        return 0;
    }
    let dl = load64(d);
    let dh = load64(d + 8);
    let bl = load64(out);
    let bh = load64(out + 8);
    if bh < dh || (bh == dh && bl < dl) {
        store64(out, 0);
        store64(out + 8, 0);
        return 1;
    }
    let rh = wsub(bh, dh);
    if bl < dl {
        rh = wsub(rh, 1);
    }
    store64(out, wsub(bl, dl));
    store64(out + 8, rh);
    return 1;
}

// Admission: record x refused for its balance (XadRej.Bal). A cell
// filled before the head admission checks against may miss funds its
// sender received since (the leader fills a cell only when asked): the
// cell is asked for again (at most every XSN_RQMS) and taken as not known
// until a fill at that head or later (@24 of xsn_dlc: the fill head + 1 it
// waits for), and 1: the caller parks x and decides it again once that
// fill is in (xe_in.tl xin_wretry). 0: the refusal stands (a cell filled
// at the head already, or none to ask for).
@span(x, XR_SZ) fn xsn_refused(x: u64) -> u64 {
    if xsn_ap != 1 || ((xr_flags(x) >> 8) & 255) != XadRej.Bal || xsn_dl0 == 0 {
        return 0;
    }
    let si = xai_find(x + XR_SENDER);
    if si >= XAD_NOIX || si >= xsn_baln {
        return 0;
    }
    let c = xsn_balc(si);
    if load64(c + 8) > xsn_hd {
        return 0;
    }
    store64(xsn_dlc(si) + 24, wadd(xsn_hd, 1));
    xsn_n_rfw = wadd(xsn_n_rfw, 1);
    xsn_ask(XsnRk.Bal, si, x + XR_SENDER);
    return 1;
}

@span(return, XSN_TOKB) fn xsn_tokp() -> u64 {
    if xsn_tok0 == 0 {
        rt_fatal(97);
    }
    return mem_sl(xsn_tok0, XSN_TOKB, 0, XSN_TOKB);
}

// Admission: key table t's value for the 32-byte key at slot (a seen slot,
// a transaction hash), 0 when it has none (or a read kept tearing:
// advisory). xsn_kv_wm: when the key has no cell, the latest valid_before
// of a cell of another key its bucket overwrote (0: none), so a key with
// no cell whose valid_before is at most that may have had one; 2^64 - 1
// when the read kept tearing.
@span(slot, 32) fn xsn_kv_get(t: u64, slot: u64) -> u64 {
    let k = load64(slot) | 1;   // the key (never 0: 0 marks an empty cell)
    let b = xsn_kvb(t, k >> 40);
    xsn_kv_wm = 18446744073709551615;
    let t = 0;
    while t < 4 fuel 4 {
        let s1 = load64(b);
        if (s1 & 1) == 0 {
            let v = 0;
            let w = load64(b + 56);
            if load64(b + 8) == k {
                v = load64(b + 16);
                w = 0;
            }
            if load64(b + 24) == k {
                v = load64(b + 32);
                w = 0;
            }
            if load64(b + 40) == k {
                v = load64(b + 48);
                w = 0;
            }
            if load64(b) == s1 {
                xsn_kv_wm = w;
                return v;
            }
        }
        t = t + 1;
    }
    return 0;
}

// Table t's one writer (XSN_T_SEEN admission's process, XSN_T_MP the
// leader): its value for slot's key = vb, in its bucket (the key's cell,
// else an empty or expired one at now, else the one expiring first). A
// cell of another key it overwrites raises the bucket's @56 word to that
// cell's valid_before (xsn_kv_get's xsn_kv_wm).
@span(slot, 32) fn xsn_kv_put(t: u64, slot: u64, vb: u64, now: u64) -> u64 {
    if xsn_kv_on(t) == 0 {
        return 0;
    }
    let k = load64(slot) | 1;   // the key (never 0: 0 marks an empty cell)
    let b = xsn_kvb(t, k >> 40);
    let c = 3;
    let i = 0;
    while i < 3 && c == 3 fuel 3 {
        if load64(mem_sl(b, 64, 8 + 16 * i, 8)) == k {
            c = i;
        }
        i = i + 1;
    }
    i = 0;
    while i < 3 && c == 3 fuel 3 {
        let e = mem_sl(b, 64, 8 + 16 * i, 16);
        if load64(e) == 0 || load64(e + 8) <= now {
            c = i;
        }
        i = i + 1;
    }
    if c == 3 {
        c = 0;
        if load64(b + 32) < load64(b + 16) {
            c = 1;
        }
        if load64(b + 48) < load64(mem_sl(b, 64, 16 + 16 * c, 8)) {
            c = 2;
        }
        xsn_n_ev = wadd(xsn_n_ev, 1);
    }
    let s = load64(b);
    store64(b, wadd(s | 1, 0));
    let e2 = mem_sl(b, 64, 8 + 16 * c, 16);
    if load64(e2) != k && load64(e2 + 8) > load64(b + 56) {
        store64(b + 56, load64(e2 + 8));
    }
    store64(e2, k);
    store64(e2 + 8, vb);
    store64(b, wadd(s | 1, 1));
    xsn_n_put = wadd(xsn_n_put, 1);
    return 0;
}

// Table t's cell of slot's key, if any, back to 0 (tests reset the tables
// with it).
@span(slot, 32) fn xsn_kv_del(t: u64, slot: u64) -> u64 {
    if xsn_kv_on(t) == 0 {
        return 0;
    }
    let k = load64(slot) | 1;   // the key (never 0: 0 marks an empty cell)
    let b = xsn_kvb(t, k >> 40);
    let i = 0;
    while i < 3 fuel 3 {
        let e = mem_sl(b, 64, 8 + 16 * i, 16);
        if load64(e) == k && load64(e + 8) != 0 {
            let s = load64(b);
            store64(b, wadd(s | 1, 0));
            store64(e + 8, 0);
            store64(b, wadd(s | 1, 1));
            xsn_n_del = wadd(xsn_n_del, 1);
        }
        i = i + 1;
    }
    return 0;
}

// Admission: one ask to the leader (a balance for account idx at a, or a
// token's policy at a), unless the same was asked within XSN_RQMS.
@span(a, 20) fn xsn_ask(kind: u64, idx: u64, a: u64) -> u64 {
    let key = kind | (idx << 8);
    if kind != XsnRk.Bal {
        key = kind | ((load64(a) ^ load64(a + 8) ^ load64(a + 12)) << 8);
    }
    let h = wmul(key, 0x9E3779B97F4A7C15) >> 54;
    let now = imp_now_ms();
    if h < XSN_RQN && xsn_rqk[h] == wadd(key, 1) && wsub(now, xsn_rqt[h]) < XSN_RQMS {
        return 0;
    }
    let p = xq_prod(xsn_rq, 41);
    let f = xq_reserve(p, 1);
    if f == 0 {
        xsn_n_askd = wadd(xsn_n_askd, 1);
        return 0;
    }
    if xq_free_n(f) == 0 {
        xq_pub(p, f, 0);
        xsn_n_askd = wadd(xsn_n_askd, 1);
        return 0;
    }
    let d = xq_slot(p, f, 0, XSN_RQE);
    store64(d, key);
    if kind == XsnRk.Bal {
        store64(d, kind | (idx << 8));
    }
    mem_copy(d + 8, a, 20);
    xq_pub(p, f, 1);
    if h < XSN_RQN {
        xsn_rqk[h] = wadd(key, 1);
        xsn_rqt[h] = now;
    }
    xsn_n_ask = wadd(xsn_n_ask, 1);
    return 1;
}

// A new sender's balance cell (by address): bucket b's cell w, 64 bytes:
// seq @0, head number + 1 @8, code | fill stamp << 8 @16, lo @24, hi @32,
// the address @40..60. The leader writes them, admission reads.
// Before the table is mapped (never, after xsn_ap_map): a zeroed spare
// cell, which reads as not known.
var xsn_newz: [u8; 64];
@span(return, 64) fn xsn_newc(b: u64, w: u64) -> u64 {
    if xsn_new0 == 0 {
        return bufaddr(xsn_newz);
    }
    return mem_sl(xsn_new0, XSN_NBB, 64 * (XSN_NW * (b & (XSN_NB - 1)) + (w & (XSN_NW - 1))), 64);
}

// Admission: the cell by address of a sender with no index yet, when it
// is known (filled for a, not torn, read within XSN_BAGE heads): its code,
// the balance into out; else 256.
@span(a, 20, out, 16) fn xsn_new_get(a: u64, out: u64) -> u64 {
    let b = xai_home(a) >> 40;
    let w = 0;
    while w < XSN_NW fuel 4 {
        let c = xsn_newc(b, w);
        let s1 = load64(c);
        let hd = load64(c + 8);
        let rc = load64(c + 16) & 255;
        let lo = load64(c + 24);
        let hi = load64(c + 32);
        if s1 != 0 && (s1 & 1) == 0 && hd != 0 && wadd(hd, XSN_BAGE) > xsn_hd && load64(c + 40) == load64(a) && load64(c + 48) == load64(a + 8) && load64(c + 52) == load64(a + 12) && load64(c) == s1 {
            store64(out, lo);
            store64(out + 8, hi);
            return rc;
        }
        w = w + 1;
    }
    return 256;
}

// The leader: the cell by address of a (admission's ask for a sender with
// no index yet) from the state at head number hd: a's cell in its bucket,
// else the one filled longest ago.
@span(a, 20) fn xsn_new_fill(a: u64, hd: u64) -> u64 {
    if xsn_new0 == 0 {
        return 0;
    }
    let b = xai_home(a) >> 40;
    let v = 0;
    let old = 18446744073709551615;
    let hit = 0;
    let w = 0;
    while w < XSN_NW fuel 4 {
        let c = xsn_newc(b, w);
        if hit == 0 && load64(c + 40) == load64(a) && load64(c + 48) == load64(a + 8) && load64(c + 52) == load64(a + 12) {
            v = w;
            hit = 1;
        }
        if hit == 0 && (load64(c + 16) >> 8) < old {
            v = w;
            old = load64(c + 16) >> 8;
        }
        w = w + 1;
    }
    let fb = bufaddr(xsn_fb);
    let rc = xsn_bal_read(a, fb) & 255;
    xsn_nst = wadd(xsn_nst, 1);
    let c = xsn_newc(b, v);
    let s = load64(c);
    store64(c, wadd(s | 1, 0));
    store64(c + 8, wadd(hd, 1));
    store64(c + 16, rc | (xsn_nst << 8));
    store64(c + 24, load64(fb));
    store64(c + 32, load64(fb + 8));
    store64(c + 40, load64(a));
    store64(c + 48, load64(a + 8));
    store64(c + 52, load64(a + 12));
    store64(c, wadd(s | 1, 1));
    xsn_n_fill = wadd(xsn_n_fill, 1);
    return 0;
}

// Admission's xe_adm_bal: account idx's cell when it is known (filled, not
// torn, and read within XSN_BAGE heads): its code, the balance into out;
// else xsn_unk = 1, an ask, and XadRej.Acct (the caller waits). A sender
// with no index yet (admission inserts one only once it pays, xe_adm.tl)
// has its cell by address instead (asked for, and waited on, the same
// way), which also stands in for a just-indexed sender's cell by index
// until the leader fills that one. A sender the index cannot take (full,
// or in its stash) has no cell: XadRej.Acct, today's path answers it.
@span(a, 20, out, 16) fn xsn_bal_get(a: u64, idx: u64, out: u64) -> u64 {
    store64(out, 0);
    store64(out + 8, 0);
    if idx >= XR_NOIDX {
        if xai_count() >= xai_maxa || xai_find(a) != XAI_NONE {
            return XadRej.Acct;
        }
        let nr = xsn_new_get(a, out);
        if nr < 256 {
            return nr;
        }
        xsn_unk = 1;
        xsn_ask(XsnRk.New, 0, a);
        return XadRej.Acct;
    }
    if idx >= xsn_baln {
        return XadRej.Acct;
    }
    let c = xsn_balc(idx);
    let s1 = load64(c);
    let hd = load64(c + 8);
    let rc = load64(c + 16);
    let lo = load64(c + 24);
    let hi = load64(c + 32);
    let st = load64(c + 40);
    let sj = load64(c + 48);
    let wh = 0;
    if xsn_dl0 != 0 {
        wh = load64(xsn_dlc(idx) + 24);
        if wh != 0 && hd >= wh {
            store64(xsn_dlc(idx) + 24, 0);
            wh = 0;
        }
    }
    if wh != 0 {
        // refused for its balance on a cell from before the head
        // (xsn_refused): not known until the fill it asked for
        xsn_ask(XsnRk.Bal, idx, a);
        xsn_unk = 1;
        return XadRej.Acct;
    }
    if s1 != 0 && (s1 & 1) == 0 && load64(c) == s1 && hd != 0 && wadd(hd, XSN_BAGE) > xsn_hd {
        store64(out, lo);
        store64(out + 8, hi);
        if sj != wadd(xsn_shard, 1) {
            st = 0;
        }
        xsn_fin_off(idx, st, out);
        return rc & 255;
    }
    xsn_ask(XsnRk.Bal, idx, a);
    let nr = xsn_new_get(a, out);
    if nr < 256 {
        xsn_fin_off(idx, 0, out);
        return nr;
    }
    xsn_unk = 1;
    return XadRej.Acct;
}

// The leader: account idx's cell from the state (xsn_bal_read of a) at
// head number hd, on an ask of admission shard j's, stamped with st: how
// many fin ring words the leader has sent that shard so far (xe_src_adm.tl
// xsa_nsent). Every one of them went out after its block was in the state
// this reads (xsa_flush runs once the block is), so the cell shows each
// one's debit; admission holds the debits of later words against the cell
// (xsn_fin) until a fill stamped past them.
@span(a, 20) fn xsn_bal_fill(idx: u64, a: u64, hd: u64, st: u64, j: u64) -> u64 {
    if xsn_bal0 == 0 || idx >= xsn_baln {
        return 0;
    }
    let b = bufaddr(xsn_fb);
    let rc = xsn_bal_read_k(a, 0, b) & 255;
    let c = xsn_balc(idx);
    let s = load64(c);
    store64(c, wadd(s | 1, 0));
    store64(c + 8, wadd(hd, 1));
    store64(c + 16, rc);
    store64(c + 24, load64(b));
    store64(c + 32, load64(b + 8));
    store64(c + 40, st);
    store64(c + 48, wadd(j, 1));
    store64(c, wadd(s | 1, 1));
    xsn_n_fill = wadd(xsn_n_fill, 1);
    return 0;
}

// Admission's xe_adm_hot: the token's policy from the leader's table; a
// token not there yet is asked for and not hot (the general tier): 2, so
// xad_hotq does not keep that answer for the head and the next record of
// the token reads the table again once the leader added it.
@span(t, 20) fn xsn_tok_get(t: u64) -> u64 {
    let p = xsn_tokp();
    let w0 = load64(t);
    let w1 = load64(t + 8);
    let w2 = load64(t + 12);
    let k = 0;
    while k < 4 fuel 4 {
        let s1 = load64(p);
        if (s1 & 1) == 0 {
            let n = load64(p + 8);
            let v = 0;
            let i = 0;
            while i < n && i < XSN_TOKN fuel 8 {
                let e = mem_sl(p, XSN_TOKB, 64 + 32 * i, 32);
                if load64(e) == w0 && load64(e + 8) == w1 && load64(e + 16) == w2 {
                    v = load64(e + 24);
                }
                i = i + 1;
            }
            if load64(p) == s1 {
                if v != 0 {
                    return wsub(v, 1) & 1;
                }
                xsn_ask(XsnRk.Tok, 0, t);
                return 2;
            }
        }
        k = k + 1;
    }
    return 0;
}

// Admission's own process: the column the leader published for token t
// (xsn_tok_add), XR_NOCOL when it has none yet (or the read kept tearing).
@span(t, 20) fn xsn_tok_col(t: u64) -> u64 {
    let p = xsn_tokp();
    let w0 = load64(t);
    let w1 = load64(t + 8);
    let w2 = load64(t + 12);
    let k = 0;
    while k < 4 fuel 4 {
        let s1 = load64(p);
        if (s1 & 1) == 0 {
            let n = load64(p + 8);
            let v = 0;
            let i = 0;
            while i < n && i < XSN_TOKN fuel 8 {
                let e = mem_sl(p, XSN_TOKB, 64 + 32 * i, 32);
                if load64(e) == w0 && load64(e + 8) == w1 && load64(e + 16) == w2 {
                    v = load64(e + 24);
                }
                i = i + 1;
            }
            if load64(p) == s1 {
                if v == 0 {
                    return XR_NOCOL;
                }
                return (v >> 8) & 65535;
            }
        }
        k = k + 1;
    }
    return XR_NOCOL;
}

// The leader: token t's entry word, its verdict + 1 (bits 0-1) and the
// column the leader's own numbering gives it (xe_adm_tcol, x3's xi_tokid
// under xi_ax) << 8, taken for a hot token only (col: the entry's column so
// far, XR_NOCOL for none).
@span(t, 20) fn xsn_tok_word(t: u64, hot: u64, col: u64) -> u64 {
    let c = col & 65535;
    if hot == 1 && c == XR_NOCOL {
        c = xe_adm_tcol(t) & 65535;
    }
    return wadd(hot & 1, 1) | (c << 8);
}

// The leader: token t in the table (its policy read now, its column with
// it), when it is not yet and there is room.
@span(t, 20) fn xsn_tok_add(t: u64) -> u64 {
    if xsn_tok0 == 0 {
        return 0;
    }
    let p = xsn_tokp();
    let n = load64(p + 8);
    if n >= XSN_TOKN {
        return 0;
    }
    let w0 = load64(t);
    let w1 = load64(t + 8);
    let w2 = load64(t + 12);
    let i = 0;
    while i < n && i < XSN_TOKN fuel 8 {
        let e = mem_sl(p, XSN_TOKB, 64 + 32 * i, 32);
        if load64(e) == w0 && load64(e + 8) == w1 && load64(e + 16) == w2 {
            return 0;
        }
        i = i + 1;
    }
    let v = xsn_tok_word(t, xsn_hot_read(t) & 1, XR_NOCOL);
    let s = load64(p);
    store64(p, wadd(s | 1, 0));
    let e2 = mem_sl(p, XSN_TOKB, 64 + 32 * n, 32);
    store64(e2, w0);
    store64(e2 + 8, w1);
    store64(e2 + 16, w2);
    store64(e2 + 24, v);
    store64(p + 8, n + 1);
    store64(p, wadd(s | 1, 1));
    xsn_n_tok = wadd(xsn_n_tok, 1);
    return 1;
}

// The leader, at a new head: every token's policy read again.
fn xsn_tok_refresh() -> u64 {
    if xsn_tok0 == 0 {
        return 0;
    }
    let p = xsn_tokp();
    let n = load64(p + 8);
    let a = bufaddr(xsn_tb);
    let i = 0;
    while i < n && i < XSN_TOKN fuel 8 {
        let e = mem_sl(p, XSN_TOKB, 64 + 32 * i, 32);
        store64(a, load64(e));
        store64(a + 8, load64(e + 8));
        store64(a + 12, load64(e + 16));
        let v = xsn_tok_word(a, xsn_hot_read(a) & 1, load64(e + 24) >> 8);
        if v != load64(e + 24) {
            let s = load64(p);
            store64(p, wadd(s | 1, 0));
            store64(e + 24, v);
            store64(p, wadd(s | 1, 1));
        }
        xsn_n_tok = wadd(xsn_n_tok, 1);
        i = i + 1;
    }
    return 0;
}

// The caches' counters (the stats line): 0 asks, 1 asks dropped, 2 fills,
// 3 refreshes, 4 token reads, 5 seen puts, 6 seen takebacks, 7 evictions,
// 8 records whose seen value was not known (sent today's path).
@total fn xsn_count(k: u64) -> u64 {
    if k == 8 { return xsn_n_sx; }
    if k == 0 { return xsn_n_ask; }
    if k == 1 { return xsn_n_askd; }
    if k == 2 { return xsn_n_fill; }
    if k == 3 { return xsn_n_ref; }
    if k == 4 { return xsn_n_tok; }
    if k == 5 { return xsn_n_put; }
    if k == 6 { return xsn_n_del; }
    return xsn_n_ev;
}
