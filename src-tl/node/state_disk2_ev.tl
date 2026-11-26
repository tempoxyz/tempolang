// state_disk2_ev.tl: the record cache's budget for STATE_FILES=disk2
// (docs/DISK_NODE.md 3.1), prefix sd2e_. store/state.tl's tables are a
// cache over the store that never frees a record on its own, so a node
// under load fills its slabs (exit 95) and, long before that, its memory:
// every account and slot a block or the RPC read stays. Past the budget
// the node empties the tables (their pages dropped whole, madvise
// MADV_DONTNEED, then st_tab_reset) and reads the store again on the next
// misses.
//
// The budget: TL_V2_CACHE_MIB (default 4096, Rust tempo's cross-block cache
// size) MiB of records (accounts ST_A_SIZE bytes each, slots ST_S_SIZE,
// codes ST_C_SIZE plus their bytes), or three quarters of any table's
// configured records (the tl-datadir L line), whichever comes first.
//
// When: at the commit hook (ST_BK_IDLE: the end of store/state.tl's
// st_commit_one and of node/state_full.tl's ovl_commit), in the process
// that owns the store and in a forked reader (the split mempool process,
// after a committed block's write set: state_par_settle), only when nothing
// stands above the store's committed state: no block
// open, no overlay kept or open (state_full.tl), no kept layer
// (state_disk2_kept.tl), nothing listed or staged since the last commit
// (state_disk2.tl), an empty journal. Then every record holds the value the
// store gives its key, so dropping them all changes no read. Over the
// budget at a commit with something above it, the node waits for the next
// such commit (sd2e_waits counts them), unless only blocks kept or sealed
// above the committed state stand there (the pipelined node): then the
// tables are emptied but for the records those name (sd2e_evict_pinned,
// below).
//
// What else names a record, and why each is safe once they are dropped:
// the history ring (state_full.tl sfh_*, older blocks for eth_getProof) is
// forgotten; root-ahead's notes (store/v2_root.tl, keyed by record) and the
// binding's touched list are cleared; record hints (state_hint_*) check the
// key their record holds; the speculative builder and the split mempool
// process are forks with their own tables, and send write sets by key.
// A forked reader (node/state_disk2_rd.tl) asks the store only for keys no
// block wrote since its view, which lags the node's by up to a merge; the
// rest are in its tables. So it moves its view to the node's newest first
// (sd2r_advance): that holds every block finalized so far, and the write
// sets it applied are of finalized blocks, so then its tables add nothing
// to the store's values either (checked: the view's newest finalized block
// is at least the last write set's).
//
// Checked: the environment read is the @trusted leaf below (a row in
// ARCHITECTURE.md's trusted table).

const SD2E_DEF_MIB = 4096;
const SD2E_MAX_MIB = 16777216;
const SD2E_ENVB = 131072;

var sd2e_cap: u64;                // budget bytes, 0 until read
var sd2e_n: u64;                  // evictions
var sd2e_waits: u64;              // commits over the budget, not quiet
var sd2e_ms: u64;                 // time in evictions
var sd2e_ra: u64;                 // records dropped: accounts, slots, codes
var sd2e_rs: u64;
var sd2e_rc: u64;
var sd2e_envpath: [u8; 32] = "/proc/self/environ";
var sd2e_key: [u8; 16] = "TL_V2_CACHE_MIB=";
var sd2e_envb: [u8; 131072];

@trusted("raw syscalls: open(/proc/self/environ, O_RDONLY), read into its own SD2E_ENVB-byte sd2e_envb, close; returns the bytes read, at most SD2E_ENVB") fn sd2e_env_read() -> u64 {
    let fd = syscall6(2, bufaddr(sd2e_envpath), 0, 0, 0, 0, 0);
    if slt(fd, 0) == 1 {
        return 0;
    }
    let k = 0;
    let t = 0;
    while t < 64 && k < SD2E_ENVB fuel 65 {
        let r = syscall6(0, fd, bufaddr(sd2e_envb) + k, SD2E_ENVB - k, 0, 0, 0);
        if r == 0 || slt(r, 0) == 1 || r > SD2E_ENVB - k {
            t = 64;
        } else {
            k = k + r;
        }
        t = t + 1;
    }
    syscall6(3, fd, 0, 0, 0, 0, 0);
    return k;
}

