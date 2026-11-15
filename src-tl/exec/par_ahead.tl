// Cross-block optimistic execution for a replay of a block file (the
// follower's Y lines): TL_PARX=<n> workers (1 to 64) run the transactions of
// the next TL_PARX_WIN blocks (default 1024) ahead of the in-order importer,
// Block-STM style, partitioned by sender.
//
// At the start of each window the importer (the committer) forks n workers
// over its state after the window's parent block. Each worker decodes every
// block of the window in place. Phase 1: worker w recovers the senders of
// the window's transactions g with g % n == w and names each one's owner,
// 1 + (the sender's first 8 bytes mod n), in its header. Phase 2 (after
// every worker finished phase 1): worker w opens each block over its own
// state (state_begin_block without a root, exec_block_begin with that
// block's env) and runs the transactions it owns in order, recording every
// node read with the value it saw and every write (exec_par_run), then
// applies the record to its own state (exec_par_commit), so a sender's
// later transactions see its earlier ones. What the worker never sees (other
// senders' writes, system transactions, a block's end) shows up as a read
// that no longer matches.
//
// The committer imports each block as before; a non-system transaction
// whose header holds a record of this window goes through import.tl
// imp_px_exec: the record is replayed when every read still answers the
// same from the committer's state, else the transaction runs there. Roots,
// receipts, gas and the order of writes are the sequential ones whatever
// the workers did. A window ends early when a block fails before its
// transactions run.
//
// Shared mapping (MAP_SHARED, forked into the workers): a word per worker
// at 0 (phase 1 done), then PAX_CAP transaction headers of PX_HDR bytes
// (import.tl's layout: the window's generation << 8 | state, record offset,
// record length, owner + 1 once the sender is recovered, sender, timing),
// then a PX_WREG region per worker for its records.
const PAX_MAXW = 64;
const PAX_CAP = 262144;
const PAX_HDR0 = 4096;
var pax_w: u64;              // workers (0: off)
var pax_win: u64;            // blocks per window
var pax_tab: u64;            // the shared mapping
var pax_off: u64;            // per window block: offset, length
var pax_cnt: u64;            // blocks in this window
var pax_i: u64;              // window blocks the committer consumed
var pax_g: u64;              // window transactions before block pax_i
var pax_live: u64;           // workers forked for this window
var pax_base: u64;           // the window's first byte
var pax_snd: u64;            // worker: sender scratch (32 bytes)
var pax_gen: u64;            // window generation (headers of older ones are pending)
var pax_fork_us: u64;
var pax_lbl: [u8; 104] = " parx_windows= parx_fork_us= parx_rep= parx_run= parx_wait_us= parx_commit_us= parx_local_us=";
var pax_env: [u8; 24] = "/proc/self/environ";
var pax_k1: [u8; 16] = "TL_PARX=";
var pax_k2: [u8; 16] = "TL_PARX_WIN=";

fn pax_init() -> u64 {
    if pax_off != 0 {
        return 0;
    }
    pax_off = arena_alloc(16 * 65536);
    pax_snd = arena_alloc(64);
    let cap = 1048576;
    let b = mmap(cap);
    let n = 0;
    let fd = syscall6(2, bufaddr(pax_env), 0, 0, 0, 0, 0);
    if slt(fd, 0) == 0 {
        while n < cap fuel 1024 {
            let r = syscall6(0, fd, b + n, cap - n, 0, 0, 0);
            if slt(r, 1) == 1 {
                break;
            }
            n = n + r;
        }
        syscall6(3, fd, 0, 0, 0, 0, 0);
    }
    let w = imp_px_getenv(b, n, bufaddr(pax_k1), 8, 0);
    pax_win = imp_px_getenv(b, n, bufaddr(pax_k2), 12, 1024);
    if pax_win == 0 {
        pax_win = 1;
    }
    if pax_win > 65536 {
        pax_win = 65536;
    }
    if w > PAX_MAXW {
        w = PAX_MAXW;
    }
    if w == 0 {
        return 0;
    }
    // MAP_SHARED | MAP_ANONYMOUS | MAP_NORESERVE, read and write
    let m = syscall6(9, 0, PAX_HDR0 + PX_HDR * PAX_CAP + w * PX_WREG, 3, 16417, 18446744073709551615, 0);
    if m > 18446744073709547520 {
        return 0;
    }
    pax_tab = m;
    pax_w = w;
    return 0;
}

// Workers (0: off), the most blocks a window takes, the slots the driver
// fills before pax_start (per block: offset from the window's first byte,
// length).
fn pax_on() -> u64 {
    return pax_w;
}

