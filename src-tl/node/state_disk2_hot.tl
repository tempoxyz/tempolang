// state_disk2_hot.tl: the expiring-nonce precompile's ring and seen set
// resident for STATE_FILES=disk2 (prefix sd2h_). Every transaction with an
// expiring nonce reads, under the Nonce precompile 0x4e4f4e4345 00..
// (examples/precompiles/nonce.tl, node/pc_lg_nonce.tl), its new hash's
// expiry seen[hash] (selection reads it first), the ring slot at the
// pointer ring[ptr] and the evicted hash's expiry seen[ring[ptr]]. The
// ring holds 3,000,000 hashes from T11 (300,000 before), so these are
// slots the record tables have not held since the ring last came round:
// store reads (store/v2.tl v2_slot: the delta layers, the index, a page
// and its decode) on the node's thread (docs/REAL_STATE.md, "Build bench
// to load"). The precompile's owner holds more slots than that (its 2D
// nonces too: over 4.19M in bloat10gf), so only the ring and the seen set
// are held: ring[i] for every i below the capacity (by index) and seen[h]
// for every hash h in the ring (named by its hashed slot in an
// open-addressing table, store/v2.tl v2q_*), read in two passes over the
// owner's pages (v2q_scan, ~6 s on bloat10gf). The open does not wait for
// them (docs/DISK_NODE.md's open budget): it forks a builder over a reader
// slot (node/state_disk2_rd.tl) that reads them into a shared mapping
// while the node runs, misses going to the store until it is done.
//
// A record-table miss on the owner (ST_BK_SLOT) is answered from them:
//   - a slot the seen table names: its value;
//   - ring[i], for i the pointer (predicted as one past the last ring
//     slot answered, else read from the pointer's record): ring[i];
//   - seen[ring[i]] for the ring slot just answered, absent from the seen
//     table: zero (seen[h] is nonzero only while h is in the ring:
//     check_and_mark sets it with ring[ptr] = h and zeroes it when that
//     entry is evicted, so the table names every nonzero one);
//   - seen[h] for any other h, absent from the seen table: zero, the same
//     way. The slot is known to be seen[h] by its preimage: h is the key
//     the handler last hashed into a mapping slot (handler.tl hd_map's
//     scratch, which selection's pr_seen fills with the transaction's
//     hash), and the slot is seen[h] only when keccak256(h . 1) is the slot
//     asked for. A stale or other key fails that test (one keccak) and goes
//     to the store. This answers selection's read of a new hash's seen
//     slot, which the store always finds absent;
//   - anything else (2D nonces) goes to the store.
// Why it is right: the ring and the seen table are the store's view of
// those slots. The builder's view may move on from the open's (a reader
// advances past merges), but views since the open differ only in slots a
// block wrote since, which the node's tables hold. A slot a block wrote since is in the record tables (they
// drop no record between evictions), so it is never a miss; only this node
// writes the store. At an eviction (node/state_disk2_ev.tl, a quiet commit:
// the tables are the store's state) the slots written since the last one
// are applied first (sd2h_sync): the ring slots from the pointer then to
// the pointer now, and the seen slots of the hashes they held and hold.
// Only the store's owner process uses them; forks (readers, TL_PAR
// workers, the speculative builder) go to the store. A check build
// (SD2H_CHECK 1) reads every answer from the store too and halts (exit 75)
// on a difference.

const SD2H_CHECK = 0;
const SD2H_CAP = 3000000;           // ring capacity (T11; 300,000 before, within it)
const SD2H_QC = 4194304;            // seen table cells (a power of two)
const SD2H_QB = 201326592;          // SD2H_QC * 48
const SD2H_RB = 96000000;           // ring values: SD2H_CAP * 32
const SD2H_SB = 96000000;           // seen values: SD2H_CAP entries * 32
const SD2H_FB = 24000000;           // free seen entries: SD2H_CAP * 8
const SD2H_B = 417326592;           // all four
const SD2H_M = 417330688;           // and a 4096-byte header (the builder's word): one shared mapping
const SD2H_QMAX = 3565158;          // 85% of the cells: past this the set is not held

