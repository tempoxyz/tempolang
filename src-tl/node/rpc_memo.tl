// Answers shared between the read workers (node/rpc_workers.tl): the
// result bytes of an expensive request (eth_call, eth_estimateGas,
// eth_getProof, eth_createAccessList, the debug_/trace_ calls and replays),
// kept in memory every worker maps (MAP_SHARED, made before the first
// fork), so the same request again, on any worker, copies bytes instead of
// executing. A result is kept only when it is a success and is found again
// only by the exact method and params bytes and one of two tags:
//   head   the answer reads the head's state (eth_call and the rest): the
//          tag is the follower's input count and stored-block count as the
//          image saw them (rjm_tag), so only workers of one generation (one
//          committed head) share it
//   fixed  the answer names its block or transaction (debug_traceTransaction,
//          trace_transaction, trace_get, trace_replayTransaction,
//          debug_traceBlockByHash, and debug_traceBlockByNumber, trace_block
//          and trace_replayBlockTransactions without a block tag word): the
//          tag is the reorg count, so it outlives generations and a reorg
//          ends it; a null result is never kept
// Params naming "pending" are never kept (the follower's pool changes them
// between inputs). Each worker writes only its own partition (its slot;
// in-process, without workers, partition 0): a direct-mapped table of
// RJM_NB entries and a ring of RJM_RING bytes holding key then result. A
// writer moves the ring's running count before overwriting bytes and marks
// an entry odd while writing it (a seqlock: x86-64 keeps stores in order
// and loads in order); a reader copies the bytes out, then checks the entry
// unchanged and the ring not past it, else computes the answer itself. The
// H line's fifth number 1 (no cache) turns this off too; the validator
// never turns it on. tests/node/rpc compares answers twice with and
// without it byte for byte. Names rjm_.

const RJM_PARTS = 64;
const RJM_NB = 16384;                // entries per partition (power of two)
const RJM_ENT = 48;                  // seq, hash, tag, pos, key length, value length
const RJM_HDR = 64;                  // running count @0, hits @8, kept @16
const RJM_RING = 33554432;
const RJM_PSZ = 34344960;            // RJM_HDR + RJM_NB * RJM_ENT + RJM_RING, rounded to 4096
const RJM_MAXV = 8388608;
const RJM_KCAP = 131072;
const RJM_HEAD = 1;
const RJM_FIXED = 2;

var rjm_on: u64;                     // 1: the follower asked for it (H line)
var rjm_mem: u64;                    // RJM_PARTS * RJM_PSZ shared bytes
var rjm_me: u64;                     // this process's partition
var rjm_tick: u64;                   // the follower's input lines other than J
var rjm_reorgs: u64;
var rjm_scr: u64;                    // RJM_MAXV private scratch
var rjm_kb: u64;                     // the request's key bytes
var rjm_kn: u64;
var rjm_kh: u64;
var rjm_kc: u64;                     // its class, 0: not kept
var rjm_pend: [u8; 16] = "\"pending\"";
var rjm_w1: [u8; 16] = "\"latest\"";
var rjm_w2: [u8; 16] = "\"safe\"";
var rjm_w3: [u8; 16] = "\"finalized\"";
var rjm_w4: [u8; 16] = "\"earliest\"";
var rjm_m1: [u8; 16] = "eth_call";
var rjm_m2: [u8; 16] = "eth_estimateGas";
var rjm_m3: [u8; 16] = "eth_getProof";
var rjm_m4: [u8; 24] = "eth_createAccessList";
var rjm_m5: [u8; 16] = "debug_traceCall";
var rjm_m6: [u8; 16] = "trace_call";
var rjm_m7: [u8; 16] = "trace_callMany";
var rjm_f1: [u8; 24] = "debug_traceTransaction";
var rjm_f2: [u8; 24] = "trace_transaction";
var rjm_f3: [u8; 16] = "trace_get";
var rjm_f4: [u8; 24] = "trace_replayTransaction";
var rjm_f5: [u8; 24] = "debug_traceBlockByHash";
var rjm_b1: [u8; 32] = "debug_traceBlockByNumber";
var rjm_b2: [u8; 16] = "trace_block";
var rjm_b3: [u8; 32] = "trace_replayBlockTransactions";

