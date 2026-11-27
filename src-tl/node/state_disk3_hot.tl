// state_disk3_hot.tl: the expiring-nonce precompile's ring and seen set as
// STATE_FILES=disk3's miss answer (prefix d3h_; docs/engine/disk3.md 9),
// over store/v2.tl's generic v2q_* tables, the store half of
// node/state_disk2_hot.tl (29247689) unchanged. Every transaction with an
// expiring nonce reads, under the Nonce precompile 0x4e4f4e4345 00..,
// seen[new hash], the ring slot at the pointer ring[ptr] and
// seen[ring[ptr]]: slots the record table has not held since the ring last
// came round (3,000,000 of them from T11), so store reads on the node's
// thread. Held here: ring[i] for every i below the capacity (by index) and
// seen[h] for every hash h in the ring (an open-addressing table of hashed
// slots naming value entries), read in two passes over the owner's pages
// (v2q_scan) by a builder forked at open over a v2 reader slot
// (node/state_disk2_rd.tl, finalized layers only) while the node runs;
// misses go to the store until it is adopted.
//
// The answer of a record-table MISS on the owner (node/state_disk3.tl
// d3_slot, before v2_slot), never a read of the state: a miss is a key no
// pending block wrote, whose answer must be the finalized value, and these
// tables hold the finalized values of
//   - every slot the seen table names (its value);
//   - ring[i], for i the pointer (predicted one past the last ring slot
//     answered, else the pointer slot as the position sees it);
//   - seen[ring[i]] of the ring slot just answered when the seen table
//     does not name it: zero (seen[h] is nonzero only while h is in the
//     ring, and the table names every nonzero one);
//   - any other owner slot (a new hash's seen slot) that the other-keys
//     set does not hold: zero (path 4, d3h_zok's rule below; the proof
//     in docs/engine/disk3.md 9, "Absent keys");
// anything else (2D nonces, a key the set holds) goes to the store.
// The table's version chains, overlays and journal hold every pending
// write of those slots as they hold any slot's; the answer becomes the
// entry's committed value as any fill does.
//
// Sync: a committed value leaves the record table only at an eviction, so
// before each one (d3_idle) the ring slots committed since the last sync
// (the committed pointer then to the committed pointer now) and the seen
// slots of the hashes they held and hold are written into the tables from
// the entries' committed values; a key written since is resident until
// then (only eviction drops entries, and a version is never evicted). A
// ring that may have come round (as many slot entries on the owner as the
// ring holds) is read again after the eviction (in this process, its kept
// layers popped first). A committed destroy of the precompile (no chain
// makes one; the differential workload does) drops the tables (off 12). Only the store's owner process answers: the split
// mempool process and the builder read the store.
//
// Exits: 75 a table accessor outside the mapping.

const D3H_CAP = 3000000;            // ring capacity (T11; 300,000 before, within it)
const D3H_QB = 201326592;           // seen table: 4,194,304 cells of V2Q_E (48)
const D3H_RB = 96000000;            // ring values: D3H_CAP * 32
const D3H_SB = 96000000;            // seen values: D3H_CAP entries * 32
const D3H_FB = 24000000;            // free seen entries: D3H_CAP * 8
const D3H_B = 417326592;            // all four
const D3H_ZO = 417330688;           // and a 4096-byte header (the builder's words), then
const D3H_ZB = 67108864;            // the owner's other keys: a key set (d3h_zput) of 8,388,608 cells
const D3H_ZCAP = 8388608;
const D3H_M = 484439552;            // the mapping
const D3H_PN = 65536;               // keys evicted while a builder reads, kept for its adoption
const D3H_QMAX = 3565158;           // 85% of the cells: past this the set is not held

var d3h_mem: u64;                   // the mapping (shared with the builder), 0 before d3h_init
var d3h_pid: u64;                   // the process that answers from it
var d3h_st: u64;                    // 0 not built, 1 held, 2 not held, 3 a builder is reading it
var d3h_cpid: u64;
var d3h_slot: u64;                  // the builder's v2 reader slot
var d3h_polls: u64;
var d3h_wst: [u8; 16];
var d3h_ts: [u8; 16];
var d3h_p0: u64;                    // the committed ring pointer at the last build or sync
var d3h_nq: u64;
var d3h_nj: u64;
var d3h_nf: u64;
var d3h_exp: u64;                   // the ring slot predicted next
var d3h_ev: u64;                    // 1: d3h_eraw is ring[d3h_exp]'s slot
var d3h_sv: u64;                    // 1: d3h_sraw is seen[the ring slot just answered]'s slot
var d3h_hr: u64;                    // answers: ring, seen, absent seen; to the store
var d3h_hs: u64;
var d3h_ha: u64;
var d3h_fall: u64;
var d3h_ms: u64;
var d3h_syncs: u64;
var d3h_why: u64;
var d3h_naddr: [u8; 32] = "NONCE";
var d3h_ohk: [u8; 32];
var d3h_kb: [u8; 64];
var d3h_raw: [u8; 32];
var d3h_hk: [u8; 32];
var d3h_eraw: [u8; 32];
var d3h_sraw: [u8; 32];
var d3h_old: [u8; 32];
var d3h_w: [u8; 32];
var d3h_v: [u8; 32];
var d3h_hkv: u64;                   // 1: d3h_hk is keccak of d3h_raw2, the slot d3h_answer was last asked
var d3h_raw2: [u8; 32];
var d3h_check: u64;                 // 1 (tests, TL_D3H_CHECK=1): every answer read from the store too; a difference halts (75)
var d3h_cmp: [u8; 32];
var d3h_m7: [u8; 48] = "state_disk3: nonce answer differs, path ";
// Absent keys (path 4): an owner slot the seen table does not name, that is
// not the ring slot predicted, and whose hashed key the other-keys set
// does not hold, is zero. The set holds every owner slot of the store's view
// at the build that the seen table did not name, and every owner slot the
// table evicted since with a nonzero committed value the seen table did not
// name then (store/v3_rt.tl's eviction record, drained after each eviction:
// d3h_evdrain). A key the record table does not hold was last written
// before its last eviction (or the build's view), so its committed value is
// the one recorded then: nonzero ones are named or in the set.
var d3h_zok: u64;                   // 1: the set is complete (the tables held and no record lost)
var d3h_hz: u64;                    // absent answers
var d3h_zcan: u64;                  // tests (TL_D3H_ZCAN=1, the canary): the set not asked
var d3h_zck: [u8; 16] = "TL_D3H_ZCAN=";
var d3h_zek: [u8; 16] = "TL_D3H_ZERO=";
var d3h_zon: u64;                   // 0 (TL_D3H_ZERO=0): absent keys go to the store as before
var d3h_eqk: [u8; 16] = "TL_D3H_EVQ=";  // tests: the eviction record's limit (store/v3_rt.tl v3t_evwatch)
var d3h_evx: u64;                   // evictions resumed after a full record (d3h_evict)
var d3h_pend: [u64; 65536];         // keys evicted while a builder reads (their prefixes)
@capacity(65536, drop) var d3h_npend: u64;
var d3h_pover: u64;                 // 1: more than D3H_PN of them