fn pax_max() -> u64 {
    return pax_win;
}

fn pax_slots() -> u64 {
    return pax_off;
}

// Forks the workers over cnt blocks from base (pax_off's slots); the
// committer then imports them in order with pax_before / pax_after around
// each.
fn pax_start(base: u64, cnt: u64) -> u64 {
    pax_stop();
    pax_i = 0;
    pax_g = 0;
    if cnt == 0 || pax_w == 0 {
        return 0;
    }
    let t0 = imp_px_us();
    let i = 0;
    while i < PAX_MAXW fuel PAX_MAXW {
        store64(pax_tab + 8 * i, 0);
        i = i + 1;
    }
    pax_gen = pax_gen + 1;
    pax_base = base;
    // the committer's written-key notes stay off (they would miss the
    // block-level writes since the fork), so every read is checked
    exec_par_begin(0);
    flush();
    let w = 0;
    while w < pax_w fuel PAX_MAXW {
        let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
        if pid == 0 {
            pax_child(w, cnt);
        }
        if slt(pid, 0) == 1 {
            break;
        }
        imp_px_pid[w] = pid;
        w = w + 1;
    }
    pax_live = w;
    imp_px_nk = w;
    if w < pax_w {
        pax_stop();
        return 0;
    }
    pax_cnt = cnt;
    pax_fork_us = pax_fork_us + imp_px_us() - t0;
    return 0;
}

fn pax_stop() -> u64 {
    let w = 0;
    while w < pax_live fuel PAX_MAXW {
        let pid = imp_px_pid[w];
        if pid != 0 {
            syscall6(62, pid, 9, 0, 0, 0, 0);
            while syscall6(61, pid, bufaddr(imp_px_st), 0, 0, 0, 0) == wsub(0, 4) fuel 1048576 {
            }
            imp_px_pid[w] = 0;
        }
        w = w + 1;
    }
    pax_live = 0;
    imp_px_nk = 0;
    pax_cnt = 0;
    imp_pa_on = 0;
    return 0;
}

// Before the committer's next block: 1 when it is a window block.
fn pax_before() -> u64 {
    imp_pa_on = 0;
    if pax_w == 0 || pax_i >= pax_cnt {
        return 0;
    }
    imp_pa_on = 1;
    imp_pa_tab = pax_tab;
    imp_pa_hdr = pax_tab + PAX_HDR0;
    imp_pa_g = pax_g;
    imp_pa_cap = PAX_CAP;
    imp_pa_gen = pax_gen;
    imp_pa_n = 18446744073709551615;
    return 1;
}

// After it: the next window block, or the end of the window (also when the
// block never reached its transactions). 1 when no window is open.
fn pax_after() -> u64 {
    if imp_pa_on == 1 {
        imp_pa_on = 0;
        if imp_pa_n == 18446744073709551615 {
            pax_stop();
        } else {
            pax_g = pax_g + imp_pa_n;
            pax_i = pax_i + 1;
            if pax_i >= pax_cnt {
                pax_stop();
            }
        }
    }
    if pax_i >= pax_cnt {
        return 1;
    }
    return 0;
}

// Window block i decoded in place (the parse tables' block 0): its
// transaction count, or 2^64 - 1 when it does not decode.
fn pax_decode(i: u64) -> u64 {
    let p = pax_base + load64(pax_off + 16 * i);
    let len = load64(pax_off + 16 * i + 8);
    pn = 1;
    codec_err = 0;
    cap_full = 0;
    let e = dec_field(K_STRUCT, S_BLOCK, 0, p, p + len);
    if e != 0 || rd_end != p + len {
        return 18446744073709551615;
    }
    return pl[fld(0, B_TXS)];
}

// Worker w over cnt window blocks, PAX_SUB blocks at a time (phase 1 of a
// slice on every worker, then phase 2), so the committer's first record
// waits for one slice's senders, not the window's; exits without flushing
// anything.
const PAX_SUB = 32;
var pax_pos: u64;           // worker: bytes of its region used
var pax_bad: u64;           // worker: a block did not decode or open