// The shared partitions, once, in the follower before any fork.
fn rjm_init() -> u64 {
    if rjm_mem != 0 || rjm_on == 0 {
        return 0;
    }
    // mmap(0, len, PROT_READ|PROT_WRITE, MAP_SHARED|MAP_ANONYMOUS, -1, 0)
    let p = syscall6(9, 0, RJM_PARTS * RJM_PSZ, 3, 33, wsub(0, 1), 0);
    if rh_bad(p) {
        rjm_on = 0;
        return 1;
    }
    rjm_mem = p;
    rjm_scr = nd_mmap(RJM_MAXV);
    rjm_kb = nd_mmap(RJM_KCAP);
    return 0;
}

@total fn rjm_tag(c: u64) -> u64 {
    if c == RJM_FIXED {
        return rjm_reorgs;
    }
    return wadd(wmul(rjm_tick, 4294967296), rpc_n_blocks);
}

// Whether the method m..m+mn is the NUL-terminated name s.
fn rjm_eq(m: u64, mn: u64, s: u64) -> u64 {
    let i = 0;
    while i < mn fuel 64 {
        if load8(s + i) != load8(m + i) {
            return 0;
        }
        i = i + 1;
    }
    if load8(s + mn) != 0 {
        return 0;
    }
    return 1;
}

// The method's class: RJM_HEAD, RJM_FIXED or 0 (not kept).
fn rjm_class(m: u64, mn: u64, pp: u64, pn: u64) -> u64 {
    if rjm_eq(m, mn, bufaddr(rjm_f1)) == 1 || rjm_eq(m, mn, bufaddr(rjm_f2)) == 1 || rjm_eq(m, mn, bufaddr(rjm_f3)) == 1 || rjm_eq(m, mn, bufaddr(rjm_f4)) == 1 || rjm_eq(m, mn, bufaddr(rjm_f5)) == 1 {
        return RJM_FIXED;
    }
    if rjm_eq(m, mn, bufaddr(rjm_b1)) == 1 || rjm_eq(m, mn, bufaddr(rjm_b2)) == 1 || rjm_eq(m, mn, bufaddr(rjm_b3)) == 1 {
        if rwp_has(pp, pn, bufaddr(rjm_w1), 8) == 1 || rwp_has(pp, pn, bufaddr(rjm_w2), 6) == 1 || rwp_has(pp, pn, bufaddr(rjm_w3), 11) == 1 || rwp_has(pp, pn, bufaddr(rjm_w4), 10) == 1 {
            return RJM_HEAD;
        }
        return RJM_FIXED;
    }
    if rjm_eq(m, mn, bufaddr(rjm_m1)) == 1 || rjm_eq(m, mn, bufaddr(rjm_m2)) == 1 || rjm_eq(m, mn, bufaddr(rjm_m3)) == 1 || rjm_eq(m, mn, bufaddr(rjm_m4)) == 1 || rjm_eq(m, mn, bufaddr(rjm_m5)) == 1 || rjm_eq(m, mn, bufaddr(rjm_m6)) == 1 || rjm_eq(m, mn, bufaddr(rjm_m7)) == 1 {
        return RJM_HEAD;
    }
    return 0;
}

// One partition's entry for the key: the result's length + 1 (copied to
// rjm_scr), or 0.
fn rjm_get(part: u64, tag: u64) -> u64 {
    let e = part + RJM_HDR + (rjm_kh & (RJM_NB - 1)) * RJM_ENT;
    let s1 = load64(e);
    if s1 == 0 || (s1 & 1) == 1 {
        return 0;
    }
    if load64(e + 8) != rjm_kh || load64(e + 16) != tag || load64(e + 32) != rjm_kn {
        return 0;
    }
    let pos = load64(e + 24);
    let vn = load64(e + 40);
    if vn > RJM_MAXV || load64(part) < pos {
        return 0;
    }
    let r = part + RJM_HDR + RJM_NB * RJM_ENT + (pos % RJM_RING);
    if (pos % RJM_RING) + rjm_kn + vn > RJM_RING {
        return 0;
    }
    let i = 0;
    while i < rjm_kn fuel RJM_KCAP {
        if load8(r + i) != load8(rjm_kb + i) {
            return 0;
        }
        i = i + 1;
    }
    mem_copy(rjm_scr, r + rjm_kn, vn);
    let w = load64(part);
    if load64(e) != s1 || w < pos || w - pos > RJM_RING {
        return 0;
    }
    return vn + 1;
}