@trusted("raw syscall: madvise(MADV_REMOVE) of the D3H_M-byte shared anonymous mapping d3h_mem names (nd_shm made it): its pages are freed, and it reads as zeros in every process that maps it") fn d3h_zero() -> u64 {
    if d3h_mem != 0 {
        syscall6(28, d3h_mem, D3H_M, 9, 0, 0, 0);
    }
    return 0;
}

@trusted("raw syscall: exit_group(code) of the builder; no memory argument") fn d3h_exit(code: u64) -> u64 {
    syscall6(231, code, 0, 0, 0, 0, 0);
    return 0;
}

@trusted("raw syscall: setpriority(PRIO_PROCESS, this process, 10): the builder yields the cores to the node; no memory argument") fn d3h_nice() -> u64 {
    syscall6(141, 0, 0, 10, 0, 0, 0);
    return 0;
}

@trusted("raw syscall: wait4(pid, d3h_wst, WNOHANG when nohang, 0) on the builder this process forked, retried on EINTR; its own 16-byte status buffer") fn d3h_wait(pid: u64, nohang: u64) -> u64 {
    let r = syscall6(61, pid, bufaddr(d3h_wst), nohang, 0, 0, 0);
    while r == wsub(0, 4) fuel 1048576 {
        r = syscall6(61, pid, bufaddr(d3h_wst), nohang, 0, 0, 0);
    }
    return r;
}

@trusted("raw syscall: clock_gettime(CLOCK_MONOTONIC) into its own 16-byte d3h_ts; milliseconds") fn d3h_now() -> u64 {
    syscall6(228, 1, bufaddr(d3h_ts), 0, 0, 0, 0);
    return wadd(wmul(load64(bufaddr(d3h_ts)), 1000), load64(bufaddr(d3h_ts) + 8) / 1000000);
}

@trusted("d3h_mem is 0 (halts) or the D3H_M-byte mapping nd_shm made (d3h_init): returned with that span") @span(return, D3H_M) fn d3h_tab() -> u64 {
    if d3h_mem == 0 {
        exit(75);
    }
    return d3h_mem;
}

@span(return, D3H_QB) fn d3h_q() -> u64 {
    return mpt_sl(d3h_tab(), D3H_M, 0, D3H_QB);
}

@span(return, D3H_RB) fn d3h_ring() -> u64 {
    return mpt_sl(d3h_tab(), D3H_M, D3H_QB, D3H_RB);
}

@span(return, D3H_SB) fn d3h_svals() -> u64 {
    return mpt_sl(d3h_tab(), D3H_M, D3H_QB + D3H_RB, D3H_SB);
}

@span(return, D3H_FB) fn d3h_free() -> u64 {
    return mpt_sl(d3h_tab(), D3H_M, D3H_QB + D3H_RB + D3H_SB, D3H_FB);
}

@span(return, 64) fn d3h_hdr() -> u64 {
    return mpt_sl(d3h_tab(), D3H_M, D3H_B, 64);
}

@span(return, D3H_ZB) fn d3h_z() -> u64 {
    return mpt_sl(d3h_tab(), D3H_M, D3H_ZO, D3H_ZB);
}

@span(return, 32) fn d3h_rv(i: u64) -> u64 {
    if i >= D3H_CAP {
        exit(75);
    }
    return mpt_sl(d3h_ring(), D3H_RB, 32 * i, 32);
}

@span(return, 32) fn d3h_svv(j: u64) -> u64 {
    if j >= D3H_CAP {
        exit(75);
    }
    return mpt_sl(d3h_svals(), D3H_SB, 32 * j, 32);
}

@total @span(p, 8) fn d3h_put64be(p: u64, v: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        store8(p + i, (v >> (8 * (7 - i))) & 255);
        i = i + 1;
    }
    return 0;
}

