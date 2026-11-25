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
// such commit (sd2e_waits counts them); a node that never reaches one
// fills its slabs as before.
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

@trusted("node/state_disk2_pf.tl's sd2p_drop (@legacy, not checked yet): what was read ahead of the ring is not used after the tables are emptied") fn sd2e_pf_drop() -> u64 {
    return sd2p_drop();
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
    sd2e_reset();
    sd2e_pf_drop();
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

var sd2e_m6: [u8; 32] = "state_disk2: filters absent ";
var sd2e_m7: [u8; 16] = " built ";
var sd2e_m8: [u8; 16] = " on ";
var sd2e_m9: [u8; 16] = " off ";
var sd2e_m10: [u8; 16] = " pages ";
var sd2e_m11: [u8; 16] = " restarts ";
var sd2e_nidle: u64;

// Every 1024 commits of the store's owner: the owner key filters'
// counters (store/v2.tl v2f_*), once one was built.
fn sd2e_flog() -> u64 {
    sd2e_nidle = wadd(sd2e_nidle, 1);
    if sd2e_nidle % 256 != 0 || v2f_stat(4) == 0 {
        return 0;
    }
    sd2e_puts(bufaddr(sd2e_m6), 32);
    put_num(v2f_stat(0));
    sd2e_puts(bufaddr(sd2e_m7), 16);
    put_num(v2f_stat(1));
    sd2e_puts(bufaddr(sd2e_m8), 16);
    put_num(v2f_stat(2));
    sd2e_puts(bufaddr(sd2e_m9), 16);
    put_num(v2f_stat(3));
    sd2e_puts(bufaddr(sd2e_m10), 16);
    put_num(v2f_stat(4));
    sd2e_puts(bufaddr(sd2e_m11), 16);
    put_num(v2f_stat(5));
    put(10);
    return 0;
}

// ST_BK_IDLE: a commit ended (node/state_full.tl).
fn sd2e_idle() -> u64 {
    if sd2_ready == 0 {
        return 0;
    }
    if sd2r_is() == 0 && syscall6(39, 0, 0, 0, 0, 0, 0) == sd2_pid {
        sd2e_flog();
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
// dropped, 6 the budget's bytes (0 before the first commit over it).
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
    return sd2e_cap;
}
