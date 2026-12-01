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
// anything else (2D nonces, a new hash's seen slot) goes to the store.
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
// Prefetch (node/state_disk3_pf.tl, d3pf): while the tables are held
// (v3k_nres 1) it derives no ring or seen keys, so those misses come here.
//
// Exits: 75 a table accessor outside the mapping.

const D3H_CAP = 3000000;            // ring capacity (T11; 300,000 before, within it)
const D3H_QB = 201326592;           // seen table: 4,194,304 cells of V2Q_E (48)
const D3H_RB = 96000000;            // ring values: D3H_CAP * 32
const D3H_SB = 96000000;            // seen values: D3H_CAP entries * 32
const D3H_FB = 24000000;            // free seen entries: D3H_CAP * 8
const D3H_B = 417326592;            // all four
const D3H_M = 417330688;            // and a 4096-byte header (the builder's words)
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
var d3h_check: u64;                 // 1 (tests, TL_D3H_CHECK=1): every answer read from the store too; a difference halts (75)
var d3h_cmp: [u8; 32];
var d3h_m7: [u8; 48] = "state_disk3: nonce answer differs, path ";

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
    d3h_pid = d3_getpid();
    d3h_st = 0;
    return 0;
}

fn d3h_off(why: u64) -> u64 {
    d3h_st = 2;
    v3k_nres = 0;
    d3h_why = why;
    d3h_zero();
    d3h_log(0);
    return 0;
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
    let ns = d3h_scan(oh, d3h_svals(), D3H_SB);
    if ns == V2_NONE {
        return d3h_off(5);
    }
    d3h_exp = d3h_p0;
    d3h_st = 1;
    v3k_nres = 1;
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
    v3k_nres = 1;
    d3h_log(pf_r64(h, 64, 32));
    return 1;
}

// The builder's tables adopted once it is done (wait 1: wait for it).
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
    d3h_wait(d3h_cpid, 0);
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
// or ring[the pointer as the position sees it]; else D3H_CAP.
@span(raw, 32) fn d3h_ring_at(raw: u64) -> u64 {
    let er = bufaddr(d3h_eraw);
    if d3h_ev == 0 {
        d3h_rslot(d3h_exp, er);
        d3h_ev = 1;
    }
    if v3t_eq32(raw, 32, 0, er, 32, 0) == 1 {
        return d3h_exp;
    }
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
        v2_slot(addr20, slot32, v);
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
    if d3h_st == 3 && d3_getpid() == d3h_pid {
        d3h_poll(0);
    }
    if d3h_st != 1 || d3h_is_owner(addr20) == 0 || st_fork_rd == 3 || d3_getpid() != d3h_pid {
        return 0;
    }
    let hk = bufaddr(d3h_hk);
    st_keccak256(slot32, 32, hk);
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
        v3k_nres = 0;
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
    if d3h_st == 0 && d3h_mem != 0 && d3h_pid == d3_getpid() {
        d3_kpop_to(0);
        let p = d3h_ptr_store();
        if p >= D3H_CAP {
            return d3h_off(1);
        }
        d3h_p0 = p;
        d3h_zero();
        d3h_build();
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

// Counters: 0 the state (0 not built, 1 held, 2 not held, 3 building),
// 1 ring answers, 2 seen answers, 3 absent-seen answers, 4 misses sent to
// the store, 5 syncs.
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
    return d3h_syncs;
}

var d3h_m0: [u8; 48] = "state_disk3: nonce ring ";
var d3h_m1: [u8; 16] = " seen ";
var d3h_m2: [u8; 16] = " ms ";
var d3h_m3: [u8; 16] = " syncs ";
var d3h_m4: [u8; 32] = " answers ring/seen/absent ";
var d3h_m5: [u8; 16] = " to store ";
var d3h_m6: [u8; 16] = " off ";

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
// ring/seen/absent <r> <s> <a> to store <f>[ off <why>]"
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
    d3h_puts(bufaddr(d3h_m5), 16);
    put_num(d3h_fall);
    if d3h_st == 2 {
        d3h_puts(bufaddr(d3h_m6), 16);
        put_num(d3h_why);
    }
    put(10);
    flush();
    return 0;
}