// The low word of big-endian 32-byte p.
@total @span(p, 32) fn d3h_be64(p: u64) -> u64 {
    let v = 0;
    let i = 24;
    while i < 32 fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

// ring[i]'s raw slot: keccak(i . 2).
@span(out, 32) fn d3h_rslot(i: u64, out: u64) -> u64 {
    let b = bufaddr(d3h_kb);
    pf_zero(b, 64);
    d3h_put64be(mpt_sl(b, 64, 24, 8), i);
    d3h_put64be(mpt_sl(b, 64, 56, 8), 2);
    st_keccak256(b, 64, out);
    return 0;
}

// seen[h]'s raw slot: keccak(h . 1).
@span(h, 32, out, 32) fn d3h_sslot(h: u64, out: u64) -> u64 {
    let b = bufaddr(d3h_kb);
    pf_zero(b, 64);
    v3t_cp32(b, 64, 0, h, 32, 0);
    d3h_put64be(mpt_sl(b, 64, 56, 8), 1);
    st_keccak256(b, 64, out);
    return 0;
}

// The mapping, before anything forks (sb_store_load).
fn d3h_init() -> u64 {
    if d3h_mem == 0 {
        d3h_mem = nd_shm(D3H_M);
    }
    if d3hf_mem == 0 {
        d3hf_mem = nd_shm(D3HF_M);
    }
    d3h_pid = d3_getpid();
    d3h_st = 0;
    d3h_zok = 0;
    d3h_zcan = d3_env_num(bufaddr(d3h_zck), 12, 0, 0);
    d3h_zon = d3_env_num(bufaddr(d3h_zek), 12, 1, 0);
    // the owner's slot entries the eviction drops, recorded (d3h_evdrain)
    v3t_evwatch(bufaddr(d3h_naddr), d3_env_num(bufaddr(d3h_eqk), 11, 0, 0));
    return 0;
}

fn d3h_off(why: u64) -> u64 {
    d3h_st = 2;
    d3h_zok = 0;
    d3h_why = why;
    d3hf_stop();
    d3h_zero();
    d3h_log(0);
    return 0;
}

// --- the other-keys set: 64-bit key prefixes in an open-addressed table of u64 cells
// (cell 0 counts them; a cell holds prefix | 1, 0 empty). A prefix found
// may be another key's (the caller then asks the store); a key put is
// always found.

// Cell i of the set (its count at 0).
fn d3h_zr(i: u64) -> u64 {
    return pf_r64(d3h_z(), D3H_ZB, 8 * (i % D3H_ZCAP));
}

fn d3h_zw(i: u64, v: u64) -> u64 {
    return pf_w64(d3h_z(), D3H_ZB, 8 * (i % D3H_ZCAP), v);
}

// 1 when key prefix k (v2_k8 of a hashed key) is in the set.
fn d3h_zhas(k: u64) -> u64 {
    let i = d3h_zcell(k);
    if i >= D3H_ZCAP || d3h_zr(i) != 0 {
        return 1;
    }
    return 0;
}

// The cell of key prefix k: the one holding it, else the empty one where it
// would go (D3H_ZCAP: none).
fn d3h_zcell(k: u64) -> u64 {
    let c = k | 1;
    let i = c & (D3H_ZCAP - 1);
    let n = 0;
    while n < D3H_ZCAP fuel 8388608 {
        if i == 0 {
            i = 1;
        }
        let v = d3h_zr(i);
        if v == 0 || v == c {
            return i;
        }
        i = (i + 1) & (D3H_ZCAP - 1);
        n = n + 1;
    }
    return D3H_ZCAP;
}

// Key prefix k into the set: 1, or 0 when it holds 3/4 of its cells already.
fn d3h_zput(k: u64) -> u64 {
    let i = d3h_zcell(k);
    if i >= D3H_ZCAP {
        return 0;
    }
    if d3h_zr(i) != 0 {
        return 1;
    }
    let cnt = d3h_zr(0);
    if cnt >= D3H_ZCAP / 4 * 3 {
        return 0;
    }
    d3h_zw(i, k | 1);
    d3h_zw(0, cnt + 1);
    return 1;
}

var d3h_zfull: u64;                 // d3h_scan_rest: 1 when its set filled up

// v2q_scan, and the hashed key of every slot of owner hk that tab does not
// name into the other-keys set (d3h_zput; d3h_zfull 1 when it filled up).
@span(hk, 32, vals, vb) fn d3h_scan_rest(hk: u64, vals: u64, vb: u64) -> u64 {
    if v2_isopen == 0 || v2q_db == 0 {
        return V2_NONE;
    }
    d3h_zfull = 0;
    let found = 0;
    let k1 = v2_k8(hk);
    let pos = v2x_find(V2X_FS, k1, 0);
    if pos == V2X_NONE {
        pos = v2x_next(V2X_FS, V2X_NONE);
    } else if v2x_k1(v2x_at(V2X_FS, pos)) != k1 {
        pos = v2x_next(V2X_FS, pos);
    }
    let it = 0;
    while pos != V2X_NONE && it < 4294967296 fuel 4294967296 {
        it = it + 1;
        let e = v2x_at(V2X_FS, pos);
        if v2x_k1(e) != k1 {
            break;
        }
        let pg = v2_pgb(7);
        if v2_pget(v2x_pid(e), v2x_cs(e), PF_FS, pg) == 0 {
            return V2_NONE;
        }
        if pf_cmp(mpt_sl(pg, 4096, 16, 32), hk) == 1 {
            let d = pf_fs_decode_r(pg, 4096, mpt_sl(v2q_db, 524288, 0, 524288), 524288, 96);
            if d == PF_BAD {
                v2_corrupt(2);
                return V2_NONE;
            }
            let i = 0;
            while i < d && i < 5461 fuel 5461 {
                let r = mpt_sl(v2q_db, 524288, 96 * i, 96);
                let j = v2q_get(d3h_q(), D3H_QB, mpt_sl(r, 96, 0, 32));
                if v2q_set(vals, vb, j, mpt_sl(r, 96, 32, 32)) == 1 {
                    found = wadd(found, 1);
                } else if j == V2_NONE && d3h_zput(v2_k8(mpt_sl(r, 96, 0, 32))) == 0 {
                    d3h_zfull = 1;
                }
                i = i + 1;
            }
        }
        pos = v2x_next(V2X_FS, pos);
    }
    let l = 0;
    while l < v2l_count() && l < 4096 fuel 4096 {
        if v2l_wiped(l, hk) == 1 {
            return V2_NONE;
        }
        let p = v2l_slo(l, hk, 0);
        let it2 = 0;
        while p < v2l_ns(l) && it2 < 268435456 fuel 268435456 {
            it2 = it2 + 1;
            let r2 = v2l_se(l, p);
            if v2_eq32(r2, hk) == 0 {
                break;
            }
            let j2 = v2q_get(d3h_q(), D3H_QB, mpt_sl(r2, V2_SSE, 32, 32));
            if v2q_set(vals, vb, j2, mpt_sl(r2, V2_SSE, 64, 32)) == 1 {
                found = wadd(found, 1);
            } else if j2 == V2_NONE && d3h_zput(v2_k8(mpt_sl(r2, V2_SSE, 32, 32))) == 0 {
                d3h_zfull = 1;
            }
            p = p + 1;
        }
        l = l + 1;
    }
    return found;
}

// d3h_scan, and every owner slot the seen table does not name into the
// other-keys set: the scan's count, or V2_NONE; header word 48 is 1 when
// the set holds them all.
@span(oh, 32, vals, vb) fn d3h_scan2(oh: u64, vals: u64, vb: u64) -> u64 {
    let t = 0;
    while t < SD2R_TRIES fuel SD2R_TRIES {
        sd2r_begin();
        pf_zero(d3h_z(), D3H_ZB);
        let n = d3h_scan_rest(oh, vals, vb);
        if sd2r_retry(t) == 0 {
            if n != V2_NONE && d3h_zfull == 0 {
                pf_w64(d3h_hdr(), 64, 48, 1);
            }
            return n;
        }
        t = t + 1;
    }
    return V2_NONE;
}

// Owner hk's slots the seen table names, from the store, into vals.
@span(oh, 32, vals, vb) fn d3h_scan(oh: u64, vals: u64, vb: u64) -> u64 {
    let t = 0;
    while t < SD2R_TRIES fuel SD2R_TRIES {
        sd2r_begin();
        let n = v2q_scan(oh, d3h_q(), D3H_QB, vals, vb);
        if sd2r_retry(t) == 0 {
            return n;
        }
        t = t + 1;
    }
    return V2_NONE;
}

// The tables read from the store (node/state_disk2_hot.tl's sd2h_build):
// every ring slot by index, then the seen slot of every hash the ring
// holds. 1 held, else 0 (not held: d3h_off).
fn d3h_build() -> u64 {
    if d3h_mem == 0 || v2_isopen == 0 {
        d3h_st = 2;
        return 0;
    }
    let t0 = d3h_now();
    d3h_ev = 0;
    d3h_sv = 0;
    let oh = bufaddr(d3h_ohk);
    st_keccak256(bufaddr(d3h_naddr), 20, oh);
    let raw = bufaddr(d3h_raw);
    let hk = bufaddr(d3h_hk);
    let i = 0;
    while i < D3H_CAP fuel D3H_CAP {
        d3h_rslot(i, raw);
        st_keccak256(raw, 32, hk);
        if v2q_put(d3h_q(), D3H_QB, hk, i) == 0 {
            return d3h_off(2);
        }
        i = i + 1;
    }
    let nr = d3h_scan(oh, d3h_ring(), D3H_RB);
    if nr == V2_NONE {
        return d3h_off(3);
    }
    pf_zero(d3h_q(), D3H_QB);
    d3h_nq = 0;
    d3h_nj = 0;
    d3h_nf = 0;
    i = 0;
    while i < D3H_CAP fuel D3H_CAP {
        let h = d3h_rv(i);
        if v3t_zero(h) == 0 {
            d3h_sslot(h, raw);
            st_keccak256(raw, 32, hk);
            if v2q_get(d3h_q(), D3H_QB, hk) == V2_NONE {
                if d3h_nq >= D3H_QMAX || d3h_nj >= D3H_CAP || v2q_put(d3h_q(), D3H_QB, hk, d3h_nj) == 0 {
                    return d3h_off(4);
                }
                d3h_nj = wadd(d3h_nj, 1);
                d3h_nq = wadd(d3h_nq, 1);
            }
        }
        i = i + 1;
    }
    let ns = d3h_scan2(oh, d3h_svals(), D3H_SB);
    if ns == V2_NONE {
        return d3h_off(5);
    }
    d3h_exp = d3h_p0;
    d3h_st = 1;
    d3h_ms = wadd(d3h_ms, wsub(d3h_now(), t0));
    pf_w64(d3h_hdr(), 64, 32, nr);
    pf_w64(d3h_hdr(), 64, 40, d3h_ms);
    return 1;
}

// The ring pointer (slot 3) as the store holds it, or D3H_CAP.
fn d3h_ptr_store() -> u64 {
    let w = bufaddr(d3h_w);
    v3t_z32(w, 32, 0);
    d3h_put64be(mpt_sl(w, 32, 24, 8), 3);
    let v = bufaddr(d3h_old);
    v3t_z32(v, 32, 0);
    sd2r_slot(bufaddr(d3h_naddr), w, v);
    let p = d3h_be64(v);
    if p >= D3H_CAP {
        return D3H_CAP;
    }
    return p;
}

// In the builder: the tables read over the reserved slot, its status in
// the header (1 held, 2 not), then exit.
fn d3h_child(slot: u64, ppid: u64) -> u64 {
    // it dies with the node (store/v2_wal_file.tl v2wd_pdeath)
    v2wd_pdeath(ppid);
    d3h_nice();
    v2e_finonly = 1;
    sd2r_start(slot);
    let h = d3h_hdr();
    if d3h_build() == 1 {
        pf_w64(h, 64, 8, d3h_nq);
        pf_w64(h, 64, 16, d3h_nj);
        pf_w64(h, 64, 24, d3h_nf);
        pf_w64(h, 64, 0, 1);
        // its reader slot is the node's again from here (d3h_adopt
        // releases it): the feeder reads no store
        d3hf_feed();
    } else {
        pf_w64(h, 64, 0, 2);
    }
    d3h_exit(0);
    return 0;
}

fn d3h_start() -> u64 {
    let p = d3h_ptr_store();
    let slot = v2e_reserve();
    if p >= D3H_CAP || slot == 0 {
        if slot != 0 {
            v2e_release(slot);
        }
        return d3h_off(8);
    }
    d3h_p0 = p;
    d3h_zero();
    flush();
    let me = d3_getpid();
    let pid = nd_fork();
    if pid == 0 {
        d3h_child(slot, me);
        d3h_exit(0);
    }
    if pid >= 9223372036854775808 {
        v2e_release(slot);
        return d3h_off(9);
    }
    d3h_cpid = pid;
    d3h_slot = slot;
    d3h_pid = d3_getpid();
    d3h_st = 3;
    return 0;
}

fn d3h_adopt() -> u64 {
    let h = d3h_hdr();
    v2e_release(d3h_slot);
    d3h_slot = 0;
    if pf_r64(h, 64, 0) != 1 {
        return d3h_off(10);
    }
    d3h_nq = pf_r64(h, 64, 8);
    d3h_nj = pf_r64(h, 64, 16);
    d3h_nf = pf_r64(h, 64, 24);
    d3h_ms = pf_r64(h, 64, 40);
    d3h_exp = d3h_p0;
    d3h_ev = 0;
    d3h_sv = 0;
    d3h_st = 1;
    d3h_zadopt();
    d3h_log(pf_r64(h, 64, 32));
    return 1;
}

// The other-keys set taken with the tables: complete when the build filled
// it and no key evicted while it read was lost.
fn d3h_zadopt() -> u64 {
    d3h_zok = 0;
    if pf_r64(d3h_hdr(), 64, 48) == 1 && d3h_pover == 0 {
        d3h_zok = 1;
    }
    let i = 0;
    while i < d3h_npend && i < D3H_PN fuel D3H_PN {
        if d3h_zput(d3h_pend[i]) == 0 {
            d3h_zok = 0;
        }
        i = i + 1;
    }
    d3h_npend = 0;
    d3h_pover = 0;
    return 0;
}

// v3t_evict (node/state_disk3.tl d3_evict_idle), its record of the owner's
// evicted slot entries drained whenever it fills (a full record stops the
// slots' round, so none is lost): the entries evicted.
fn d3h_evict(abud: u64, sbud: u64) -> u64 {
    let n = v3t_evict(abud, sbud);
    let k = 0;
    while v3t_evq_full() == 1 && k < 65536 fuel 65536 {
        d3h_evdrain();
        d3h_evx = wadd(d3h_evx, 1);
        n = wadd(n, v3t_evict(abud, sbud));
        k = k + 1;
    }
    return n;
}

// After an eviction: the owner's slot entries it dropped with a nonzero
// committed value (store/v3_rt.tl v3t_evrec, by their cached hashed keys:
// no keccak here), each one the seen table does not name into the
// other-keys set (kept for the adoption while a builder reads; a lost
// record makes the set incomplete).
fn d3h_evdrain() -> u64 {
    let n = v3t_evq_n();
    if v3t_evq_over() == 1 {
        d3h_zok = 0;
        d3h_pover = 1;
    }
    if d3h_mem == 0 || d3h_pid != d3_getpid() || (d3h_st != 1 && d3h_st != 3) {
        return v3t_evq_clear();
    }
    let i = 0;
    while i < n && i < V3T_EVQN fuel V3T_EVQN {
        let r = v3t_evq_rec(i);
        let hk = mpt_sl(r, 64, 0, 32);
        if v3t_zero(mpt_sl(r, 64, 32, 32)) == 0 {
            if d3h_st == 3 {
                let k = v2_k8(hk);
                if d3h_npend < D3H_PN {
                    d3h_pend[d3h_npend] = k;
                    d3h_npend = d3h_npend + 1;
                } else {
                    d3h_pover = 1;
                }
            } else if v2q_get(d3h_q(), D3H_QB, hk) == V2_NONE {
                if d3h_zput(v2_k8(hk)) == 0 {
                    d3h_zok = 0;
                }
            }
        }
        i = i + 1;
    }
    return v3t_evq_clear();
}

// The builder's tables adopted once it is done (wait 1: wait for it). Its
// status word is written after the tables; a builder that built them stays
// on as the feeder (d3hf_feed), so done is the word, not its exit; one
// that died without a status leaves the tables off (d3h_adopt).
fn d3h_poll(wait: u64) -> u64 {
    if d3h_st != 3 {
        return 0;
    }
    let s = pf_r64(d3h_hdr(), 64, 0);
    if s == 0 && wait == 0 {
        d3h_polls = wadd(d3h_polls, 1);
        if (d3h_polls & 4095) != 0 || d3h_wait(d3h_cpid, 1) != d3h_cpid {
            return 0;
        }
        return d3h_adopt();
    }
    let n = 0;
    while s == 0 && n < 600000 fuel 600000 {
        if d3h_wait(d3h_cpid, 1) == d3h_cpid {
            return d3h_adopt();
        }
        v2wd_nap(1000);
        s = pf_r64(d3h_hdr(), 64, 0);
        n = n + 1;
    }
    return d3h_adopt();
}

// At open: the builder forked when the store holds the owner's slots.
fn d3h_open() -> u64 {
    if d3h_mem == 0 || d3h_st == 3 {
        d3h_st = 2;
        return 0;
    }
    let oh = bufaddr(d3h_ohk);
    st_keccak256(bufaddr(d3h_naddr), 20, oh);
    let k1 = v2_k8(oh);
    let pos = v2x_find(V2X_FS, k1, 0);
    if pos == V2X_NONE {
        pos = v2x_next(V2X_FS, V2X_NONE);
    } else if v2x_k1(v2x_at(V2X_FS, pos)) != k1 {
        pos = v2x_next(V2X_FS, pos);
    }
    if pos == V2X_NONE || v2x_k1(v2x_at(V2X_FS, pos)) != k1 {
        return d3h_off(6);
    }
    return d3h_start();
}

// 1 when addr20 is the Nonce precompile's.
@total @span(addr20, 20) fn d3h_is_owner(addr20: u64) -> u64 {
    if load64(addr20) != 0x45434e4f4e || load64(addr20 + 8) != 0 || pf_r32(addr20, 20, 16) != 0 {
        return 0;
    }
    return 1;
}

// The ring index of raw slot raw, when it is ring[the predicted pointer]
// or ring[the pointer as the position sees it]; else D3H_CAP. A pointer
// the feeder's window covers (d3hf_covers: ring[p] was made resident
// between blocks) answers D3H_CAP at once: this miss is not ring[p], and
// no keccak is spent finding that out.
@span(raw, 32) fn d3h_ring_at(raw: u64) -> u64 {
    let er = bufaddr(d3h_eraw);
    if d3h_ev == 1 && v3t_eq32(raw, 32, 0, er, 32, 0) == 1 {
        return d3h_exp;
    }
    let w = bufaddr(d3h_w);
    v3t_z32(w, 32, 0);
    d3h_put64be(mpt_sl(w, 32, 24, 8), 3);
    let ep = v3t_sfind(bufaddr(d3h_naddr), w);
    let p = D3H_CAP;
    if ep != 0 {
        let v = bufaddr(d3h_v);
        v3t_sget(ep, v);
        p = d3h_be64(v);
        if p >= D3H_CAP {
            p = D3H_CAP;
        }
    }
    if p < D3H_CAP && d3hf_covers(p) == 1 {
        return D3H_CAP;
    }
    if d3h_ev == 0 {
        d3h_rslot(d3h_exp, er);
        d3h_ev = 1;
        if v3t_eq32(raw, 32, 0, er, 32, 0) == 1 {
            return d3h_exp;
        }
    }
    if p >= D3H_CAP || p == d3h_exp {
        return D3H_CAP;
    }
    d3h_exp = p;
    d3h_rslot(p, er);
    if v3t_eq32(raw, 32, 0, er, 32, 0) == 1 {
        return p;
    }
    return D3H_CAP;
}

// A record-table miss of (addr20, slot32): 1 with its finalized value in
// out32 when the tables answer it, else 0 (the store's).
@span(addr20, 20, slot32, 32, out32, 32) fn d3h_answer(addr20: u64, slot32: u64, out32: u64) -> u64 {
    let r = d3h_answer1(addr20, slot32, out32);
    if r != 0 && d3h_check == 1 {
        let v = bufaddr(d3h_cmp);
        v3t_z32(v, 32, 0);
        d3_v2_slot(addr20, slot32, v);
        if v3t_eq32(v, 32, 0, out32, 32, 0) == 0 {
            d3h_puts(bufaddr(d3h_m7), 48);
            put_num(r);
            put(32);
            put_num(d3h_be64(out32));
            put(32);
            put_num(d3h_be64(v));
            put(10);
            flush();
            exit(75);
        }
    }
    if r == 0 {
        return 0;
    }
    return 1;
}

// d3h_answer's: 0 not answered, else the path (1 seen, 2 absent seen, 3 ring).
@span(addr20, 20, slot32, 32, out32, 32) fn d3h_answer1(addr20: u64, slot32: u64, out32: u64) -> u64 {
    d3h_hkv = 0;
    if d3h_st == 3 && d3_getpid() == d3h_pid {
        d3h_poll(0);
    }
    if d3h_st != 1 || d3h_is_owner(addr20) == 0 || st_fork_rd == 3 || d3_getpid() != d3h_pid {
        return 0;
    }
    let hk = bufaddr(d3h_hk);
    st_keccak256(slot32, 32, hk);
    // the fill caches it, whoever answers (d3h_hk_of)
    v3t_cp32(bufaddr(d3h_raw2), 32, 0, slot32, 32, 0);
    d3h_hkv = 1;
    let j = v2q_get(d3h_q(), D3H_QB, hk);
    if j != V2_NONE && j < D3H_CAP {
        v3t_cp32(out32, 32, 0, d3h_svv(j), 32, 0);
        d3h_hs = wadd(d3h_hs, 1);
        return 1;
    }
    if d3h_sv == 1 && v3t_eq32(slot32, 32, 0, bufaddr(d3h_sraw), 32, 0) == 1 {
        v3t_z32(out32, 32, 0);
        d3h_ha = wadd(d3h_ha, 1);
        return 2;
    }
    let i = d3h_ring_at(slot32);
    if i >= D3H_CAP {
        // an absent key: no store read (d3h_zok's rule)
        if d3h_zok == 1 && d3h_zon != 0 && (d3h_zcan == 1 || d3h_zhas(v2_k8(hk)) == 0) {
            v3t_z32(out32, 32, 0);
            d3h_hz = wadd(d3h_hz, 1);
            return 4;
        }
        d3h_fall = wadd(d3h_fall, 1);
        return 0;
    }
    let h = d3h_rv(i);
    v3t_cp32(out32, 32, 0, h, 32, 0);
    d3h_sv = 0;
    if v3t_zero(h) == 0 {
        d3h_sslot(h, bufaddr(d3h_sraw));
        d3h_sv = 1;
    }
    d3h_exp = i + 1;
    if d3h_exp >= D3H_CAP {
        d3h_exp = 0;
    }
    d3h_ev = 0;
    d3h_hr = wadd(d3h_hr, 1);
    return 3;
}

// seen[hs] := v in the tables: 1, or 0 when the set no longer fits.
@span(hs, 32, v, 32) fn d3h_seen_set(hs: u64, v: u64) -> u64 {
    let j = v2q_get(d3h_q(), D3H_QB, hs);
    if v3t_zero(v) == 1 {
        if j != V2_NONE && j < D3H_CAP {
            v2q_del(d3h_q(), D3H_QB, hs);
            v3t_z32(d3h_svv(j), 32, 0);
            if d3h_nf < D3H_CAP {
                pf_w64(d3h_free(), D3H_FB, 8 * d3h_nf, j);
                d3h_nf = wadd(d3h_nf, 1);
            }
            if d3h_nq > 0 {
                d3h_nq = d3h_nq - 1;
            }
        }
        return 1;
    }
    if j == V2_NONE {
        if d3h_nq >= D3H_QMAX {
            return 0;
        }
        if d3h_nf > 0 && d3h_nf <= D3H_CAP {
            d3h_nf = d3h_nf - 1;
            j = pf_r64(d3h_free(), D3H_FB, 8 * d3h_nf);
        } else if d3h_nj < D3H_CAP {
            j = d3h_nj;
            d3h_nj = wadd(d3h_nj, 1);
        } else {
            return 0;
        }
        if j >= D3H_CAP || v2q_put(d3h_q(), D3H_QB, hs, j) == 0 {
            return 0;
        }
        d3h_nq = wadd(d3h_nq, 1);
    }
    v3t_cp32(d3h_svv(j), 32, 0, v, 32, 0);
    return 1;
}

// seen[h]'s committed value, when the record table holds its entry, into
// the tables (an entry it does not hold was not written since the last
// sync: the tables have it). 1, or 0 when the set no longer fits.
@span(h, 32) fn d3h_sync_seen(h: u64) -> u64 {
    if v3t_zero(h) == 1 {
        return 1;
    }
    let raw = bufaddr(d3h_raw);
    d3h_sslot(h, raw);
    let e = v3t_sfind(bufaddr(d3h_naddr), raw);
    if e == 0 {
        return 1;
    }
    let v = bufaddr(d3h_v);
    v3t_scommitted(e, v);
    return d3h_seen_set(v3t_shs(e), v);
}

// ring[i] from its entry's committed value, and the seen slots of the hash
// it held and the one it holds.
fn d3h_sync_one(i: u64) -> u64 {
    let raw = bufaddr(d3h_raw);
    d3h_rslot(i, raw);
    let e = v3t_sfind(bufaddr(d3h_naddr), raw);
    if e == 0 {
        return 1;
    }
    let old = bufaddr(d3h_old);
    v3t_cp32(old, 32, 0, d3h_rv(i), 32, 0);
    v3t_scommitted(e, d3h_rv(i));
    if d3h_sync_seen(old) == 0 {
        return 0;
    }
    v3t_cp32(old, 32, 0, d3h_rv(i), 32, 0);
    return d3h_sync_seen(old);
}

// Before an eviction (between blocks, node/state_disk3.tl d3_idle): what
// commits wrote to the ring and the seen set since the last build or sync,
// into the tables.
fn d3h_sync() -> u64 {
    if d3h_st == 3 && d3h_pid == d3_getpid() {
        // the builder's tables are needed now: wait for it
        d3h_poll(1);
    }
    if d3h_st != 1 || d3h_pid != d3_getpid() {
        return 0;
    }
    d3h_ev = 0;
    d3h_sv = 0;
    let a = v3t_afind(bufaddr(d3h_naddr));
    if a == 0 {
        return 0;
    }
    let w = bufaddr(d3h_w);
    v3t_z32(w, 32, 0);
    d3h_put64be(mpt_sl(w, 32, 24, 8), 3);
    let ep = v3t_sfind(bufaddr(d3h_naddr), w);
    if ep == 0 {
        return 0;
    }
    let v = bufaddr(d3h_v);
    v3t_scommitted(ep, v);
    let p1 = d3h_be64(v);
    if p1 >= D3H_CAP {
        return d3h_off(11);
    }
    if v3t_anslots(a) >= D3H_CAP {
        // the ring may have come round since: read it all again after the
        // eviction
        d3h_st = 0;
        return 0;
    }
    let t0 = d3h_now();
    let i = d3h_p0;
    let n = 0;
    while i != p1 && n < D3H_CAP fuel D3H_CAP {
        if d3h_sync_one(i) == 0 {
            return d3h_off(7);
        }
        if i >= D3H_CAP - 1 {
            i = 0;
        } else {
            i = i + 1;
        }
        n = n + 1;
    }
    d3h_p0 = p1;
    d3h_exp = p1;
    d3h_syncs = wadd(d3h_syncs, 1);
    d3h_ms = wadd(d3h_ms, wsub(d3h_now(), t0));
    if d3_mib < 64 {
        // tests' tiny budgets: a line at every sync
        d3h_log(n);
    }
    return 0;
}

// After an eviction: a ring that may have come round is read again, here,
// over the finalized store (the kept layers popped first).
fn d3h_after_evict() -> u64 {
    d3h_evdrain();
    if d3h_st == 0 && d3h_mem != 0 && d3h_pid == d3_getpid() {
        d3_kpop_to(0);
        let p = d3h_ptr_store();
        if p >= D3H_CAP {
            return d3h_off(1);
        }
        d3h_p0 = p;
        d3h_zero();
        d3h_npend = 0;
        d3h_pover = 0;
        if d3h_build() == 1 {
            d3h_zadopt();
        }
        d3h_log(0);
    }
    return 0;
}

// A commit of overlay slot x (node/state_disk3.tl d3_commit1, before
// v3t_commit1): a destroy of the precompile in it would empty the store's
// slots of it under the tables, so they are dropped (no chain destroys a
// precompile; a workload may).
fn d3h_commit(x: u64) -> u64 {
    if d3h_st == 0 || d3h_st == 2 || v3t_ov_wipes(x) == 0 || d3h_pid != d3_getpid() {
        return 0;
    }
    let a = v3t_afind(bufaddr(d3h_naddr));
    if a != 0 && v3t_awipe_in(a, x) != 0 {
        if d3h_st == 3 {
            d3h_poll(1);
        }
        return d3h_off(12);
    }
    return 0;
}

// d3h_answer's hashed key of slot32, for the fill to cache (v3t_sfill_h):
// 1 when it computed one for this slot.
@span(slot32, 32) fn d3h_hk_of(slot32: u64) -> u64 {
    if d3h_hkv == 0 || v3t_eq32(slot32, 32, 0, bufaddr(d3h_raw2), 32, 0) == 0 {
        return 0;
    }
    return 1;
}

@span(return, 32) fn d3h_hkbuf() -> u64 {
    return mpt_sl(bufaddr(d3h_hk), 32, 0, 32);
}

// --- the feeder: ring and seen entries resident ahead of the pointer ---------
//
// Every expiring-nonce transaction reads ring[ptr] and seen[ring[ptr]]:
// slots the record table dropped since the ring last came round, so two
// misses each answered here (a keccak of the slot to find it, a v2q probe,
// the fill) on the validator's thread. Instead the builder, once its
// tables are adopted, stays on as the FEEDER: between blocks the node asks
// it (one request at a time, through a mapping of its own) for the next
// window of ring indices from the pointer, and it writes, per index i, the
// tuple (i + 1, ring[i]'s raw slot and its keccak, the hash h the table
// held, seen[h]'s raw slot and its keccak): pure functions of i and of the
// h it stores beside them. At the next block's end (d3_idle, after any
// eviction) the node inserts from that buffer, for every index from the
// pointer on, ring[i]'s entry with the table's value and seen[h]'s entry
// with the seen table's value when h is still what the table holds (each
// only when the record table has no entry: then the table's value is the
// finalized one, as for d3h_answer's misses), their hashed keys cached. The
// node writes the request words, the feeder the tuples and the done word,
// and the node reads a buffer only once the feeder said it is done and
// before it asks again (the next request takes the other buffer): one
// writer per word. The feeder's reads of the table may race the node's
// syncs; its h is stored with the hashes it computed from it and compared
// with the table's at insertion, so a torn or old read only skips a seen
// entry. TL_D3H_CHECK=1 recomputes every hash and reads every value from
// the store too (75 on a difference). TL_D3H_FEED=0: no feeder; 9: the
// canary, every 7th ring index's hashed key off by a bit.
const D3HF_N = 65536;               // ring indices one request covers at most
const D3HF_TE = 192;                // 0 i + 1 | 32 ring raw | 64 its keccak | 96 h | 128 seen raw | 160 its keccak
const D3HF_BB = 12582912;           // a buffer: D3HF_N * D3HF_TE
const D3HF_M = 25169920;            // a 4096-byte header and two buffers
// header: 0 request number (node) | 8 its first ring index | 16 its count |
// 24 stop (node) | 64 the last request done (feeder)

var d3hf_mem: u64;
var d3hf_on: u64;                   // the node uses the feeder unless 0 (TL_D3H_FEED, default 1; 9 the canary)
var d3hf_seq: u64;                  // the node's last request
var d3hf_p: u64;                    // its first index and count
var d3hf_n: u64;
var d3hf_prev: u64;                 // the pointer at the last request
var d3hf_cs: u64;                   // the window inserted: from cs, cn indices
var d3hf_cn: u64;
var d3hf_nr: u64;                   // entries inserted: ring, seen
var d3hf_ns: u64;
var d3hf_nx: u64;                   // tuples refused (index or hash changed)
var d3hf_nb: u64;                   // buffers adopted
var d3hf_t1: [u8; 32];
var d3hf_t2: [u8; 32];
var d3hf_m: [u8; 48] = "state_disk3: nonce feeder differs at";

@trusted("d3hf_mem is 0 (halts) or the D3HF_M-byte mapping nd_shm made (d3h_init): returned with that span") @span(return, D3HF_M) fn d3hf_tab() -> u64 {
    if d3hf_mem == 0 {
        exit(75);
    }
    return d3hf_mem;
}

@span(return, 128) fn d3hf_hdr() -> u64 {
    return mpt_sl(d3hf_tab(), D3HF_M, 0, 128);
}

@span(return, D3HF_TE) fn d3hf_t(b: u64, j: u64) -> u64 {
    if b > 1 || j >= D3HF_N {
        exit(75);
    }
    return mpt_sl(d3hf_tab(), D3HF_M, 4096 + b * D3HF_BB + j * D3HF_TE, D3HF_TE);
}

// The feeder told to exit (d3h_off).
fn d3hf_stop() -> u64 {
    if d3hf_mem != 0 && d3hf_on != 0 {
        pf_w64(d3hf_hdr(), 128, 24, 1);
    }
    d3hf_cn = 0;
    return 0;
}

// 1 when ring index p is in the window the last adoption made resident.
@total fn d3hf_covers(p: u64) -> u64 {
    if d3hf_cn == 0 || p >= D3H_CAP || d3hf_cs >= D3H_CAP {
        return 0;
    }
    let k = wsub(wadd(p, D3H_CAP), d3hf_cs);
    if k >= D3H_CAP {
        k = wsub(k, D3H_CAP);
    }
    if k < d3hf_cn {
        return 1;
    }
    return 0;
}

// In the feeder: request b's n tuples from ring index p on.
fn d3hf_fill(b: u64, p: u64, n: u64) -> u64 {
    let i = p;
    let j = 0;
    while j < n && j < D3HF_N && i < D3H_CAP fuel D3HF_N {
        let t = d3hf_t(b, j);
        let rr = mpt_sl(t, D3HF_TE, 32, 32);
        d3h_rslot(i, rr);
        st_keccak256(rr, 32, mpt_sl(t, D3HF_TE, 64, 32));
        if d3hf_on == 9 && (i % 7) == 3 {
            // the canary (TL_D3H_FEED=9): a hashed key off by a bit
            pf_w8(t, D3HF_TE, 64, pf_r8(t, D3HF_TE, 64) ^ 1);
        }
        let h = mpt_sl(t, D3HF_TE, 96, 32);
        v3t_cp32(h, 32, 0, d3h_rv(i), 32, 0);
        if v3t_zero(h) == 1 {
            v3t_z32(t, D3HF_TE, 128);
            v3t_z32(t, D3HF_TE, 160);
        } else {
            let sr = mpt_sl(t, D3HF_TE, 128, 32);
            d3h_sslot(h, sr);
            st_keccak256(sr, 32, mpt_sl(t, D3HF_TE, 160, 32));
        }
        pf_w64(t, D3HF_TE, 0, i + 1);
        i = i + 1;
        if i >= D3H_CAP {
            i = 0;
        }
        j = j + 1;
    }
    return 0;
}

// The feeder's loop (the builder's process, once its tables were adopted):
// each new request filled, then its number published; it exits when told
// to, and dies with the node (v2wd_pdeath).
fn d3hf_feed() -> u64 {
    if d3hf_mem == 0 {
        return 0;
    }
    let h = d3hf_hdr();
    let done = pf_r64(h, 128, 64);
    let it = 0;
    while it < 4611686018427387904 fuel 4611686018427387904 {
        if pf_r64(h, 128, 24) != 0 {
            return 0;
        }
        let s = pf_r64(h, 128, 0);
        if s != 0 && s != done {
            d3hf_fill(s & 1, pf_r64(h, 128, 8), pf_r64(h, 128, 16));
            done = s;
            pf_w64(h, 128, 64, s);
        } else {
            v2wd_nap(1000);
        }
        it = it + 1;
    }
    return 0;
}

fn d3hf_poll() -> u64 {
    if d3h_st == 3 && d3h_pid == d3_getpid() {
        d3h_poll(0);
    }
    return 0;
}

// The pointer as the position sees it (D3H_CAP: not resident).
fn d3hf_ptr() -> u64 {
    let w = bufaddr(d3h_w);
    v3t_z32(w, 32, 0);
    d3h_put64be(mpt_sl(w, 32, 24, 8), 3);
    let ep = v3t_sfind(bufaddr(d3h_naddr), w);
    if ep == 0 {
        return D3H_CAP;
    }
    let v = bufaddr(d3h_v);
    v3t_sget(ep, v);
    let p = d3h_be64(v);
    if p >= D3H_CAP {
        return D3H_CAP;
    }
    return p;
}

// Check mode: the tuple's hash of raw (at off) recomputed, and the value
// val the store's.
@span(t, D3HF_TE, val, 32) fn d3hf_check(t: u64, off: u64, val: u64) -> u64 {
    if d3h_check != 1 || off > 160 {
        return 0;
    }
    let x = bufaddr(d3hf_t1);
    st_keccak256(mpt_sl(t, D3HF_TE, off, 32), 32, x);
    let y = bufaddr(d3hf_t2);
    v3t_z32(y, 32, 0);
    v2_slot(bufaddr(d3h_naddr), mpt_sl(t, D3HF_TE, off, 32), y);
    if v3t_eq32(x, 32, 0, t, D3HF_TE, off + 32) == 0 || v3t_eq32(y, 32, 0, val, 32, 0) == 0 {
        d3h_puts(bufaddr(d3hf_m), 48);
        put(32);
        put_num(off);
        put(10);
        flush();
        exit(75);
    }
    return 0;
}

// Buffer b (request d3hf_p, d3hf_n): every index from the pointer p on
// made resident; the window covered from p is what was (d3hf_covers).
fn d3hf_adopt(b: u64, p: u64) -> u64 {
    let own = bufaddr(d3h_naddr);
    let a = d3_acct(own);
    if d3_scold(a) != 1 {
        return 0;
    }
    let k = wsub(wadd(p, D3H_CAP), d3hf_p);
    if k >= D3H_CAP {
        k = wsub(k, D3H_CAP);
    }
    if k >= d3hf_n || wadd(v3t_stat(1), wadd(wmul(d3hf_n, 2), 4096)) >= v3t_smax() {
        return 0;
    }
    d3hf_nb = wadd(d3hf_nb, 1);
    if d3_mib < 64 && (d3hf_nb & 63) == 1 {
        // tests' small budgets: a line now and then (the last one counts)
        d3h_log(0);
    }
    let ok = 1;
    d3hf_cs = p;
    d3hf_cn = 0;
    let j = k;
    let i = p;
    while j < d3hf_n && j < D3HF_N fuel D3HF_N {
        let t = d3hf_t(b, j);
        if pf_r64(t, D3HF_TE, 0) != i + 1 {
            d3hf_nx = wadd(d3hf_nx, 1);
            ok = 0;
        } else {
            let rr = mpt_sl(t, D3HF_TE, 32, 32);
            if v3t_sfind(own, rr) == 0 {
                d3hf_check(t, 32, d3h_rv(i));
                v3t_sfill_h(a, own, rr, d3h_rv(i), mpt_sl(t, D3HF_TE, 64, 32));
                d3hf_nr = wadd(d3hf_nr, 1);
            }
            let h = d3h_rv(i);
            if v3t_zero(h) == 0 {
                if v3t_eq32(h, 32, 0, t, D3HF_TE, 96) == 0 {
                    d3hf_nx = wadd(d3hf_nx, 1);
                } else {
                    let sr = mpt_sl(t, D3HF_TE, 128, 32);
                    if v3t_sfind(own, sr) == 0 {
                        let q = v2q_get(d3h_q(), D3H_QB, mpt_sl(t, D3HF_TE, 160, 32));
                        if q != V2_NONE && q < D3H_CAP {
                            d3hf_check(t, 128, d3h_svv(q));
                            v3t_sfill_h(a, own, sr, d3h_svv(q), mpt_sl(t, D3HF_TE, 160, 32));
                            d3hf_ns = wadd(d3hf_ns, 1);
                        }
                    }
                }
            }
            if ok == 1 {
                d3hf_cn = wadd(d3hf_cn, 1);
            }
        }
        i = i + 1;
        if i >= D3H_CAP {
            i = 0;
        }
        j = j + 1;
    }
    return 0;
}

// Between blocks (node/state_disk3.tl d3_idle, after any eviction), in the
// owner: the done buffer's entries inserted, and the next window asked
// for: from the pointer, three times the last block's advance and 1,024
// more (at most D3HF_N).
fn d3hf_step() -> u64 {
    d3hf_cn = 0;
    // a builder that finished while no miss polled it, adopted here (a
    // table that holds the owner's slots never asks d3h_answer again)
    d3hf_poll();
    if d3hf_on == 0 || d3hf_mem == 0 || d3h_st != 1 || d3h_pid != d3_getpid() || st_fork_rd == 3 {
        return 0;
    }
    let p = d3hf_ptr();
    if p >= D3H_CAP {
        return 0;
    }
    let h = d3hf_hdr();
    let done = pf_r64(h, 128, 64);
    if d3hf_seq != 0 && done != d3hf_seq {
        // the feeder is still on the last request
        return 0;
    }
    if d3hf_seq != 0 {
        d3hf_adopt(d3hf_seq & 1, p);
    }
    let adv = wsub(wadd(p, D3H_CAP), d3hf_prev);
    if adv >= D3H_CAP {
        adv = wsub(adv, D3H_CAP);
    }
    if d3hf_seq == 0 {
        adv = 0;
    }
    let n = wadd(wmul(adv, 3), 1024);
    if n > D3HF_N {
        n = D3HF_N;
    }
    d3hf_prev = p;
    d3hf_p = p;
    d3hf_n = n;
    d3hf_seq = wadd(d3hf_seq, 1);
    pf_w64(h, 128, 8, p);
    pf_w64(h, 128, 16, n);
    pf_w64(h, 128, 0, d3hf_seq);
    return 0;
}

// Counters: 0 the state (0 not built, 1 held, 2 not held, 3 building),
// 1 ring answers, 2 seen answers, 3 absent-seen answers, 4 misses sent to
// the store, 5 syncs, 6 and 7 ring and seen entries the feeder's windows
// made resident.
@total fn d3h_stat(i: u64) -> u64 {
    if i == 0 {
        return d3h_st;
    }
    if i == 1 {
        return d3h_hr;
    }
    if i == 2 {
        return d3h_hs;
    }
    if i == 3 {
        return d3h_ha;
    }
    if i == 4 {
        return d3h_fall;
    }
    if i == 6 {
        return d3hf_nr;
    }
    if i == 7 {
        return d3hf_ns;
    }
    return d3h_syncs;
}

var d3h_m0: [u8; 48] = "state_disk3: nonce ring ";
var d3h_m1: [u8; 16] = " seen ";
var d3h_m2: [u8; 16] = " ms ";
var d3h_m3: [u8; 16] = " syncs ";
var d3h_m4: [u8; 32] = " answers ring/seen/absent ";
var d3h_m5: [u8; 16] = " to store ";
var d3h_m6: [u8; 16] = " off ";
var d3h_m8: [u8; 32] = " fed ring/seen/refused/bufs ";
var d3h_m9: [u8; 16] = " zset/ok/evq ";

@total @span(p, n) fn d3h_puts(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n && i < 64 fuel 64 {
        let c = load8(p + i);
        if c == 0 {
            return 0;
        }
        put(c);
        i = i + 1;
    }
    return 0;
}

// "state_disk3: nonce ring <n> seen <s> ms <ms> syncs <k> answers
// ring/seen/absent <r> <s> <a> to store <f> fed ring/seen/refused/bufs
// <r> <s> <x> <b>[ off <why>]"
fn d3h_log(n: u64) -> u64 {
    d3h_puts(bufaddr(d3h_m0), 48);
    put_num(n);
    d3h_puts(bufaddr(d3h_m1), 16);
    put_num(d3h_nq);
    d3h_puts(bufaddr(d3h_m2), 16);
    put_num(d3h_ms);
    d3h_puts(bufaddr(d3h_m3), 16);
    put_num(d3h_syncs);
    d3h_puts(bufaddr(d3h_m4), 32);
    put_num(d3h_hr);
    put(32);
    put_num(d3h_hs);
    put(32);
    put_num(d3h_ha);
    put(32);
    put_num(d3h_hz);
    d3h_puts(bufaddr(d3h_m5), 16);
    put_num(d3h_fall);
    d3h_puts(bufaddr(d3h_m8), 32);
    put_num(d3hf_nr);
    put(32);
    put_num(d3hf_ns);
    put(32);
    put_num(d3hf_nx);
    put(32);
    put_num(d3hf_nb);
    // the other-keys set: keys held, complete (d3h_zok), evictions
    // resumed after a full record
    d3h_puts(bufaddr(d3h_m9), 16);
    if d3h_mem != 0 {
        put_num(d3h_zr(0));
    } else {
        put_num(0);
    }
    put(32);
    put_num(d3h_zok);
    put(32);
    put_num(d3h_evx);
    if d3h_st == 2 {
        d3h_puts(bufaddr(d3h_m6), 16);
        put_num(d3h_why);
    }
    put(10);
    flush();
    return 0;
}