var sd2h_mem: u64;                  // the mapping (shared with the builder), 0 before sd2h_init
var sd2h_pid: u64;                  // the process that holds it
var sd2h_st: u64;                   // 0 not built, 1 held, 2 not held, 3 a builder is reading it
var sd2h_cpid: u64;                 // the builder's pid
var sd2h_slot: u64;                 // the builder's reader slot (store/v2_merge.tl v2e_reserve)
var sd2h_polls: u64;
var sd2h_wst: [u8; 16];
var sd2h_p0: u64;                   // the ring pointer at the last build or sync
var sd2h_nq: u64;                   // seen table entries
var sd2h_nj: u64;                   // seen entries ever allocated (the rest are free)
var sd2h_nf: u64;                   // free seen entries on the stack
var sd2h_exp: u64;                  // the ring slot predicted next
var sd2h_ev: u64;                   // 1: sd2h_eraw is ring[sd2h_exp]'s slot
var sd2h_sv: u64;                   // 1: sd2h_sraw is seen[ring slot just answered]'s slot
var sd2h_since: u64;                // answers and misses on the owner since the last sync
var sd2h_hr: u64;
var sd2h_hs: u64;
var sd2h_ha: u64;
var sd2h_hn: u64;                   // seen[h] answered absent by its preimage (sd2h_isseen)
var sd2h_fall: u64;
var sd2h_ms: u64;
var sd2h_syncs: u64;
var sd2h_why: u64;
var sd2h_naddr: [u8; 32] = "NONCE";
var sd2h_ohk: [u8; 32];
var sd2h_kb: [u8; 64];
var sd2h_raw: [u8; 32];
var sd2h_raw2: [u8; 32];
var sd2h_pinm: u64;                 // 1: a sync with pins (sd2h_sync_pin)
var sd2h_dfr: u64;                  // 1: sd2h_sync_one passed its slot over
var sd2h_hk: [u8; 32];
var sd2h_eraw: [u8; 32];
var sd2h_sraw: [u8; 32];
var sd2h_old: [u8; 32];
var sd2h_cmp: [u8; 32];
var sd2h_nraw: [u8; 32];
var sd2h_nh: [u8; 32];
var sd2h_w: [u8; 32];

@trusted("raw syscall: madvise(MADV_REMOVE) of the SD2H_M-byte shared anonymous mapping sd2h_mem names (nd_shm made it): its pages are freed, and it reads as zeros in every process that maps it") fn sd2h_zero() -> u64 {
    if sd2h_mem != 0 {
        syscall6(28, sd2h_mem, SD2H_M, 9, 0, 0, 0);
    }
    return 0;
}

// exit_group(code) of the builder: a typed syscall (no memory argument)
@total fn sd2h_exit(code: u64) -> u64 {
    syscall6(231, code, 0, 0, 0, 0, 0);
    return 0;
}

@trusted("raw syscall: setpriority(PRIO_PROCESS, this process, 10): the builder yields the cores to the node; no memory argument") fn sd2h_nice() -> u64 {
    syscall6(141, 0, 0, 10, 0, 0, 0);
    return 0;
}

@trusted("raw syscall: wait4(pid, sd2h_wst, WNOHANG when nohang, 0) on the builder this process forked; its 16-byte status buffer; the pid when it was reaped, else 0 or -errno") fn sd2h_wait(pid: u64, nohang: u64) -> u64 {
    let r = syscall6(61, pid, bufaddr(sd2h_wst), nohang, 0, 0, 0);
    while r == wsub(0, 4) fuel 1048576 {
        r = syscall6(61, pid, bufaddr(sd2h_wst), nohang, 0, 0, 0);
    }
    return r;
}

@trusted("sd2h_mem is 0 (halts) or the SD2H_M-byte mapping nd_shm made (sd2h_init): returned with that span") @span(return, SD2H_M) fn sd2h_tab() -> u64 {
    if sd2h_mem == 0 {
        exit(75);
    }
    return sd2h_mem;
}

@trusted("store/state.tl's st_akey, st_probe and st_aent (@legacy, not checked yet): the account record of the Nonce precompile in the tables, or 0; nothing is fetched") fn sd2h_arec() -> u64 {
    st_akey(bufaddr(sd2h_naddr));
    return st_aent(st_probe(st_atab, st_acap, st_tmp, 32));
}

@trusted("store/state.tl's st_skey and st_sfind (@legacy, not checked yet) without making a cell: account record a's slot record for slot (32 bytes), or 0; nothing is fetched. A slot record maps ST_S_SIZE bytes") @span(slot, 32, return, ST_S_SIZE) fn sd2h_srec(a: u64, slot: u64) -> u64 {
    return load64(st_sfind(st_skey(a, slot), 0));
}