// Before dispatch: the request's key (class, method, params); 1 when its
// result was found and written after "result":.
fn rjm_try(m: u64, mn: u64, pp: u64, pn: u64) -> u64 {
    rjm_kc = 0;
    if rjm_on == 0 || rjc_no == 1 || (rwp_role == 0 && rwp_n != 0) {
        return 0;
    }
    if mn + pn + 2 > RJM_KCAP || rwp_has(pp, pn, bufaddr(rjm_pend), 9) == 1 {
        return 0;
    }
    let c = rjm_class(m, mn, pp, pn);
    if c == 0 {
        return 0;
    }
    rjm_init();
    if rjm_mem == 0 {
        return 0;
    }
    store8(rjm_kb, c);
    mem_copy(rjm_kb + 1, m, mn);
    store8(rjm_kb + 1 + mn, 0);
    mem_copy(rjm_kb + 2 + mn, pp, pn);
    rjm_kn = mn + pn + 2;
    // FNV-1a
    let h = 0xcbf29ce484222325;
    let i = 0;
    while i < rjm_kn fuel RJM_KCAP {
        h = wmul(h ^ load8(rjm_kb + i), 0x100000001b3);
        i = i + 1;
    }
    rjm_kh = h;
    rjm_kc = c;
    let tag = rjm_tag(c);
    let q = 0;
    while q < RJM_PARTS fuel RJM_PARTS {
        let n = rjm_get(rjm_mem + q * RJM_PSZ, tag);
        if n != 0 {
            let me = rjm_mem + rjm_me * RJM_PSZ;
            store64(me + 8, load64(me + 8) + 1);
            rjm_kc = 0;
            rj_json(rjm_scr, n - 1);
            return 1;
        }
        q = q + 1;
    }
    return 0;
}

// After a successful dispatch: keep the result bytes rj + p0 .. rj_n.
fn rjm_put(p0: u64) -> u64 {
    let c = rjm_kc;
    rjm_kc = 0;
    if c == 0 || rjm_mem == 0 || rj_full == 1 || rj_n <= p0 {
        return 0;
    }
    let vn = rj_n - p0;
    if vn > RJM_MAXV || rjm_kn + vn > RJM_RING / 4 {
        return 0;
    }
    if c == RJM_FIXED && vn == 4 && load8(rj + p0) == 'n' {
        return 0;
    }
    let part = rjm_mem + rjm_me * RJM_PSZ;
    let tot = rjm_kn + vn;
    let pos = load64(part);
    if (pos % RJM_RING) + tot > RJM_RING {
        pos = pos + (RJM_RING - (pos % RJM_RING));
    }
    store64(part, pos + tot);
    let r = part + RJM_HDR + RJM_NB * RJM_ENT + (pos % RJM_RING);
    mem_copy(r, rjm_kb, rjm_kn);
    mem_copy(r + rjm_kn, rj + p0, vn);
    let e = part + RJM_HDR + (rjm_kh & (RJM_NB - 1)) * RJM_ENT;
    let s = load64(e);
    if (s & 1) == 0 {
        s = s + 1;
    }
    store64(e, s);
    store64(e + 8, rjm_kh);
    store64(e + 16, rjm_tag(c));
    store64(e + 24, pos);
    store64(e + 32, rjm_kn);
    store64(e + 40, vn);
    store64(e, s + 1);
    store64(part + 16, load64(part + 16) + 1);
    return 0;
}

// The summary line: hits (o 8) or kept answers (o 16) over the partitions.
fn rjm_sum(o: u64) -> u64 {
    let t = 0;
    let q = 0;
    while q < RJM_PARTS fuel RJM_PARTS {
        t = t + load64(rjm_mem + q * RJM_PSZ + o);
        q = q + 1;
    }
    return t;
}
@legacy;