// TL_V2_CACHE_MIB from the environment, in [1, SD2E_MAX_MIB], else the
// default.
fn sd2e_mib() -> u64 {
    let n = sd2e_env_read();
    if n > SD2E_ENVB {
        return SD2E_DEF_MIB;
    }
    let i = 0;
    let prev = 0;
    while i < n && i < SD2E_ENVB fuel 131073 {
        if prev == 0 {
            let k = 0;
            let ok = 1;
            while k < 16 && ok == 1 fuel 17 {
                let q = i + k;
                if q >= n || q >= SD2E_ENVB || sd2e_envb[q] != sd2e_key[k] {
                    ok = 0;
                }
                k = k + 1;
            }
            if ok == 1 {
                let v = 0;
                let got = 0;
                let q2 = i + 16;
                let it = 0;
                while it < 9 fuel 9 {
                    it = it + 1;
                    if q2 >= n || q2 >= SD2E_ENVB || v > SD2E_MAX_MIB {
                        break;
                    }
                    let c = sd2e_envb[q2];
                    if c < '0' || c > '9' {
                        break;
                    }
                    v = v * 10 + (c - '0');
                    got = 1;
                    q2 = q2 + 1;
                }
                if got == 1 && v >= 1 && v <= SD2E_MAX_MIB {
                    return v;
                }
                return SD2E_DEF_MIB;
            }
        }
        prev = sd2e_envb[i];
        i = i + 1;
    }
    return SD2E_DEF_MIB;
}

// The records' bytes, as the budget counts them.
@total fn sd2e_bytes() -> u64 {
    return wadd(wadd(wmul(st_an, ST_A_SIZE), wmul(st_sn, ST_S_SIZE)), wadd(wmul(st_cn, ST_C_SIZE), st_cbn));
}

// 1 when the tables are past the budget.
fn sd2e_over() -> u64 {
    if sd2e_cap == 0 {
        sd2e_cap = wmul(sd2e_mib(), 1048576);
    }
    if sd2e_bytes() >= sd2e_cap {
        return 1;
    }
    if st_an >= st_cfg_acc / 4 * 3 || st_sn >= st_cfg_slots / 4 * 3 || st_cn >= st_cfg_codes / 4 * 3 {
        return 1;
    }
    return 0;
}