@total @span(p, 8) fn sd2h_put64be(p: u64, v: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        store8(p + i, (v >> (8 * (7 - i))) & 255);
        i = i + 1;
    }
    return 0;
}

// The low word of big-endian 32-byte p.
@total @span(p, 32) fn sd2h_be64(p: u64) -> u64 {
    let v = 0;
    let i = 24;
    while i < 32 fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

@total fn sd2h_me() -> u64 {
    return syscall6(39, 0, 0, 0, 0, 0, 0);
}

@total fn sd2h_q() -> u64 {
    return mpt_sl(sd2h_tab(), SD2H_M, 0, SD2H_QB);
}

@total fn sd2h_ring() -> u64 {
    return mpt_sl(sd2h_tab(), SD2H_M, SD2H_QB, SD2H_RB);
}

@total fn sd2h_svals() -> u64 {
    return mpt_sl(sd2h_tab(), SD2H_M, SD2H_QB + SD2H_RB, SD2H_SB);
}

// The header: 0 the builder's state (0 reading, 1 done, 2 failed), then
// the seen table's entries, its entries allocated, the ring slots found
// and the build's ms.
@total fn sd2h_hdr() -> u64 {
    return mpt_sl(sd2h_tab(), SD2H_M, SD2H_B, 64);
}

@total fn sd2h_free() -> u64 {
    return mpt_sl(sd2h_tab(), SD2H_M, SD2H_QB + SD2H_RB + SD2H_SB, SD2H_FB);
}

// out = the slot of ring[i]: keccak(be32(i) || be32(2)).
@span(out, 32) fn sd2h_rslot(i: u64, out: u64) -> u64 {
    let b = bufaddr(sd2h_kb);
    pf_zero(b, 64);
    sd2h_put64be(mpt_sl(b, 64, 24, 8), i);
    sd2h_put64be(mpt_sl(b, 64, 56, 8), 2);
    st_keccak256(b, 64, out);
    return 0;
}

// out = the slot of seen[h]: keccak(h || be32(1)).
@span(h, 32, out, 32) fn sd2h_sslot(h: u64, out: u64) -> u64 {
    let b = bufaddr(sd2h_kb);
    pf_zero(b, 64);
    v2_cp32(mpt_sl(b, 64, 0, 32), h);
    sd2h_put64be(mpt_sl(b, 64, 56, 8), 1);
    st_keccak256(b, 64, out);
    return 0;
}

@total fn sd2h_rv(i: u64) -> u64 {
    if i >= SD2H_CAP {
        exit(75);
    }
    return mpt_sl(sd2h_ring(), SD2H_RB, 32 * i, 32);
}

@total fn sd2h_svv(j: u64) -> u64 {
    if j >= SD2H_CAP {
        exit(75);
    }
    return mpt_sl(sd2h_svals(), SD2H_SB, 32 * j, 32);
}

// The table's mapping, made when the store opens (node/state_disk2.tl
// sb_store_load): the paths that execute blocks map nothing.
fn sd2h_init() -> u64 {
    if sd2h_mem == 0 {
        sd2h_mem = nd_shm(SD2H_M);
    }
    sd2h_pid = sd2h_me();
    sd2h_st = 0;
    return 0;
}

@total fn sd2h_off(why: u64) -> u64 {
    sd2h_st = 2;
    sd2h_why = why;
    sd2h_zero();
    sd2h_log(0);
    return 0;
}

// The ring and the seen set read from the store (it opened, or an
// eviction found more writes than one sync covers): 1, or 0 when not held.
fn sd2h_build() -> u64 {
    if sd2h_mem == 0 || v2_isopen == 0 {
        sd2h_st = 2;
        return 0;
    }
    let t0 = sd2e_now();
    sd2h_ev = 0;
    sd2h_sv = 0;
    sd2h_since = 0;
    let oh = bufaddr(sd2h_ohk);
    st_keccak256(bufaddr(sd2h_naddr), 20, oh);
    // pass 1: the ring's hashed slots name their index
    let raw = bufaddr(sd2h_raw);
    let hk = bufaddr(sd2h_hk);
    let i = 0;
    while i < SD2H_CAP fuel SD2H_CAP {
        sd2h_rslot(i, raw);
        st_keccak256(raw, 32, hk);
        if v2q_put(sd2h_q(), SD2H_QB, hk, i) == 0 {
            return sd2h_off(2);
        }
        i = i + 1;
    }
    let nr = sd2h_scan(oh, sd2h_ring(), SD2H_RB);
    if nr == V2_NONE {
        return sd2h_off(3);
    }
    // pass 2: the seen slots of the ring's hashes, each its own entry
    pf_zero(sd2h_q(), SD2H_QB);
    sd2h_nq = 0;
    sd2h_nj = 0;
    sd2h_nf = 0;
    i = 0;
    while i < SD2H_CAP fuel SD2H_CAP {
        let h = sd2h_rv(i);
        if v2_z32(h) == 0 {
            sd2h_sslot(h, raw);
            st_keccak256(raw, 32, hk);
            if v2q_get(sd2h_q(), SD2H_QB, hk) == V2_NONE {
                if sd2h_nq >= SD2H_QMAX || sd2h_nj >= SD2H_CAP || v2q_put(sd2h_q(), SD2H_QB, hk, sd2h_nj) == 0 {
                    return sd2h_off(4);
                }
                sd2h_nj = wadd(sd2h_nj, 1);
                sd2h_nq = wadd(sd2h_nq, 1);
            }
        }
        i = i + 1;
    }
    let ns = sd2h_scan(oh, sd2h_svals(), SD2H_SB);
    if ns == V2_NONE {
        return sd2h_off(5);
    }
    sd2h_exp = sd2h_p0;
    sd2h_st = 1;
    sd2h_ms = wadd(sd2h_ms, wsub(sd2e_now(), t0));
    pf_w64(sd2h_hdr(), 64, 32, nr);
    pf_w64(sd2h_hdr(), 64, 40, sd2h_ms);
    sd2h_log(nr);
    return 1;
}

// v2q_scan of the precompile's slots into vals, read again from a newer
// view when a reader met a freed page (node/state_disk2_rd.tl).
@span(oh, 32, vals, vb) fn sd2h_scan(oh: u64, vals: u64, vb: u64) -> u64 {
    let t = 0;
    while t < SD2R_TRIES fuel SD2R_TRIES {
        sd2r_begin();
        let n = v2q_scan(oh, sd2h_q(), SD2H_QB, vals, vb);
        if sd2r_retry(t) == 0 {
            return n;
        }
        t = t + 1;
    }
    return V2_NONE;
}

// The ring pointer in the store, or SD2H_CAP.
fn sd2h_ptr_store() -> u64 {
    let w = bufaddr(sd2h_w);
    v2_zero32(w);
    sd2h_put64be(mpt_sl(w, 32, 24, 8), 3);
    sd2r_slot(bufaddr(sd2h_naddr), w, bufaddr(sd2h_old));
    let p = sd2h_be64(bufaddr(sd2h_old));
    if p >= SD2H_CAP {
        return SD2H_CAP;
    }
    return p;
}

// The builder (a process forked at the open): reads the ring and the seen
// set over its reader slot into the shared mapping, then says so in the
// header and exits.
fn sd2h_child(slot: u64) -> u64 {
    sd2h_nice();
    sd2r_start(slot);
    let h = sd2h_hdr();
    if sd2h_build() == 1 {
        pf_w64(h, 64, 8, sd2h_nq);
        pf_w64(h, 64, 16, sd2h_nj);
        pf_w64(h, 64, 24, sd2h_nf);
        pf_w64(h, 64, 0, 1);
    } else {
        pf_w64(h, 64, 0, 2);
    }
    sd2h_exit(0);
    return 0;
}

// At the open: the ring pointer now is where the ring is applied from at
// the first sync (every ring slot a block writes after it is in the
// tables until then), and a builder is forked to read the rest while the
// node runs; until it is done, misses go to the store.
fn sd2h_start() -> u64 {
    let p = sd2h_ptr_store();
    let slot = v2e_reserve();
    if p >= SD2H_CAP || slot == 0 {
        sd2h_st = 2;
        sd2h_why = 8;
        return 0;
    }
    sd2h_p0 = p;
    sd2h_zero();
    flush();
    let pid = nd_fork();
    if pid == 0 {
        sd2h_child(slot);
        sd2h_exit(0);
    }
    if pid >= 9223372036854775808 {
        v2e_release(slot);
        sd2h_st = 2;
        sd2h_why = 9;
        return 0;
    }
    sd2h_cpid = pid;
    sd2h_slot = slot;
    sd2h_pid = sd2h_me();
    sd2h_st = 3;
    return 0;
}

// The builder is done (header 1, reaped): its tables taken; failed or
// gone: not held.
fn sd2h_adopt() -> u64 {
    let h = sd2h_hdr();
    v2e_release(sd2h_slot);
    sd2h_slot = 0;
    if pf_r64(h, 64, 0) != 1 {
        sd2h_st = 2;
        sd2h_why = 10;
        sd2h_log(0);
        return 0;
    }
    sd2h_nq = pf_r64(h, 64, 8);
    sd2h_nj = pf_r64(h, 64, 16);
    sd2h_nf = pf_r64(h, 64, 24);
    sd2h_ms = pf_r64(h, 64, 40);
    sd2h_exp = sd2h_p0;
    sd2h_ev = 0;
    sd2h_sv = 0;
    sd2h_st = 1;
    sd2h_log(pf_r64(h, 64, 32));
    return 1;
}

// While the builder reads: done, or dead, is taken up (wait 1: block until
// it ends, at an eviction, which needs the tables applied).
fn sd2h_poll(wait: u64) -> u64 {
    if sd2h_st != 3 {
        return 0;
    }
    let h = sd2h_hdr();
    let s = pf_r64(h, 64, 0);
    if s == 0 && wait == 0 {
        sd2h_polls = wadd(sd2h_polls, 1);
        if (sd2h_polls & 4095) != 0 || sd2h_wait(sd2h_cpid, 1) != sd2h_cpid {
            return 0;
        }
        // it exited without saying it was done
        return sd2h_adopt();
    }
    if s == 0 || s == 1 || s == 2 {
        sd2h_wait(sd2h_cpid, 0);
    }
    return sd2h_adopt();
}

// The store opened (node/state_disk2.tl sb_store_load): built when the
// precompile has slots in it.
fn sd2h_open() -> u64 {
    if sd2h_mem == 0 || sd2h_st == 3 {
        sd2h_st = 2;
        return 0;
    }
    let oh = bufaddr(sd2h_ohk);
    st_keccak256(bufaddr(sd2h_naddr), 20, oh);
    let k1 = v2_k8(oh);
    let pos = v2x_find(V2X_FS, k1, 0);
    if pos == V2X_NONE {
        pos = v2x_next(V2X_FS, V2X_NONE);
    } else if v2x_k1(v2x_at(V2X_FS, pos)) != k1 {
        pos = v2x_next(V2X_FS, pos);
    }
    if pos == V2X_NONE || v2x_k1(v2x_at(V2X_FS, pos)) != k1 {
        // nothing of the precompile in the pages
        sd2h_st = 2;
        sd2h_why = 6;
        return 0;
    }
    return sd2h_start();
}

@trusted("node/handler.tl's hd_b: 0 before hd_init, else its 512 scratch bytes (nd_alloc), whose first 32 hd_mkey sets to the padded key hd_map and hd_map2 hash: copied to out (32 bytes)") @span(out, 32) fn sd2h_hdkey(out: u64) -> u64 {
    if hd_b == 0 {
        return 0;
    }
    store64(out, load64(hd_b));
    store64(out + 8, load64(hd_b + 8));
    store64(out + 16, load64(hd_b + 16));
    store64(out + 24, load64(hd_b + 24));
    return 1;
}

// 1 when raw is seen[h] for h the key the handler last hashed into a
// mapping slot (handler.tl hd_b's first 32 bytes), else 0.
@span(raw, 32) fn sd2h_isseen(raw: u64) -> u64 {
    let h = bufaddr(sd2h_nh);
    if sd2h_hdkey(h) == 0 || v2_z32(h) == 1 {
        return 0;
    }
    let s = bufaddr(sd2h_nraw);
    sd2h_sslot(h, s);
    return v2_eq32(s, raw);
}

// Answers v into out: 1.
@span(v, 32, out, 32) fn sd2h_ans(v: u64, out: u64) -> u64 {
    v2_cp32(out, v);
    return 1;
}

// ST_BK_SLOT on account record a, new slot record e (its hashed slot set):
// 1 when e's value came from the ring or the seen set, else 0 (the store
// is asked).
@span(a, ST_A_SIZE, e, ST_S_SIZE) fn sd2h_hint(a: u64, e: u64) -> u64 {
    if sd2h_st == 3 && sd2h_me() == sd2h_pid {
        sd2h_poll(0);
    }
    if sd2h_st != 1 || pf_r64(a, ST_A_SIZE, 0) != 0x45434e4f4e || pf_r64(a, ST_A_SIZE, 8) != 0 || pf_r64(a, ST_A_SIZE, 16) != 0 {
        return 0;
    }
    if sd2r_is() == 1 || sd2h_me() != sd2_pid || sd2h_pid != sd2_pid {
        return 0;
    }
    sd2h_since = wadd(sd2h_since, 1);
    let raw = mpt_sl(e, ST_S_SIZE, ST_S_RAW, 32);
    let hk = mpt_sl(e, ST_S_SIZE, ST_S_HSLOT, 32);
    let out = mpt_sl(e, ST_S_SIZE, ST_S_VAL, 32);
    let r = 0;
    let j = v2q_get(sd2h_q(), SD2H_QB, hk);
    if j != V2_NONE {
        r = sd2h_ans(sd2h_svv(j), out);
        sd2h_hs = wadd(sd2h_hs, 1);
    } else if sd2h_sv == 1 && v2_eq32(raw, bufaddr(sd2h_sraw)) == 1 {
        v2_zero32(out);
        r = 1;
        sd2h_ha = wadd(sd2h_ha, 1);
    } else {
        let i = sd2h_ring_at(a, raw);
        if i < SD2H_CAP {
            let h = sd2h_rv(i);
            r = sd2h_ans(h, out);
            sd2h_sv = 0;
            if v2_z32(h) == 0 {
                sd2h_sslot(h, bufaddr(sd2h_sraw));
                sd2h_sv = 1;
            }
            sd2h_exp = i + 1;
            if sd2h_exp >= SD2H_CAP {
                sd2h_exp = 0;
            }
            sd2h_ev = 0;
            sd2h_hr = wadd(sd2h_hr, 1);
        } else if sd2h_isseen(raw) == 1 {
            v2_zero32(out);
            r = 1;
            sd2h_hn = wadd(sd2h_hn, 1);
        }
    }
    if r == 0 {
        sd2h_fall = wadd(sd2h_fall, 1);
        return 0;
    }
    if SD2H_CHECK == 1 {
        let v = bufaddr(sd2h_cmp);
        sd2r_slot(mpt_sl(a, ST_A_SIZE, ST_A_ADDR, 20), raw, v);
        if v2_eq32(v, out) == 0 {
            exit(75);
        }
    }
    return 1;
}

// The ring index whose slot is raw, or SD2H_CAP: the predicted one, else
// the pointer's (its record, which the precompile read just before).
@span(a, ST_A_SIZE, raw, 32) fn sd2h_ring_at(a: u64, raw: u64) -> u64 {
    let er = bufaddr(sd2h_eraw);
    if sd2h_ev == 0 {
        sd2h_rslot(sd2h_exp, er);
        sd2h_ev = 1;
    }
    if v2_eq32(raw, er) == 1 {
        return sd2h_exp;
    }
    let w = bufaddr(sd2h_w);
    v2_zero32(w);
    sd2h_put64be(mpt_sl(w, 32, 24, 8), 3);
    let ep = sd2h_srec(a, w);
    if ep == 0 {
        return SD2H_CAP;
    }
    let p = sd2h_be64(mpt_sl(ep, ST_S_SIZE, ST_S_VAL, 32));
    if p >= SD2H_CAP || p == sd2h_exp {
        return SD2H_CAP;
    }
    sd2h_exp = p;
    sd2h_rslot(p, er);
    if v2_eq32(raw, er) == 1 {
        return p;
    }
    return SD2H_CAP;
}

// seen slot hk (hashed) now holds v: the table follows. 1, or 0 when it
// is full (not held).
@span(hk, 32, v, 32) fn sd2h_seen_set(hk: u64, v: u64) -> u64 {
    let j = v2q_get(sd2h_q(), SD2H_QB, hk);
    if v2_z32(v) == 1 {
        if j != V2_NONE {
            v2q_del(sd2h_q(), SD2H_QB, hk);
            v2_zero32(sd2h_svv(j));
            if sd2h_nf < SD2H_CAP {
                pf_w64(sd2h_free(), SD2H_FB, 8 * sd2h_nf, j);
                sd2h_nf = wadd(sd2h_nf, 1);
            }
            if sd2h_nq > 0 {
                sd2h_nq = sd2h_nq - 1;
            }
        }
        return 1;
    }
    if j == V2_NONE {
        if sd2h_nq >= SD2H_QMAX {
            return 0;
        }
        if sd2h_nf > 0 && sd2h_nf <= SD2H_CAP {
            sd2h_nf = sd2h_nf - 1;
            j = pf_r64(sd2h_free(), SD2H_FB, 8 * sd2h_nf);
        } else if sd2h_nj < SD2H_CAP {
            j = sd2h_nj;
            sd2h_nj = wadd(sd2h_nj, 1);
        } else {
            return 0;
        }
        if j >= SD2H_CAP || v2q_put(sd2h_q(), SD2H_QB, hk, j) == 0 {
            return 0;
        }
        sd2h_nq = wadd(sd2h_nq, 1);
    }
    v2_cp32(sd2h_svv(j), v);
    return 1;
}

// 1 when the seen slot of hash h is a record a pin holds (sd2h_sync_pin).
@span(a, ST_A_SIZE, h, 32) fn sd2h_seen_pin(a: u64, h: u64) -> u64 {
    if v2_z32(h) == 1 {
        return 0;
    }
    let raw = bufaddr(sd2h_raw2);
    sd2h_sslot(h, raw);
    return sd2e_spin(sd2h_srec(a, raw));
}

// The seen slot of hash h, when account record a's tables hold it: applied.
@span(a, ST_A_SIZE, h, 32) fn sd2h_sync_seen(a: u64, h: u64) -> u64 {
    if v2_z32(h) == 1 {
        return 1;
    }
    let raw = bufaddr(sd2h_raw);
    sd2h_sslot(h, raw);
    let es = sd2h_srec(a, raw);
    if es == 0 {
        return 1;
    }
    return sd2h_seen_set(mpt_sl(es, ST_S_SIZE, ST_S_HSLOT, 32), mpt_sl(es, ST_S_SIZE, ST_S_VAL, 32));
}

// Ring slot i, when account record a's tables hold it: applied, with the
// seen slots of the hash it held and the one it holds. 1, or 0 (not held).
// In a sync with pins (sd2h_sync_pin) a slot whose ring record or either
// seen record a pin holds is passed over whole (sd2h_dfr 1).
@span(a, ST_A_SIZE) fn sd2h_sync_one(a: u64, i: u64) -> u64 {
    let raw = bufaddr(sd2h_raw);
    sd2h_rslot(i, raw);
    let er = sd2h_srec(a, raw);
    if er == 0 {
        return 1;
    }
    let old = bufaddr(sd2h_old);
    if sd2h_pinm == 1 && (sd2e_spin(er) == 1 || sd2h_seen_pin(a, sd2h_rv(i)) == 1 || sd2h_seen_pin(a, mpt_sl(er, ST_S_SIZE, ST_S_VAL, 32)) == 1) {
        sd2h_dfr = 1;
        return 1;
    }
    v2_cp32(old, sd2h_rv(i));
    v2_cp32(sd2h_rv(i), mpt_sl(er, ST_S_SIZE, ST_S_VAL, 32));
    if sd2h_sync_seen(a, old) == 0 {
        return 0;
    }
    v2_cp32(old, sd2h_rv(i));
    return sd2h_sync_seen(a, old);
}

@trusted("node/state_disk2_hot.tl's sd2h_sync_one on account record a, which sd2h_arec found in the tables (a record maps ST_A_SIZE bytes)") fn sd2h_sync_a(a: u64, i: u64) -> u64 {
    return sd2h_sync_one(a, i);
}

@trusted("the ring pointer's slot record of account record a (sd2h_arec), its value's low word, or SD2H_CAP when the tables do not hold it") fn sd2h_ptr_a(a: u64) -> u64 {
    let w = bufaddr(sd2h_w);
    v2_zero32(w);
    sd2h_put64be(w + 24, 3);
    let ep = load64(st_sfind(st_skey(a, w), 0));
    if ep == 0 {
        return SD2H_CAP;
    }
    return sd2h_be64(ep + ST_S_VAL);
}

@trusted("store/state.tl's slot record list of account record a (ST_A_SLOTS, each record's ST_S_NEXT; @legacy, not checked yet): how many records it holds, counted up to lim") fn sd2h_nslots(a: u64, lim: u64) -> u64 {
    let n = 0;
    let e = load64(a + ST_A_SLOTS);
    while e != 0 && n < lim fuel 4294967296 {
        n = n + 1;
        e = load64(e + ST_S_NEXT);
    }
    return n;
}

// An eviction is about to empty the tables at a quiet commit (they hold
// the store's state): what blocks wrote to the ring and the seen set since
// the last build or sync is applied (node/state_disk2_ev.tl sd2e_evict).
fn sd2h_sync() -> u64 {
    if sd2h_st == 3 && sd2h_pid == sd2h_me() {
        // the builder's tables are needed now: wait for it
        sd2h_poll(1);
    }
    if sd2h_st != 1 || sd2h_pid != sd2h_me() {
        return 0;
    }
    sd2h_ev = 0;
    sd2h_sv = 0;
    let a = sd2h_arec();
    if a == 0 {
        sd2h_since = 0;
        return 0;
    }
    let p1 = sd2h_ptr_a(a);
    if p1 >= SD2H_CAP {
        sd2h_since = 0;
        return 0;
    }
    if sd2h_nslots(a, SD2H_CAP) >= SD2H_CAP {
        // the ring may have come round since (a ring slot written makes its
        // record, so a full turn leaves SD2H_CAP of them): read it all
        // again once the tables are emptied; with pins the store's view
        // holds blocks above the committed state, which a read would take
        // in: not held then
        if sd2h_pinm == 1 {
            return sd2h_off(8);
        }
        sd2h_st = 0;
        return 0;
    }
    let t0 = sd2e_now();
    let i = sd2h_p0;
    let n = 0;
    let first = SD2H_CAP;
    while i != p1 && n < SD2H_CAP fuel SD2H_CAP {
        sd2h_dfr = 0;
        if sd2h_sync_a(a, i) == 0 {
            return sd2h_off(7);
        }
        if sd2h_dfr == 1 && first == SD2H_CAP {
            first = i;
        }
        if i >= SD2H_CAP - 1 {
            i = 0;
        } else {
            i = i + 1;
        }
        n = n + 1;
    }
    if first != SD2H_CAP {
        // the next sync starts at the first slot passed over
        p1 = first;
    }
    sd2h_p0 = p1;
    sd2h_exp = p1;
    sd2h_since = 0;
    sd2h_syncs = wadd(sd2h_syncs, 1);
    sd2h_ms = wadd(sd2h_ms, wsub(sd2e_now(), t0));
    sd2h_log(n);
    return 0;
}

// node/state_disk2_ev.tl's eviction with pins (blocks above the committed
// state): the ring and seen slots applied only from records no pin holds,
// so what is held stays the committed state's (a pinned record stays in
// the tables, so it is never a miss until the next eviction); the next
// sync starts at the first ring slot passed over.
fn sd2h_sync_pin() -> u64 {
    sd2h_pinm = 1;
    let r = sd2h_sync();
    sd2h_pinm = 0;
    return r;
}

// After an eviction: a ring that may have come round is read again.
fn sd2h_after_evict() -> u64 {
    if sd2h_st == 0 && sd2h_mem != 0 && sd2h_pid == sd2h_me() {
        let p = sd2h_ptr_store();
        if p >= SD2H_CAP {
            return sd2h_off(1);
        }
        sd2h_p0 = p;
        sd2h_zero();
        sd2h_build();
    }
    return 0;
}

var sd2h_m0: [u8; 48] = "state_disk2: nonce ring ";
var sd2h_m1: [u8; 16] = " seen ";
var sd2h_m2: [u8; 16] = " ms ";
var sd2h_m3: [u8; 16] = " syncs ";
var sd2h_m4: [u8; 32] = " answers ring/seen/absent/new ";
var sd2h_m5: [u8; 16] = " to store ";
var sd2h_m6: [u8; 16] = " off ";

@total @span(p, n) fn sd2h_puts(p: u64, n: u64) -> u64 {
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

// "state_disk2: nonce ring <n> seen <s> ms <ms> syncs <k> answers
// ring/seen/absent/new <r> <s> <a> <n> to store <f>[ off <why>]"
fn sd2h_log(n: u64) -> u64 {
    sd2h_puts(bufaddr(sd2h_m0), 48);
    put_num(n);
    sd2h_puts(bufaddr(sd2h_m1), 16);
    put_num(sd2h_nq);
    sd2h_puts(bufaddr(sd2h_m2), 16);
    put_num(sd2h_ms);
    sd2h_puts(bufaddr(sd2h_m3), 16);
    put_num(sd2h_syncs);
    sd2h_puts(bufaddr(sd2h_m4), 32);
    put_num(sd2h_hr);
    put(32);
    put_num(sd2h_hs);
    put(32);
    put_num(sd2h_ha);
    put(32);
    put_num(sd2h_hn);
    sd2h_puts(bufaddr(sd2h_m5), 16);
    put_num(sd2h_fall);
    if sd2h_st == 2 {
        sd2h_puts(bufaddr(sd2h_m6), 16);
        put_num(sd2h_why);
    }
    put(10);
    flush();
    return 0;
}