fn pax_child(w: u64, cnt: u64) -> u64 {
    if_txquiet = 1;
    pax_pos = 0;
    pax_bad = 0;
    let g = 0;
    let i = 0;
    let s = 0;
    while i < cnt && pax_bad == 0 fuel 65536 {
        let e = i + PAX_SUB;
        if e > cnt {
            e = cnt;
        }
        let g1 = pax_p1(w, i, e, g);
        s = s + 1;
        store64(pax_tab + 8 * w, (pax_gen << 24) | s);
        let v = 0;
        let spins = 0;
        while v < pax_w fuel 18446744073709551615 {
            if load64(pax_tab + 8 * v) >= ((pax_gen << 24) | s) {
                v = v + 1;
            } else {
                spins = spins + 1;
                if spins > 4194304 {
                    syscall6(231, 0, 0, 0, 0, 0, 0);
                }
                syscall6(24, 0, 0, 0, 0, 0, 0);
            }
        }
        if pax_bad == 0 {
            pax_p2(w, i, e, g);
        }
        g = g1;
        i = e;
    }
    syscall6(231, 0, 0, 0, 0, 0, 0);
    return 0;
}

// Phase 1 of blocks [i, e) (transactions from g): the senders and owners of
// g % pax_w == w; the window transactions after block e - 1.
fn pax_p1(w: u64, i: u64, e: u64, g: u64) -> u64 {
    let hb = pax_tab + PAX_HDR0;
    let gen = pax_gen << 8;
    while i < e fuel 65536 {
        let n = pax_decode(i);
        if n == 18446744073709551615 {
            pax_bad = 1;
            return g;
        }
        let txs = fld(0, B_TXS);
        let k = 0;
        while k < n fuel IMP_MAX_TX {
            let gk = g + k;
            if gk < PAX_CAP && gk % pax_w == w {
                let h = hb + PX_HDR * gk;
                store64(h + 56, 0);
                let t = pv[txs] + k;
                if imp_is_system(t) == 1 {
                    store64(h + 24, 0);
                    store64(h, gen | 2);
                } else if recover_sender(t, h + 32) != IF_OK {
                    store64(h + 24, 0);
                    store64(h, gen | 3);
                } else {
                    store64(h + 24, 1 + load64(h + 32) % pax_w);
                }
            }
            k = k + 1;
        }
        g = g + n;
        i = i + 1;
    }
    return g;
}

// Phase 2 of blocks [i, e): this worker's senders, block by block over its
// own state.
fn pax_p2(w: u64, i: u64, e: u64, g: u64) -> u64 {
    let hb = pax_tab + PAX_HDR0;
    let reg = pax_tab + PAX_HDR0 + PX_HDR * PAX_CAP + w * PX_WREG;
    let gen = pax_gen << 8;
    while i < e fuel 65536 {
        let n = pax_decode(i);
        if n == 18446744073709551615 {
            pax_bad = 1;
            return 0;
        }
        let hdr = fld(0, 0);
        let txs = fld(0, B_TXS);
        let env = imp_block_env(hdr);
        if state_begin_block(imp_u(hdr, I_NUMBER), 0) != IF_OK {
            pax_bad = 1;
            return 0;
        }
        exec_block_begin(env);
        let k = 0;
        while k < n fuel IMP_MAX_TX {
            let gk = g + k;
            let h = hb + PX_HDR * gk;
            if gk < PAX_CAP && load64(h + 24) == w + 1 {
                let c0 = imp_px_us();
                mem_copy(pax_snd, h + 32, 20);
                let z = 20;
                while z < 32 fuel 12 {
                    store8(pax_snd + z, 0);
                    z = z + 1;
                }
                let len = 0;
                exec_par_sync();
                if PX_WREG - pax_pos > 65536 {
                    len = exec_par_run(pv[txs] + k, pax_snd, env, reg + pax_pos, PX_WREG - pax_pos);
                }
                if len == 0 {
                    store64(h, gen | 2);
                } else {
                    store64(h + 8, reg + pax_pos - pax_tab);
                    store64(h + 16, len);
                    store64(h + 56, (imp_px_us() - c0) << 32);
                    store64(h, gen | 1);
                    exec_par_commit(reg + pax_pos, env);
                    pax_pos = pax_pos + len;
                }
            }
            k = k + 1;
        }
        g = g + n;
        i = i + 1;
    }
    return 0;
}

// The summary's fields (with TL_PARX only).
fn pax_summary() -> u64 {
    if pax_w == 0 {
        return 0;
    }
    let s = bufaddr(pax_lbl);
    imp_px_put(s, 14);
    put_num(pax_gen);
    imp_px_put(s + 14, 14);
    put_num(pax_fork_us);
    imp_px_put(s + 28, 10);
    put_num(imp_px_rep);
    imp_px_put(s + 38, 10);
    put_num(imp_px_run);
    imp_px_put(s + 48, 14);
    put_num(imp_px_tw);
    imp_px_put(s + 62, 16);
    put_num(imp_px_tc);
    imp_px_put(s + 78, 15);
    put_num(imp_px_tl);
    return 0;
}

@legacy;