// 1 when nothing stands above the store's committed state (see the top).
fn sd2e_quiet() -> u64 {
    if st_in_block != 0 || st_jn != 0 || st_dan != 0 || st_dsn != 0 || st_cnewn != 0 || st_trk != 0 {
        return 0;
    }
    if sd2_fin_inb != 0 || sd2_lan != 0 || sd2_lsn != 0 || sd2_lcn != 0 || sd2k_count() != 0 {
        return 0;
    }
    // positioned at the committed head (an ovl_open on it, with no block
    // begun, adds nothing)
    if sf_ready == 0 || sf_depth != 0 {
        return 0;
    }
    let i = 0;
    while i < SF_OV_MAX fuel SF_OV_MAX {
        if sf_ov_live[i] != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

@trusted("node/state_disk2.tl's sd2_ms (@legacy, not checked yet): CLOCK_MONOTONIC in ms") fn sd2e_now() -> u64 {
    return sd2_ms();
}

@trusted("store/state.tl's st_q_flush and st_tab_reset (@legacy, not checked yet), its tables first dropped whole: madvise(MADV_DONTNEED) of st_atab, st_stab and st_ctab (8 * cap bytes each, private anonymous mappings st_init made, so they read as zeros after), then the record counts 0 so st_tab_reset unlinks nothing and resets the rest; st_pmode 1 and st_number as they were, as node/state_disk2.tl's sb_store_load leaves them") fn sd2e_reset() -> u64 {
    let num = st_number;
    st_q_flush();
    syscall6(28, st_atab, 8 * st_acap, 4, 0, 0, 0);
    syscall6(28, st_stab, 8 * st_scap, 4, 0, 0, 0);
    syscall6(28, st_ctab, 8 * st_ccap, 4, 0, 0, 0);
    st_an = 0;
    st_sn = 0;
    st_cn = 0;
    st_tab_reset();
    st_pmode = 1;
    st_number = num;
    return 0;
}

// Every block node/state_full.tl's history ring filed forgotten (its
// sfh_goto answers 1 for each): the records it names are gone.
fn sd2e_forget() -> u64 {
    let c = 0;
    while c < SFH_N fuel SFH_N {
        sfh_num[c] = 0;
        c = c + 1;
    }
    return 0;
}

var sd2e_m0: [u8; 32] = "state_disk2: evicted ";
var sd2e_m1: [u8; 16] = " accounts ";
var sd2e_m2: [u8; 16] = " slots ";
var sd2e_m3: [u8; 16] = " codes in ";
var sd2e_m4: [u8; 16] = " ms\n";
var sd2e_m5: [u8; 16] = " ms (reader)\n";
var sd2e_m6: [u8; 32] = "state_disk2: pinned, kept ";

@span(m, n) fn sd2e_puts(m: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 32 {
        let c = load8(m + i);
        if c == 0 {
            return 0;
        }
        put(c);
        i = i + 1;
    }
    return 0;
}

// "state_disk2: evicted <a> accounts <s> slots <c> codes in <ms> ms",
// then " (reader)" in a forked reader
fn sd2e_log(a: u64, s: u64, c: u64, ms: u64) -> u64 {
    sd2e_puts(bufaddr(sd2e_m0), 32);
    put_num(a);
    sd2e_puts(bufaddr(sd2e_m1), 16);
    put_num(s);
    sd2e_puts(bufaddr(sd2e_m2), 16);
    put_num(c);
    sd2e_puts(bufaddr(sd2e_m3), 16);
    put_num(ms);
    if sd2r_is() == 1 {
        sd2e_puts(bufaddr(sd2e_m5), 16);
    } else {
        sd2e_puts(bufaddr(sd2e_m4), 16);
    }
    // a forked reader's output is its own buffer: out now
    flush();
    return 0;
}

// Every record dropped (the caller checked sd2e_quiet).
fn sd2e_evict() -> u64 {
    let t0 = sd2e_now();
    let na = st_an;
    let ns = st_sn;
    let nc = st_cn;
    sd2e_ra = wadd(sd2e_ra, na);
    sd2e_rs = wadd(sd2e_rs, ns);
    sd2e_rc = wadd(sd2e_rc, nc);
    sd2h_sync();
    sd2e_reset();
    sd2h_after_evict();
    state_hint_set(0);
    sd2e_forget();
    v2r_ah_clear();
    sd2_ah_full = 1;
    sd2_ah_tn = 0;
    sd2_ah_seen = 0;
    sd2_snapn = 0;
    sd2_stan = 0;
    sd2_stsn = 0;
    sd2e_n = wadd(sd2e_n, 1);
    let ms = wsub(sd2e_now(), t0);
    sd2e_ms = wadd(sd2e_ms, ms);
    sd2e_log(na, ns, nc, ms);
    return 0;
}

// ST_BK_IDLE: a commit ended (node/state_full.tl).
fn sd2e_idle() -> u64 {
    if sd2_ready == 0 {
        return 0;
    }
    let rd = sd2r_is();
    if rd == 0 && syscall6(39, 0, 0, 0, 0, 0, 0) != sd2_pid {
        // a fork of the node (a TL_PAR worker, the speculative builder)
        return 0;
    }
    if sd2e_over() == 0 {
        return 0;
    }
    if sd2e_quiet() == 0 {
        // blocks above the committed state (the pipelined node's pending
        // one): emptied but for what they name (below)
        if rd == 0 && sd2e_pquiet() == 1 && sd2e_evict_pinned() == 1 {
            return 0;
        }
        sd2e_waits = wadd(sd2e_waits, 1);
        return 0;
    }
    if rd == 1 {
        sd2r_advance();
        if sd2e_view_block() < st_number {
            // the write set it just applied came ahead of the layer that
            // holds it (a commit that streams before it finalizes): next time
            sd2e_waits = wadd(sd2e_waits, 1);
            return 0;
        }
    }
    return sd2e_evict();
}

// The newest block a reader's view holds: its newest finalized layer's,
// else its superblock's.
fn sd2e_view_block() -> u64 {
    let f = v2l_fcount();
    if f == 0 {
        return v2_block();
    }
    return v2l_block(f - 1);
}

// Counters: 0 evictions, 1 waits, 2 ms, 3 accounts, 4 slots, 5 codes
// dropped, 6 the budget's bytes (0 before the first commit over it), 7
// evictions with pins, 8 the records they kept.
@total fn sd2e_stat(i: u64) -> u64 {
    if i == 0 {
        return sd2e_n;
    }
    if i == 1 {
        return sd2e_waits;
    }
    if i == 2 {
        return sd2e_ms;
    }
    if i == 3 {
        return sd2e_ra;
    }
    if i == 4 {
        return sd2e_rs;
    }
    if i == 5 {
        return sd2e_rc;
    }
    if i == 7 {
        return sd2e_pn;
    }
    if i == 8 {
        return sd2e_pkept;
    }
    return sd2e_cap;
}

// ---- an eviction with blocks above the committed state ----------------------
// The pipelined node (node/state_disk2_pipe.tl, TL_PIPE=1) always holds a
// block above the committed state: block N + 1 is pending (kept as the
// store's waiting layer, provisionally sealed as an overlay) when N is
// committed, so sd2e_quiet never holds and the tables would grow without
// bound. At such a commit (no block open, the journal empty, no new code
// listed), over the budget, the tables are emptied but for the records
// something above the committed state names (pins):
//   - every kept layer's entries (state_disk2_kept.tl: by record pointer);
//   - every record of node/state_full.tl's overlay pool below sf_pn (the
//     values before and after each overlay's block, by record pointer):
//     after ovl_commit's sf_compact those are the live overlays' records,
//     and an ovl_seal reaches this commit hook (its st_commit_one) with
//     its new overlay's records filed there but not yet marked live;
//   - every listed record (state_disk2.tl's lists: their values differ from
//     the store's, e.g. the pending block's records after the proposer's
//     rewind to the committed head);
//   - every slot record of a pinned account that is complete (ST_A_PSEQ 1:
//     its absent slots read as zero, which holds only while all its stored
//     slots are records).
// Why it is right: the binding keeps the tables' state as the store's view
// (its committed state, then every kept layer, the waiting one too), then
// every listed record at its own value (state_disk2_kept.tl's invariant).
// So a record no list holds has the value the store gives its key, and a
// record no kept layer, overlay or list names is held by nothing else (the
// history ring is forgotten, root-ahead's notes, the hints and the staged
// lists cleared, as sd2e_evict does): dropping it changes no read. An
// account a pinned slot needs but that is not pinned itself is read from
// the store again (its completeness then follows the store's storage root,
// which is unknown while the waiting layer holds slots of it, so its other
// slots are read, at the store's values).
// How: the pinned records are copied out in slab order (their old
// addresses), the tables emptied (sd2e_reset), and the copies put back in
// that order, so the k-th pinned record of each slab lands at slab index k
// and the record order every holder sorts by (a kept layer's entries, by
// pointer) is kept; each holder's pointer is rewritten to the new place
// (the forward address left in the old record's journal-epoch word before
// the tables are emptied). Kept layers' code entries are read again from
// the store (it holds every kept layer's codes). Exit 86 when a record
// does not land where it must.
// The expiring-nonce ring and seen set (state_disk2_hot.tl) are synced
// only from records no pin holds (sd2h_sync_pin): their values are the
// committed state's; the first ring slot it passes over is where the next
// sync starts again.

const SD2E_PMAX = 4194304;        // pinned accounts, and pinned slots, at most
const SD2E_PHALT = 86;
const SD2E_POOLN = 17895697;     // node/state_full.tl's SF_POOL / SF_REC: the overlay pool's records
const SD2E_PSA = 1275068416;      // SD2E_PMAX * ST_A_SIZE: saved accounts
const SD2E_PSE = 192;             // a saved slot: the record, then its account's address
const SD2E_PSS = 805306368;       // SD2E_PMAX * SD2E_PSE
const SD2E_PCB = 33554432;        // SD2K_CCAP * 32: saved code hashes

var sd2e_pba: u64;                // the account slab's pin bits (st_cfg_acc bits)
var sd2e_pbs: u64;                // the slot slab's
var sd2e_pbab: u64;               // their sizes in bytes
var sd2e_pbsb: u64;
var sd2e_psa: u64;                // SD2E_PSA
var sd2e_pss: u64;                // SD2E_PSS
var sd2e_pcd: u64;                // SD2E_PCB
var sd2e_pna: u64;                // pins counted: accounts, slots
var sd2e_pns: u64;
var sd2e_pon: u64;                // 1 while the bits are set (sd2e_spin answers)
var sd2e_pn: u64;                 // evictions with pins
var sd2e_pkept: u64;              // records they kept

@trusted("mmap (halts when it fails) of the pin bitmaps (one bit per configured record of each slab, store/state.tl's st_cfg_acc and st_cfg_slots) and the copy areas, private anonymous, once, at the store's open (node/state_disk2.tl sb_store_load), never from a block's path") fn sd2e_pinit() -> u64 {
    if sd2e_psa != 0 {
        return 0;
    }
    sd2e_pbab = (st_cfg_acc / 64 + 1) * 8;
    sd2e_pbsb = (st_cfg_slots / 64 + 1) * 8;
    sd2e_pba = mmap(sd2e_pbab);
    sd2e_pbs = mmap(sd2e_pbsb);
    sd2e_psa = mmap(SD2E_PSA);
    sd2e_pss = mmap(SD2E_PSS);
    sd2e_pcd = mmap(SD2E_PCB);
    return 0;
}

// 1 when nothing but blocks kept or sealed above the committed state
// stands there (see above): no block open, nothing journaled, no new code
// listed, no block finalized while open, the pipeline's open block not
// kept, the tables in persisted mode.
fn sd2e_pquiet() -> u64 {
    if st_in_block != 0 || st_jn != 0 || st_dan != 0 || st_dsn != 0 || st_cnewn != 0 || st_trk != 0 {
        return 0;
    }
    if sd2_fin_inb != 0 || sd2_lcn != 0 || sd2_pp_open != 0 || st_pmode != 1 || sf_ready == 0 {
        return 0;
    }
    if v2l_veiled != 0 {
        return 0;
    }
    return 1;
}

@trusted("p is 0 or a record pointer a holder names; the bit for p in the account (kind 1) or slot (kind 2) slab's pin bitmap (sd2e_pinit sized them by the configured records) set, counted once; halts (86) when p is not a record of that slab below its count (st_an, st_sn); 1 when it was not set") fn sd2e_pmark(p: u64, kind: u64) -> u64 {
    let base = st_aslab;
    let sz = ST_A_SIZE;
    let n = st_an;
    let bm = sd2e_pba;
    if kind == 2 {
        base = st_sslab;
        sz = ST_S_SIZE;
        n = st_sn;
        bm = sd2e_pbs;
    }
    if p < base || p >= base + sz * n || (p - base) % sz != 0 {
        exit(SD2E_PHALT);
    }
    let i = (p - base) / sz;
    let w = bm + 8 * (i / 64);
    let b = 1 << (i % 64);
    if (load64(w) & b) != 0 {
        return 0;
    }
    store64(w, load64(w) | b);
    if kind == 1 {
        sd2e_pna = sd2e_pna + 1;
    } else {
        sd2e_pns = sd2e_pns + 1;
    }
    return 1;
}

@trusted("a is an account record sd2e_pmark accepted: when complete (ST_A_PSEQ 1) every slot record on its list (ST_A_SLOTS, ST_S_NEXT; store/state.tl links each slot record of the account there) marked") fn sd2e_pmark_all(a: u64) -> u64 {
    if load64(a + ST_A_PSEQ) != 1 {
        return 0;
    }
    let s = load64(a + ST_A_SLOTS);
    while s != 0 fuel 1099511627776 {
        sd2e_pmark(s, 2);
        s = load64(s + ST_S_NEXT);
    }
    return 0;
}

@trusted("node/state_disk2.tl's lists (sd2_la, sd2_ls: mmap'd 8 * SD2_LCAP each, sd2_lan and sd2_lsn entries used): entry i of list k (1 accounts, 2 slots), i below its count") fn sd2e_lget(k: u64, i: u64) -> u64 {
    if k == 1 {
        if i >= sd2_lan {
            exit(SD2E_PHALT);
        }
        return load64(sd2_la + 8 * i);
    }
    if i >= sd2_lsn {
        exit(SD2E_PHALT);
    }
    return load64(sd2_ls + 8 * i);
}

@trusted("as sd2e_lget: entry i of list k set to v") fn sd2e_lset(k: u64, i: u64, v: u64) -> u64 {
    if k == 1 {
        if i >= sd2_lan {
            exit(SD2E_PHALT);
        }
        store64(sd2_la + 8 * i, v);
        return 0;
    }
    if i >= sd2_lsn {
        exit(SD2E_PHALT);
    }
    store64(sd2_ls + 8 * i, v);
    return 0;
}

@trusted("a record pointer sd2e_psave visited (pinned): the forward address it left in the record's journal-epoch word (ST_A_JEP, ST_S_JEP), the record's place once the tables are refilled; 0 stays 0") fn sd2e_pfwd(p: u64, kind: u64) -> u64 {
    if p == 0 {
        return 0;
    }
    sd2e_pchk(p, kind);
    if kind == 1 {
        return load64(p + ST_A_JEP);
    }
    return load64(p + ST_S_JEP);
}

@trusted("halts (86) unless p is a record of the account (kind 1) or slot (kind 2) slab below its count whose pin bit is set") fn sd2e_pchk(p: u64, kind: u64) -> u64 {
    let base = st_aslab;
    let sz = ST_A_SIZE;
    let n = st_an;
    let bm = sd2e_pba;
    if kind == 2 {
        base = st_sslab;
        sz = ST_S_SIZE;
        n = st_sn;
        bm = sd2e_pbs;
    }
    if p < base || p >= base + sz * n || (p - base) % sz != 0 {
        exit(SD2E_PHALT);
    }
    let i = (p - base) / sz;
    if (load64(bm + 8 * (i / 64)) & (1 << (i % 64))) == 0 {
        exit(SD2E_PHALT);
    }
    return 0;
}

@trusted("s is 0 or a slot record (ST_S_SIZE bytes): 1 while an eviction's pins are set (sd2e_pon) and s is a slot record of the slab below st_sn whose pin bit is set, else 0") fn sd2e_spin(s: u64) -> u64 {
    if sd2e_pon == 0 || s < st_sslab || s >= st_sslab + ST_S_SIZE * st_sn || (s - st_sslab) % ST_S_SIZE != 0 {
        return 0;
    }
    let i = (s - st_sslab) / ST_S_SIZE;
    if (load64(sd2e_pbs + 8 * (i / 64)) & (1 << (i % 64))) != 0 {
        return 1;
    }
    return 0;
}

@trusted("the pin bitmaps' words below the slabs' counts (st_an, st_sn bits) walked in order: each pinned account record copied whole (ST_A_SIZE) to sd2e_psa and each pinned slot record (ST_S_SIZE) with its account's address (32 bytes) to sd2e_pss, k-th of its slab at k (k < SD2E_PMAX, checked by the caller's counts); its forward address (the slab's base + k * size) left in its journal-epoch word after the copy") fn sd2e_psave() -> u64 {
    let k = 0;
    let i = 0;
    while i < st_an fuel 1099511627776 {
        let w = load64(sd2e_pba + 8 * (i / 64));
        if w == 0 {
            i = (i / 64 + 1) * 64;
        } else {
            if (w & (1 << (i % 64))) != 0 {
                let p = st_aslab + ST_A_SIZE * i;
                rlp_copy(sd2e_psa + ST_A_SIZE * k, p, ST_A_SIZE);
                store64(p + ST_A_JEP, st_aslab + ST_A_SIZE * k);
                k = k + 1;
            }
            i = i + 1;
        }
    }
    if k != sd2e_pna {
        exit(SD2E_PHALT);
    }
    k = 0;
    i = 0;
    while i < st_sn fuel 1099511627776 {
        let w = load64(sd2e_pbs + 8 * (i / 64));
        if w == 0 {
            i = (i / 64 + 1) * 64;
        } else {
            if (w & (1 << (i % 64))) != 0 {
                let s = st_sslab + ST_S_SIZE * i;
                let d = sd2e_pss + SD2E_PSE * k;
                rlp_copy(d, s, ST_S_SIZE);
                rlp_copy(d + ST_S_SIZE, load64(s + ST_S_ACCT) + ST_A_ADDR, 32);
                store64(s + ST_S_JEP, st_sslab + ST_S_SIZE * k);
                k = k + 1;
            }
            i = i + 1;
        }
    }
    if k != sd2e_pns {
        exit(SD2E_PHALT);
    }
    return 0;
}

@trusted("the pin bitmaps cleared: sd2e_pbab and sd2e_pbsb bytes, the private mappings sd2e_pinit made") fn sd2e_pclear() -> u64 {
    st_zero(sd2e_pba, sd2e_pbab);
    st_zero(sd2e_pbs, sd2e_pbsb);
    return 0;
}

@trusted("the emptied tables refilled from sd2e_psave's copies: each account through store/state.tl's st_akey, st_probe and st_anew (@legacy, not checked yet), which must give slab index k for the k-th, every word copied but its slot list, trie node, dirty mark and journal epoch; then each slot, its account found (st_akey, st_probe, st_aent) or read from the store again (node/state_disk2.tl's sd2_acct, @legacy), through st_skey, st_sfind and st_snew, which must give slab index k for the k-th, its value, trie key, list marks and preimage word copied; halts (86) otherwise") fn sd2e_prestore() -> u64 {
    let k = 0;
    while k < sd2e_pna fuel SD2E_PMAX {
        let s = sd2e_psa + ST_A_SIZE * k;
        st_akey(s + ST_A_ADDR);
        let h = st_probe(st_atab, st_acap, st_tmp, 32);
        if st_aent(h) != 0 {
            exit(SD2E_PHALT);
        }
        let e = st_anew(h);
        if e != st_aslab + ST_A_SIZE * k {
            exit(SD2E_PHALT);
        }
        rlp_copy(e, s, ST_A_SIZE);
        store64(e + ST_A_SNODE, 0);
        store64(e + ST_A_DIRTY, 0);
        store64(e + ST_A_SLOTS, 0);
        store64(e + ST_A_JEP, 0);
        k = k + 1;
    }
    k = 0;
    while k < sd2e_pns fuel SD2E_PMAX {
        let s = sd2e_pss + SD2E_PSE * k;
        st_akey(s + ST_S_SIZE);
        let ha = st_probe(st_atab, st_acap, st_tmp, 32);
        let a = st_aent(ha);
        if a == 0 {
            a = sd2_acct(s + ST_S_SIZE, ha);
        }
        let c = st_sfind(st_skey(a, s + ST_S_RAW), 1);
        if load64(c) != 0 {
            exit(SD2E_PHALT);
        }
        let e = st_snew(a, s + ST_S_RAW, c);
        if e != st_sslab + ST_S_SIZE * k {
            exit(SD2E_PHALT);
        }
        st_cp32(e + ST_S_VAL, s + ST_S_VAL);
        st_cp32(e + ST_S_HSLOT, s + ST_S_HSLOT);
        store64(e + ST_S_PSEQ, load64(s + ST_S_PSEQ));
        store64(e + ST_S_PRE, load64(s + ST_S_PRE));
        k = k + 1;
    }
    return 0;
}

@trusted("the 32-byte code hash of code entry c (a store/state.tl code record: hash at 0) to sd2e_pcd's j-th cell, j < SD2K_CCAP") fn sd2e_pcode_save(j: u64, c: u64) -> u64 {
    rlp_copy(sd2e_pcd + 32 * j, c, 32);
    return 0;
}

@trusted("the code entry of sd2e_pcd's j-th hash in the emptied tables: found (st_probe, st_cent) or read from the store again (node/state_disk2.tl's sd2_code, which reads through every kept layer; @legacy, not checked yet); halts (86) when the store lacks it") fn sd2e_pcode_load(j: u64) -> u64 {
    let hp = sd2e_pcd + 32 * j;
    let ch = st_probe(st_ctab, st_ccap, hp, 32);
    let e = st_cent(ch);
    if e == 0 {
        e = sd2_code(hp, ch);
    }
    if e == 0 {
        exit(SD2E_PHALT);
    }
    return e;
}

// The pins marked (see above): 1, or 0 when there are more than the copy
// areas hold or they take three quarters of the records' bytes (the bits
// are cleared then).
fn sd2e_pins() -> u64 {
    sd2e_pna = 0;
    sd2e_pns = 0;
    let j = 0;
    while j < sd2k_hw && j < SD2K_ECAP fuel SD2K_ECAP {
        let e = sd2k_ep(j);
        sd2e_pmark(sd2k_ptr(e), pf_r64(e, SD2K_E, 8));
        j = j + 1;
    }
    let k = 0;
    while k < sf_pn && k < SD2E_POOLN fuel SD2E_POOLN {
        let r = sf_rec(k);
        sd2e_pmark(pf_r64(r, SF_REC, 8), pf_r64(r, SF_REC, 0));
        k = k + 1;
    }
    let i = 0;
    while i < sd2_lan fuel SD2_LCAP {
        sd2e_pmark(sd2e_lget(1, i), 1);
        i = i + 1;
    }
    i = 0;
    while i < sd2_lsn fuel SD2_LCAP {
        sd2e_pmark(sd2e_lget(2, i), 2);
        i = i + 1;
    }
    // a complete pinned account keeps every slot record it has
    i = 0;
    while i < sd2_lan fuel SD2_LCAP {
        sd2e_pmark_all(sd2e_lget(1, i));
        i = i + 1;
    }
    j = 0;
    while j < sd2k_hw && j < SD2K_ECAP fuel SD2K_ECAP {
        let e2 = sd2k_ep(j);
        if pf_r64(e2, SD2K_E, 8) == 1 {
            sd2e_pmark_all(sd2k_ptr(e2));
        }
        j = j + 1;
    }
    k = 0;
    while k < sf_pn && k < SD2E_POOLN fuel SD2E_POOLN {
        let r2 = sf_rec(k);
        if pf_r64(r2, SF_REC, 0) == 1 {
            sd2e_pmark_all(pf_r64(r2, SF_REC, 8));
        }
        k = k + 1;
    }
    // more than the copy areas hold, or pins of three quarters of the
    // records' bytes or more (it would free little, at every commit): not now
    let pb = wadd(wmul(sd2e_pna, ST_A_SIZE), wmul(sd2e_pns, ST_S_SIZE));
    if sd2e_pna > SD2E_PMAX || sd2e_pns > SD2E_PMAX || pb >= sd2e_bytes() / 4 * 3 {
        sd2e_pclear();
        return 0;
    }
    return 1;
}

// Every holder's pointer moved to its record's new place (sd2e_psave left
// it in the record); a kept layer's entries must stay sorted by pointer.
fn sd2e_prewrite() -> u64 {
    let j = 0;
    while j < sd2k_hw && j < SD2K_ECAP fuel SD2K_ECAP {
        let e = sd2k_ep(j);
        pf_w64(e, SD2K_E, 0, sd2e_pfwd(sd2k_ptr(e), pf_r64(e, SD2K_E, 8)));
        j = j + 1;
    }
    let k = 0;
    while k < sf_pn && k < SD2E_POOLN fuel SD2E_POOLN {
        let r = sf_rec(k);
        pf_w64(r, SF_REC, 8, sd2e_pfwd(pf_r64(r, SF_REC, 8), pf_r64(r, SF_REC, 0)));
        k = k + 1;
    }
    let i = 0;
    while i < sd2_lan fuel SD2_LCAP {
        sd2e_lset(1, i, sd2e_pfwd(sd2e_lget(1, i), 1));
        i = i + 1;
    }
    i = 0;
    while i < sd2_lsn fuel SD2_LCAP {
        sd2e_lset(2, i, sd2e_pfwd(sd2e_lget(2, i), 2));
        i = i + 1;
    }
    let l = 0;
    while l < sd2k_m && l < SD2K_LMAX fuel SD2K_LMAX {
        let q = 1;
        while q < sd2k_ln[l] && q < SD2K_ECAP fuel SD2K_ECAP {
            let at = wadd(sd2k_ls[l], q);
            if sd2k_ptr(sd2k_ep(wsub(at, 1))) >= sd2k_ptr(sd2k_ep(at)) {
                exit(SD2E_PHALT);
            }
            q = q + 1;
        }
        l = l + 1;
    }
    return 0;
}

// The tables emptied but for the pins (the caller checked sd2e_pquiet and
// that this is the node): 1, or 0 when there are too many pins (nothing
// changed).
fn sd2e_evict_pinned() -> u64 {
    if sd2e_psa == 0 || sd2e_pba == 0 || sd2e_pbs == 0 {
        // not mapped (the store's open maps them: sb_store_load)
        return 0;
    }
    let t0 = sd2e_now();
    if sd2e_pins() == 0 {
        return 0;
    }
    let na = st_an;
    let ns = st_sn;
    let nc = st_cn;
    sd2e_pon = 1;
    sd2h_sync_pin();
    sd2e_psave();
    sd2e_prewrite();
    sd2e_pon = 0;
    let cn = sd2k_chw;
    let j = 0;
    while j < cn && j < SD2K_CCAP fuel SD2K_CCAP {
        sd2e_pcode_save(j, sd2k_cdr(j));
        j = j + 1;
    }
    sd2e_reset();
    sd2e_prestore();
    j = 0;
    while j < cn && j < SD2K_CCAP fuel SD2K_CCAP {
        sd2k_cdw(j, sd2e_pcode_load(j));
        j = j + 1;
    }
    sd2e_pclear();
    let kept = wadd(sd2e_pna, sd2e_pns);
    sd2e_ra = wadd(sd2e_ra, wsub(na, sd2e_pna));
    sd2e_rs = wadd(sd2e_rs, wsub(ns, sd2e_pns));
    sd2e_rc = wadd(sd2e_rc, nc);
    sd2h_after_evict();
    state_hint_set(0);
    sd2e_forget();
    v2r_ah_clear();
    sd2_ah_full = 1;
    sd2_ah_tn = 0;
    sd2_ah_seen = 0;
    sd2_snapn = 0;
    sd2_stan = 0;
    sd2_stsn = 0;
    sd2e_n = wadd(sd2e_n, 1);
    sd2e_pn = wadd(sd2e_pn, 1);
    sd2e_pkept = wadd(sd2e_pkept, kept);
    let ms = wsub(sd2e_now(), t0);
    sd2e_ms = wadd(sd2e_ms, ms);
    sd2e_log(wsub(na, sd2e_pna), wsub(ns, sd2e_pns), nc, ms);
    sd2e_puts(bufaddr(sd2e_m6), 32);
    put_num(kept);
    put(10);
    flush();
    return 1;
}
