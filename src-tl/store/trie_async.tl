// Asynchronous state roots: block N+1 executes while block N's root is
// computed on another core. Prefix ta_. Build after store/state.tl (it
// reads state.tl's dirty lists and applies records with st_delta_acct /
// st_delta_slot); follower builds without the full state link
// store/trie_async_stub.tl instead.
//
// ta_start() forks a root verifier from the executor, sharing the state so
// far copy on write (both start from the same tables and tries). The
// executor then never touches its tries: after each committed block,
// ta_ship(num, root32) moves that block's dirty account and slot records
// (state.tl st_da / st_ds: every record the block wrote, reverted writes
// included, with its value now) into a buffer as plain keys and values,
// clears their dirty marks, and writes the buffer down a pipe once it holds
// TA_FLUSH bytes, so the verifier takes many blocks per wakeup (a batch of
// K blocks, every one of them still checked). The verifier applies each
// block's records to its own copy (st_delta_*, which mark them dirty
// there), computes the state root with state.tl's incremental root (the
// same st_sync and batched hashing as a synchronous replay) and compares it
// with the block's header root, one block at a time, in order. Tries are
// canonical, so the verifier's root after block N depends only on the
// key/value set after N, which is the executor's. Its counts land in a
// shared page; ta_finish() flushes, waits for it and returns them
// (ta_checked, ta_bad, ta_first_bad). At the first bad root the verifier
// stops; the executor ignores SIGPIPE, so its later writes just fail.
//
// Message per block: number u64, accounts u64, slots u64, receipts bytes
// u64 (0: none), header state root 32; per account: address 32 (zero
// padded), exists u64, nonce u64, balance 32, code hash 32, config
// commitment 32, trie key 32; per slot: address 32, slot 32, value 32, trie
// key 32, the account's trie key's first 8 bytes; then, with the receipts
// staged (node/import.tl imp_rq), the header's receipts root 32 and logs
// bloom 256, the count u64, 0 u64, and node/import.tl's entries. The
// verifier checks the receipts after the block's state root: their trie
// root and the OR of their blooms (imp_rq_roots) against the header's, so
// the executor neither hashes nor blooms a receipt either.
// ta_canary (tests only): 1 flips a bit of a record in the message (the
// last slot value, or else the first account's balance, of the first block
// from the 5th shipped on that wrote any), 2 a bit of the 5th block's header
// root, 3 of its receipts root, 4 of its bloom; the verifier must report
// each as a bad block (bad 1 the state root, 2 the receipts root, 3 the
// bloom).

const TA_HDR = 64;
const TA_ACC = 176;
const TA_SLOT = 136;
const TA_CAP = 268435456;     // buffer (virtual; touched as used)
const TA_FLUSH = 262144;      // executor: write once this much is buffered
// TL_TA_HOLD=1: node/import.tl ta_hold
const TA_RQH = 304;           // receipts section head: receipts root, bloom, count, 0
var ta_rq_root: u64;          // executor, before ta_ship: the block header's receipts root
var ta_rq_bloom: u64;         // and its logs bloom (with node/import.tl imp_rq_on)

var ta_on: u64;
var ta_canary: u64;
var ta_fd: u64;
var ta_pid: u64;
var ta_buf: u64;
var ta_n: u64;
var ta_shm: u64;              // shared page: checked, bad, first bad
var ta_shipped: u64;
var ta_checked: u64;
var ta_bad: u64;
var ta_first_bad: u64;
var ta_tmp: u64;
var ta_wr_us: u64;            // executor: wall time in the pipe's write(2) (the verifier behind)
var ta_vbusy_us: u64;         // verifier: time applying records and checking roots (from its shared page)
var ta_vidle_us: u64;         // verifier: time waiting for the next block's bytes
// The receipts verifier (imp_rq_split, TL_DRCPT_SPLIT=1, the default): the
// receipts roots and blooms are checked by a second process of their own,
// fed through its own pipe, so the state verifier does state work only.
const TA_RHDR = 16;           // receipts message: number u64, bytes u64, then the receipts section
var ta_rsp: u64;              // 1: the receipts verifier runs
var ta_rfd: u64;
var ta_rpid: u64;
var ta_rbuf: u64;
var ta_rn: u64;
var ta_rshipped: u64;
var ta_rbusy_us: u64;         // receipts verifier: time checking (from the shared page)
var ta_pfa: u64;               // ta_apply's scratch

@trusted("raw write(2) loop of n bytes from a caller buffer at p") fn ta_write_all(fd: u64, p: u64, n: u64) -> u64 {
    let t0 = imp_now_us();
    if ta_rsp == 1 && fd == ta_rfd {
        cr_wk(CR_BLOCK, CR_RSLOT);
    } else {
        cr_wk(CR_BLOCK, CR_VSLOT);
    }
    while n > 0 fuel 1099511627776 {
        let r = syscall6(1, fd, p, n, 0, 0, 0);
        if r == wsub(0, 4) {
            r = 0;
        } else if slt(r, 0) == 1 {
            ta_wr_us = ta_wr_us + (imp_now_us() - t0);
            cr_resume();
            return 1;
        }
        p = p + r;
        n = n - r;
    }
    ta_wr_us = ta_wr_us + (imp_now_us() - t0);
    cr_resume();
    return 0;
}

// n bytes from fd at p; 0 when they all came, 1 at EOF or an error.
@trusted("raw read(2) loop of n bytes into a caller buffer at p") fn ta_read_all(fd: u64, p: u64, n: u64) -> u64 {
    cr_wk(CR_BLOCK, 0);
    while n > 0 fuel 1099511627776 {
        let r = syscall6(0, fd, p, n, 0, 0, 0);
        if r == wsub(0, 4) {
            r = 0;
        } else if slt(r, 0) == 1 || r == 0 {
            cr_resume();
            return 1;
        }
        p = p + r;
        n = n - r;
    }
    cr_resume();
    return 0;
}

// The receipts section at p (after a block's records): their trie root and
// the OR of their blooms against the header's; 0 when both match, 2 a bad
// receipts root, 3 a bad bloom. Uses ta_tmp (root) and ta_tmp + 128 (bloom).
@trusted("raw loads of the receipts section, bounded by the reader's TA_CAP check") fn ta_rq_check(p: u64) -> u64 {
    let root = ta_tmp;
    let bl = ta_tmp + 128;
    if imp_rq_roots(p + TA_RQH, load64(p + 288), root, bl) != 0 || st_eq(root, p, 32) == 0 {
        return 2;
    }
    if st_eq(bl, p + 32, 256) == 0 {
        return 3;
    }
    return 0;
}

// Blocks until the pipe has a byte or is closed (poll(2), no timeout); 1 on
// an error.
@trusted("poll(2) on the verifier's pipe with a scratch pollfd in ta_tmp") fn ta_await() -> u64 {
    let pfd = ta_tmp + 96;
    // fd, events POLLIN, revents 0
    store64(pfd, ta_fd | (1 << 32));
    let r = syscall6(7, pfd, 1, 4294967295, 0, 0, 0);
    while r == wsub(0, 4) fuel 1048576 {
        r = syscall6(7, pfd, 1, 4294967295, 0, 0, 0);
    }
    if slt(r, 0) == 1 {
        return 1;
    }
    return 0;
}

// The verifier: reads blocks until EOF, checks each one's root; exits.
@trusted("verifier child: raw loads of records read into ta_buf, bounded by TA_CAP before the read; shared-page stores; exits") fn ta_verify() -> u64 {
    // the helpers fork once the first block is in the pipe, so they inherit
    // the CPUs the executor pinned the verifier to after ta_start
    // (exec/par_ahead.tl pax_dpin)
    if ta_nw > 1 && ta_await() == 0 && pv_setup() == 0 {
        pv_verify();
    }
    ta_nw = 1;
    let root = ta_tmp;
    let want = ta_tmp + 64;
    let t0 = pv_now();
    while ta_read_all(ta_fd, ta_buf, TA_HDR) == 0 fuel 1099511627776 {
        let num = load64(ta_buf);
        let na = load64(ta_buf + 8);
        let ns = load64(ta_buf + 16);
        let rq = load64(ta_buf + 24);
        st_cp32(want, ta_buf + 32);
        if na > TA_CAP / TA_ACC || ns > TA_CAP / TA_SLOT || rq > TA_CAP || TA_ACC * na + TA_SLOT * ns + rq > TA_CAP || (rq != 0 && rq < TA_RQH) {
            exit(46);
        }
        if ta_read_all(ta_fd, ta_buf, TA_ACC * na + TA_SLOT * ns + rq) == 1 {
            exit(46);
        }
        cr_ev(CR_VAPPLY, num);
        let t1 = pv_now();
        ta_apply(ta_buf, na, ns, 0);
        ta_idle_us = ta_idle_us + t1 - t0;
        cr_ev(CR_VROOT, num);
        cr_slowdown();
        state_root(root);
        t0 = pv_now();
        ta_root_us = ta_root_us + t0 - t1;
        if t0 - t1 > ta_max_us {
            ta_max_us = t0 - t1;
        }
        if st_eq(root, want, 32) == 0 {
            store64(ta_shm + 8, 1);
            store64(ta_shm + 16, num);
            pv_stats();
            exit(45);
        }
        if rq != 0 {
            // the receipts (bad 2: their root, 3: the bloom), checked
            // after the state root so a bad one counts its block unchecked
            let rb = ta_rq_check(ta_buf + TA_ACC * na + TA_SLOT * ns);
            if rb != 0 {
                store64(ta_shm + 8, rb);
                store64(ta_shm + 16, num);
                pv_stats();
                exit(45);
            }
        }
        store64(ta_shm, load64(ta_shm) + 1);
    }
    pv_stats();
    exit(0);
    return 0;
}

// The receipts verifier's loop (child): each block's receipts root and
// bloom against its header's, in order; at the first bad one its code (2
// the root, 3 the bloom) and block go to the shared page (offsets 40, 48)
// and it stops; checked blocks at 56, busy microseconds at 64.
@trusted("receipts verifier child: raw loads of messages read into ta_rbuf, bounded by TA_CAP before the read; shared-page stores; exits") fn ta_rverify() -> u64 {
    let root = ta_tmp;
    let bl = ta_tmp + 128;
    while ta_read_all(ta_rfd, ta_rbuf, TA_RHDR) == 0 fuel 1099511627776 {
        let num = load64(ta_rbuf);
        let rq = load64(ta_rbuf + 8);
        if rq > TA_CAP || rq < TA_RQH {
            exit(46);
        }
        if ta_read_all(ta_rfd, ta_rbuf, rq) == 1 {
            exit(46);
        }
        cr_ev(CR_RWORK, num);
        let t1 = imp_now_us();
        let p = ta_rbuf;
        if imp_rq_roots(p + TA_RQH, load64(p + 288), root, bl) != 0 || st_eq(root, p, 32) == 0 {
            store64(ta_shm + 40, 2);
            store64(ta_shm + 48, num);
            exit(45);
        }
        if st_eq(bl, p + 32, 256) == 0 {
            store64(ta_shm + 40, 3);
            store64(ta_shm + 48, num);
            exit(45);
        }
        store64(ta_shm + 64, load64(ta_shm + 64) + (imp_now_us() - t1));
        store64(ta_shm + 56, load64(ta_shm + 56) + 1);
    }
    cr_ev(CR_END, 0);
    exit(0);
    return 0;
}

// Forks the verifier (call with no block open, after flush()); 1 when the
// pipe or fork failed (nothing changed: roots stay synchronous).
@trusted("mmap of ta_buf and the shared page, sigaction, pipe2, fork; the child runs ta_verify and exits") fn ta_start() -> u64 {
    if ta_on == 1 {
        return 0;
    }
    if ta_buf == 0 {
        ta_buf = mmap(TA_CAP);
        ta_tmp = arena_alloc(384);
        // TL_ROOTCOPY (default 1): the root processes copy the trie nodes
        // they change instead of writing the pages they share (store/
        // mpt_mem.tl mm_cow_mark); 0 writes them in place
        let eb = mmap(TA_ENVCAP);
        let en = pax_env_read(eb, TA_ENVCAP);
        ta_rcopy = pax_getenv(eb, en, bufaddr(ta_k_rc), 12, 1);
        // TL_PROOT (default 0): pipelined roots, K blocks deep (1: 64)
        ta_pr = pax_getenv(eb, en, bufaddr(ta_k_pr), 9, 0);
        if ta_pr == 1 {
            ta_pr = 64;
        }
        if ta_pr > PR_MAXK {
            ta_pr = PR_MAXK;
        }
        pv_ts = ta_tmp + 96;
        // MAP_SHARED | MAP_ANONYMOUS
        let m = syscall6(9, 0, 4096, 3, 0x21, wsub(0, 1), 0);
        if slt(m, 0) == 1 {
            return 1;
        }
        ta_shm = m;
    }
    let z = 0;
    while z < 112 fuel 14 {
        store64(ta_shm + z, 0);
        z = z + 8;
    }
    ta_wr_us = 0;
    if ta_pr != 0 {
        return pr_start();
    }
    // SIGPIPE ignored: a verifier that stopped makes writes fail, not kill
    let act = ta_tmp;
    store64(act, 1);
    store64(act + 8, 0);
    store64(act + 16, 0);
    store64(act + 24, 0);
    syscall6(13, 13, act, 0, 8, 0, 0);
    let fds = ta_tmp + 64;
    store64(fds, 0);
    // pipe2(O_CLOEXEC)
    if syscall6(293, fds, 0x80000, 0, 0, 0, 0) != 0 {
        return 1;
    }
    let rfd = load64(fds) & 0xffffffff;
    let wfd = load64(fds) >> 32;
    // F_SETPIPE_SZ 1 MiB (best effort: the default 64 KiB also works)
    syscall6(72, wfd, 1031, 1048576, 0, 0, 0);
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if slt(pid, 0) == 1 {
        syscall6(3, rfd, 0, 0, 0, 0, 0);
        syscall6(3, wfd, 0, 0, 0, 0, 0);
        return 1;
    }
    if pid == 0 {
        cr_self(CR_VSLOT);
        syscall6(3, wfd, 0, 0, 0, 0, 0);
        ta_fd = rfd;
        if ta_rcopy == 1 {
            mm_cow_mark();
        }
        ta_verify();
    }
    syscall6(3, rfd, 0, 0, 0, 0, 0);
    ta_fd = wfd;
    ta_pid = pid;
    ta_n = 0;
    ta_shipped = 0;
    ta_rsp = 0;
    ta_rpid = 0;
    ta_rn = 0;
    ta_rshipped = 0;
    ta_on = 1;
    if imp_rq_split == 1 && imp_rq_dis != 0 {
        // the receipts verifier: forked after the state verifier, so only it
        // holds the state pipe's write end, which it closes
        if ta_rbuf == 0 {
            ta_rbuf = mmap(TA_CAP);
        }
        store64(fds, 0);
        if syscall6(293, fds, 0x80000, 0, 0, 0, 0) == 0 {
            let rr = load64(fds) & 0xffffffff;
            let rw = load64(fds) >> 32;
            syscall6(72, rw, 1031, 1048576, 0, 0, 0);
            let rp = syscall6(57, 0, 0, 0, 0, 0, 0);
            if rp == 0 {
                cr_self(CR_RSLOT);
                syscall6(3, rw, 0, 0, 0, 0, 0);
                syscall6(3, ta_fd, 0, 0, 0, 0, 0);
                ta_rfd = rr;
                ta_rverify();
            }
            syscall6(3, rr, 0, 0, 0, 0, 0);
            if slt(rp, 0) == 1 {
                syscall6(3, rw, 0, 0, 0, 0, 0);
            } else {
                ta_rfd = rw;
                ta_rpid = rp;
                ta_rsp = 1;
            }
        }
    }
    return 0;
}

@total fn ta_flush() -> u64 {
    if ta_n > 0 {
        ta_write_all(ta_fd, ta_buf, ta_n);
        ta_n = 0;
    }
    if ta_rn > 0 {
        ta_write_all(ta_rfd, ta_rbuf, ta_rn);
        ta_rn = 0;
    }
    return 0;
}

// After a committed block (executor): its dirty records to the verifier,
// with the header's state root root32, and its staged receipts with
// ta_rq_root and ta_rq_bloom; clears the dirty lists and the staging.
@trusted("raw stores of dirty records into ta_buf; halts (exit 83) past TA_CAP") fn ta_ship(num: u64, root32: u64) -> u64 {
    let crs = cr_ev(CR_SHIP, 0);
    // the block's staged receipts (node/import.tl imp_rq_on): the header's
    // receipts root and bloom, the count, the entries
    let rq = 0;
    if imp_rq_on == 1 {
        rq = TA_RQH + imp_rq_n;
    }
    // with the receipts verifier the state message carries no receipts
    let rqs = rq;
    if ta_rsp == 1 {
        rqs = 0;
        if TA_RHDR + rq > TA_CAP {
            exit(83);
        }
        if ta_rn + TA_RHDR + rq > TA_CAP {
            ta_flush();
        }
    }
    let need = TA_HDR + TA_ACC * st_dan + TA_SLOT * st_dsn + rqs;
    if need > TA_CAP {
        exit(83);
    }
    let h = 0;
    if ta_pr != 0 {
        h = pr_reserve(need);
        if h == 0 {
            ta_drop();
            cr_back(crs);
            return 0;
        }
    } else {
        if ta_n + need > TA_CAP {
            ta_flush();
        }
        h = ta_buf + ta_n;
    }
    store64(h, num);
    store64(h + 8, st_dan);
    store64(h + 16, st_dsn);
    store64(h + 24, rqs);
    st_cp32(h + 32, root32);
    let p = h + TA_HDR;
    let i = 0;
    while i < st_dan fuel 1099511627776 {
        let a = load64(st_da + 8 * i);
        store64(a + ST_A_DIRTY, 0);
        st_cp32(p, a + ST_A_ADDR);
        store64(p + 32, load64(a + ST_A_EXISTS));
        store64(p + 40, load64(a + ST_A_NONCE));
        st_cp32(p + 48, a + ST_A_BAL);
        st_cp32(p + 80, a + ST_A_CH);
        st_cp32(p + 112, a + ST_A_CC);
        st_cp32(p + 144, a + ST_A_HKEY);
        p = p + TA_ACC;
        i = i + 1;
    }
    i = 0;
    while i < st_dsn fuel 1099511627776 {
        let s = load64(st_ds + 8 * i);
        store64(s + ST_S_DIRTY, 0);
        st_cp32(p, load64(s + ST_S_ACCT) + ST_A_ADDR);
        st_cp32(p + 32, s + ST_S_RAW);
        st_cp32(p + 64, s + ST_S_VAL);
        st_cp32(p + 96, s + ST_S_HSLOT);
        store64(p + 128, load64(load64(s + ST_S_ACCT) + ST_A_HKEY));
        p = p + TA_SLOT;
        i = i + 1;
    }
    ta_shipped = ta_shipped + 1;
    if ta_canary == 2 && ta_shipped == 5 {
        store8(h + 32, load8(h + 32) ^ 1);
    }
    if ta_canary == 1 && ta_shipped >= 5 && st_dsn + st_dan > 0 {
        ta_canary = 0;
        if st_dsn > 0 {
            store8(p - TA_SLOT + 95, load8(p - TA_SLOT + 95) ^ 1);
        } else {
            store8(h + TA_HDR + 79, load8(h + TA_HDR + 79) ^ 1);
        }
    }
    if rq != 0 {
        let q = p;
        if ta_rsp == 1 {
            let rh = ta_rbuf + ta_rn;
            store64(rh, num);
            store64(rh + 8, rq);
            q = rh + TA_RHDR;
        }
        st_cp32(q, ta_rq_root);
        mem_copy(q + 32, ta_rq_bloom, 256);
        store64(q + 288, imp_rq_cnt);
        store64(q + 296, 0);
        mem_copy(q + TA_RQH, imp_rq_buf, imp_rq_n);
        if ta_canary == 3 && ta_shipped == 5 {
            store8(q, load8(q) ^ 1);
        }
        if ta_canary == 4 && ta_shipped == 5 {
            store8(q + 33, load8(q + 33) ^ 1);
        }
        if ta_rsp == 1 {
            ta_rn = ta_rn + TA_RHDR + rq;
            ta_rshipped = ta_rshipped + 1;
        } else {
            p = p + rq;
        }
        imp_rq_n = 0;
        imp_rq_cnt = 0;
    }
    st_dan = 0;
    st_dsn = 0;
    if ta_pr != 0 {
        pr_publish(need);
        cr_back(crs);
        return 0;
    }
    ta_n = p - ta_buf;
    if ta_hold == 0 && (ta_n >= TA_FLUSH || ta_rn >= TA_FLUSH) {
        ta_flush();
    }
    cr_back(crs);
    return 0;
}

// The end (executor): the rest to the verifier, then its counts; returns
// ta_bad, 0 when every shipped block's root was checked and matched.
@trusted("close and wait4 on the verifier, raw loads of the shared page") fn ta_finish() -> u64 {
    if ta_on == 0 {
        return 0;
    }
    if ta_pr != 0 {
        return pr_finish();
    }
    let tf = imp_now_us();
    ta_flush();
    syscall6(3, ta_fd, 0, 0, 0, 0, 0);
    if ta_rsp == 1 {
        syscall6(3, ta_rfd, 0, 0, 0, 0, 0);
    }
    let st = ta_tmp;
    store64(st, 0);
    cr_wk(CR_BLOCK, CR_VSLOT);
    let r = syscall6(61, ta_pid, st, 0, 0, 0, 0);
    while r == wsub(0, 4) fuel 1048576 {
        r = syscall6(61, ta_pid, st, 0, 0, 0, 0);
    }
    let st2 = ta_tmp + 8;
    store64(st2, 0);
    if ta_rsp == 1 {
        cr_wk(CR_BLOCK, CR_RSLOT);
        r = syscall6(61, ta_rpid, st2, 0, 0, 0, 0);
        while r == wsub(0, 4) fuel 1048576 {
            r = syscall6(61, ta_rpid, st2, 0, 0, 0, 0);
        }
    }
    cr_resume();
    ta_fin_us = imp_now_us() - tf;
    ta_on = 0;
    imp_rq = 0;
    ta_checked = load64(ta_shm);
    ta_bad = load64(ta_shm + 8);
    ta_first_bad = load64(ta_shm + 16);
    ta_root_us = load64(ta_shm + 72);
    ta_idle_us = load64(ta_shm + 80);
    ta_max_us = load64(ta_shm + 88);
    ta_nw = load64(ta_shm + 96);
    ta_nbig = load64(ta_shm + 104);
    ta_vbusy_us = ta_root_us;
    ta_vidle_us = ta_idle_us;
    if ta_bad == 0 && (ta_checked != ta_shipped || (load64(st) & 65535) != 0) {
        ta_bad = 1;
    }
    if ta_rsp == 1 {
        // merged as one verifier would have: the first bad block of either,
        // and checked counts the blocks before it (a block shipped without
        // receipts counts as checked by the receipts verifier)
        ta_rsp = 0;
        let rb = load64(ta_shm + 40);
        let rf = load64(ta_shm + 48);
        let rc = load64(ta_shm + 56) + (ta_shipped - ta_rshipped);
        ta_rbusy_us = load64(ta_shm + 64);
        if rb != 0 && (ta_bad == 0 || rf < ta_first_bad) {
            ta_bad = rb;
            ta_first_bad = rf;
        }
        if ta_bad == 0 && (rc != ta_shipped || (load64(st2) & 65535) != 0) {
            ta_bad = 2;
        }
        if rc < ta_checked {
            ta_checked = rc;
        }
    }
    return ta_bad;
}

// A block's na account and ns slot records at p0 into this process's tables
// (st_delta_*), 64 at a time: first the table cells their keys hash to and
// then the records in those cells are asked for (prefetches: mpt_mem.tl's
// mm_pf_code stub, 4 lines each), so the probes' misses overlap; the
// tables end the same as applying them one by one. With part 1 (a split
// root's process) only this process's records: an account record whose
// key's first nibble it owns, a slot record whose subtrie it owns (a big
// account's (account, slot nibble) child, or else the account's), and for
// any other slot of an account it owns, only the account's dirty mark (its
// leaf takes the new storage root). Slot records carry their trie key, so
// a new record is not hashed again. Exits 47 on a full slab.
const TA_PFB = 64;
@trusted("raw loads of the message records (bounded by the reader) and of table cells; prefetch calls") fn ta_apply(p0: u64, na: u64, ns: u64, part: u64) -> u64 {
    if ta_pfa == 0 {
        ta_pfa = mmap(16 * TA_PFB + 64);
    }
    let i = 0;
    while i < na fuel 1099511627776 {
        let e = i + TA_PFB;
        if e > na {
            e = na;
        }
        let j = i;
        while j < e fuel TA_PFB {
            let p = p0 + TA_ACC * j;
            let h = 0;
            if part == 0 || pv_own_acct(load8(p + 144) >> 4) == pv_w {
                h = (st_hidx(p, 32) & (st_acap - 1)) + 1;
                if mm_pf_code != 0 {
                    call2(mm_pf_code, st_atab + 8 * (h - 1), 0);
                }
            }
            store64(ta_pfa + 8 * (j - i), h);
            j = j + 1;
        }
        if mm_pf_code != 0 {
            j = i;
            while j < e fuel TA_PFB {
                let h = load64(ta_pfa + 8 * (j - i));
                if h != 0 {
                    let r = load64(st_atab + 8 * (h - 1));
                    if r != 0 {
                        call2(mm_pf_code, r, 0);
                    }
                }
                j = j + 1;
            }
        }
        j = i;
        while j < e fuel TA_PFB {
            let p = p0 + TA_ACC * j;
            if load64(ta_pfa + 8 * (j - i)) != 0 {
                if st_delta_acct(p, load64(p + 32), load64(p + 40), p + 48, p + 80, p + 112) == 0 {
                    exit(47);
                }
            }
            j = j + 1;
        }
        i = e;
    }
    let s0 = p0 + TA_ACC * na;
    let k = ta_pfa + 8 * TA_PFB;
    i = 0;
    while i < ns fuel 1099511627776 {
        let e = i + TA_PFB;
        if e > ns {
            e = ns;
        }
        // the account records first (consecutive slots mostly share one):
        // the record to apply the slot to, or the account to mark (its
        // address word | 1), or 0
        let j = i;
        while j < e fuel TA_PFB {
            let p = s0 + TA_SLOT * j;
            let x = 0;
            if part == 0 {
                x = st_amk(p);
                if x == ST_FULL {
                    exit(47);
                }
            } else {
                let own_a = 0;
                let a = 0;
                if pv_own_acct(load8(p + 128) >> 4) == pv_w {
                    own_a = 1;
                    a = st_amk(p);
                    if a == ST_FULL {
                        exit(47);
                    }
                } else {
                    a = pv_big_rec(p);
                }
                let own_s = own_a;
                if a != 0 {
                    let bi = pv_big(a);
                    if bi != 0 {
                        own_s = 0;
                        if pv_own_big(bi - 1, load8(p + 96) >> 4) == pv_w {
                            own_s = 1;
                        }
                    }
                }
                if own_s == 1 && a != 0 {
                    x = a;
                } else if own_a == 1 {
                    x = a | 1;
                }
            }
            store64(ta_pfa + 8 * (j - i), x);
            j = j + 1;
        }
        if mm_pf_code != 0 {
            j = i;
            while j < e fuel TA_PFB {
                let x = load64(ta_pfa + 8 * (j - i));
                let h = 0;
                if x != 0 && (x & 1) == 0 {
                    store64(k, x);
                    st_cp32(k + 8, s0 + TA_SLOT * j + 32);
                    h = (st_hidx(k, 40) & (st_scap - 1)) + 1;
                    call2(mm_pf_code, st_stab + 8 * (h - 1), 0);
                }
                store64(ta_pfa + 8 * (TA_PFB + 8 + j - i), h);
                j = j + 1;
            }
            j = i;
            while j < e fuel TA_PFB {
                let h = load64(ta_pfa + 8 * (TA_PFB + 8 + j - i));
                if h != 0 {
                    let r = load64(st_stab + 8 * (h - 1));
                    if r != 0 {
                        call2(mm_pf_code, r, 0);
                    }
                }
                j = j + 1;
            }
        }
        j = i;
        while j < e fuel TA_PFB {
            let p = s0 + TA_SLOT * j;
            let x = load64(ta_pfa + 8 * (j - i));
            if x != 0 && (x & 1) == 0 {
                if st_delta_slot_h(x, p + 32, p + 96, p + 64) == 0 {
                    exit(47);
                }
            } else if x != 0 {
                st_dirty_a(x - 1);
            }
            j = j + 1;
        }
        i = e;
    }
    return 0;
}

// --- parallel roots: "D <canary> <workers>" ---------------------------------
// With ta_nw > 1 the verifier computes each root with ta_nw processes (it and
// ta_nw - 1 helpers it forks, each a copy on write of its state with the
// clean tries of ta_start): the account trie's root is a branch, and so is
// the storage root of every "big" account (one whose storage root is a
// branch with 16 members when the verifier starts); the subtries under
// those branches are split between the processes by the first nibble of
// their keys, so each process inserts and hashes only its subtries and the
// branches above them are encoded from the shared table of their children's
// references. Per block, every process applies the block's records it
// needs (ta_apply: its accounts and its subtries' slots) from the shared
// message, then
//   S: each dirty slot of a big account goes into child g (its key's first
//      nibble) of that account's storage root in process pv_own_big(b, g),
//      which hashes its touched children and publishes their references;
//      the slots of any other account go into its storage trie in the
//      account's owner (pv_own_acct: the account key's first nibble);
//   A: (after every process did S) each dirty account goes into child G of
//      the account trie's root in its owner, with its storage root from the
//      shared references (big) or its own trie; the owner hashes its touched
//      children and publishes their references;
// and the verifier hashes the account root branch from the 16 references.
// Tries are canonical, so this is the root of the same key/value set, as
// long as each split root keeps two or more members (a block that leaves a
// split root with fewer is reported bad, never passed: pv_fail). A process
// waits on the others' progress words (each written by one process only),
// yielding, and a helper dies with the verifier (PR_SET_PDEATHSIG).
const PV_MAXW = 64;
const PV_BIGCAP = 65536;
const PV_REF = 48;            // a reference: length word, then its bytes
const PV_SEQ = 0;             // shared page words
const PV_QUIT = 8;
const PV_FAIL = 16;
const PV_DS = 64;             // + 64 w: phase S done through block seq
const PV_DA = 4160;           // + 64 w: phase A done through block seq
const PV_AREF = 8256;         // 2 x 16 account root children references (by block parity)
const PV_BREF = 9792;         // 2 x PV_BIGCAP x 16 storage root children references
const PV_BSZ = 131072;        // pv_bset cells (a power of two, 2 x PV_BIGCAP)

var ta_rcopy: u64;            // TL_ROOTCOPY (ta_start): path copying in the root processes
var ta_k_rc: [u8; 16] = "TL_ROOTCOPY=";
const TA_ENVCAP = 1048576;
var ta_nw: u64;               // root processes (D's second number; 0, 1: one)
var ta_minc: u64;             // members a storage root needs to be split (D's third; default 16)
var pv_w: u64;                // this process's index (0: the verifier)
var pv_shm: u64;
var pv_msg: u64;              // the block message, shared
@capacity(PV_BIGCAP, drop) var pv_nbig: u64;
var pv_bidx: u64;             // a word per account record: its big index + 1
var pv_broot: u64;            // 8 per big index: its account record
var pv_tch: u64;              // 16 per big index + 16: touched children (this process)
var pv_tl: u64;               // touched (big index, nibble) list: 8 each
var pv_tn: u64;
var pv_pl: [u64; 2];          // the previous block's touched lists: phase S, phase A
var pv_pn: [u64; 2];
var pv_bset: u64;             // big accounts by their trie key's first 8 bytes: key, big index + 1
var pv_al: u64;               // phase A: this process's big accounts, after the barrier
var pv_an: u64;
var pv_ol: u64;               // this process's records of a phase: 8 each
var pv_pid: [u64; 64];
var pv_seqn: u64;
var pv_scr: u64;              // 2048 bytes of encoding scratch
var ta_root_us: u64;          // verifier: busy, idle (pipe), worst block
var ta_idle_us: u64;
var ta_max_us: u64;
var ta_nbig: u64;              // executor: the verifier's pv_nbig
var pv_ts: u64;

@trusted("clock_gettime(CLOCK_MONOTONIC) into a scratch word pair") fn pv_now() -> u64 {
    syscall6(228, 1, pv_ts, 0, 0, 0, 0);
    return load64(pv_ts) * 1000000 + load64(pv_ts + 8) / 1000;
}

// Waits for a progress word: yields for up to 300 us, then sleeps 20 us
// between looks; the verifier gives up when a helper exited (exit 48).
@trusted("raw loads of shared progress words, sched_yield, nanosleep, wait4 WNOHANG on helpers") fn pv_wait(p: u64, want: u64) -> u64 {
    let i = 0;
    let t0 = 0;
    let spin = 1;
    let crto = CR_VSLOT;
    if p != pv_shm + PV_SEQ {
        crto = CR_VSLOT + pv_crw;
    }
    while load64(p) < want fuel 18446744073709551615 {
        i = i + 1;
        if spin == 1 {
            cr_wk(CR_SPIN, crto);
        } else {
            cr_wk(CR_SLEEP, crto);
        }
        if spin == 1 && (i & 15) == 0 {
            // yield for up to 300 us (blocks of a batch follow within
            // microseconds), then sleep between looks
            let t = pv_now();
            if t0 == 0 {
                t0 = t;
            } else if t - t0 > 300 {
                spin = 0;
            }
        }
        if spin == 1 {
            syscall6(24, 0, 0, 0, 0, 0, 0);
        } else {
            store64(pv_ts, 0);
            store64(pv_ts + 8, 20000);
            syscall6(35, pv_ts, 0, 0, 0, 0, 0);
        }
        if pv_w == 0 && (i & 255) == 0 {
            let w = 1;
            while w < ta_nw fuel PV_MAXW {
                if syscall6(61, pv_pid[w], 0, 1, 0, 0, 0) != 0 {
                    exit(48);
                }
                w = w + 1;
            }
        }
        if pv_w != 0 && load64(pv_shm + PV_QUIT) == 1 {
            cr_ev(CR_END, 0);
            exit(0);
        }
    }
    cr_resume();
    return 0;
}

// the process pv_wait_all waits on (the tracer's wait target)
var pv_crw: u64;

@trusted("raw loads of the shared progress words of every process") fn pv_wait_all(off: u64, want: u64) -> u64 {
    let w = 0;
    while w < ta_nw fuel PV_MAXW {
        pv_crw = w;
        pv_wait(pv_shm + off + 64 * w, want);
        w = w + 1;
    }
    return 0;
}

@trusted("modulo by ta_nw, at least 2 once the helpers run (pv_setup)") fn pv_own_acct(g: u64) -> u64 {
    return g % ta_nw;
}

@trusted("modulo by ta_nw, at least 2 once the helpers run (pv_setup)") fn pv_own_big(b: u64, g: u64) -> u64 {
    return (g + 16 * b) % ta_nw;
}

// Account record a's big index + 1 (0: not big).
@trusted("raw load of the per-record big index table") fn pv_big(a: u64) -> u64 {
    return load64(pv_bidx + 8 * ((a - st_aslab) / ST_A_SIZE));
}

// The reference of node n (clean) into the shared entry at e.
@trusted("raw stores of a cached node reference into a shared table entry") fn pv_pub(e: u64, n: u64) -> u64 {
    if n == 0 {
        store64(e, 0);
        return 0;
    }
    let rl = mm_w(n, MM_RL);
    rlp_copy(e + 8, n + 8 * MM_REF, rl);
    store64(e, rl);
    return 0;
}

// keccak of the branch whose 16 children's references are at refs (no
// value) into out; 1 when fewer than two are present (not canonical).
@trusted("raw loads of shared references, encoding into pv_scr") fn pv_branch(refs: u64, out: u64) -> u64 {
    let pay = pv_scr + 8;
    let p = pay;
    let cnt = 0;
    let i = 0;
    while i < 16 fuel 16 {
        let e = refs + PV_REF * i;
        let rl = load64(e);
        if rl == 0 {
            store8(p, 0x80);
            p = p + 1;
        } else {
            p = p + rlp_copy(p, e + 8, rl);
            cnt = cnt + 1;
        }
        i = i + 1;
    }
    store8(p, 0x80);
    p = p + 1;
    let enc = pv_scr + 1024;
    let l = mpt_wrap(enc, pay, p - pay);
    st_keccak256(enc, l, out);
    if cnt < 2 {
        return 1;
    }
    return 0;
}

// The value encoding of slot record s at v; its length (0: deleted).
@trusted("rlp encoding of a slot record value into a caller buffer of 33 bytes") fn pv_slot_val(s: u64, v: u64) -> u64 {
    let w = rlp_put_uint_be_s(v, 33, 0, s + ST_S_VAL, 32);
    if w == 1 && load8(v) == 0x80 {
        w = 0;
    }
    return w;
}

// Key nibbles k (64) of value v[0..vl) into child g of branch b (vl 0
// deletes); the child's new subtrie replaces it in b.
@trusted("mpt_mem insert or delete under child g of branch b, a node of the pool") fn pv_put_child(b: u64, g: u64, k: u64, v: u64, vl: u64) -> u64 {
    let c = mm_w(b, MM_CH + g);
    if vl == 0 {
        c = mm_del(c, k, 64, 1);
    } else {
        c = mm_ins(c, k, 64, 1, v, vl);
    }
    mm_set(b, MM_CH + g, c);
    return 0;
}

// Marks (big index bi - 1 or 16 for the account trie: PV_BIGCAP, g)
// touched once.
@trusted("raw byte flags and list entries of this process's touched children") fn pv_touch(bi: u64, g: u64) -> u64 {
    let f = pv_tch + 16 * bi + g;
    if load8(f) == 0 {
        store8(f, 1);
        store64(pv_tl + 8 * pv_tn, bi * 16 + g);
        pv_tn = pv_tn + 1;
    }
    return 0;
}

// The reference entry of child x (big index * 16 + nibble, or PV_BIGCAP *
// 16 + nibble: the account trie's) for block parity par.
@trusted("offsets into the shared reference tables") fn pv_ref(par: u64, x: u64) -> u64 {
    if x / 16 < PV_BIGCAP {
        return pv_shm + PV_BREF + PV_REF * (16 * PV_BIGCAP * par + x);
    }
    return pv_shm + PV_AREF + PV_REF * (16 * par + x % 16);
}

// Child x's node in this process (see pv_ref).
@trusted("raw loads of a big account's storage root node") fn pv_child(x: u64) -> u64 {
    let bi = x / 16;
    let b = st_atrie;
    if bi < PV_BIGCAP {
        b = load64(load64(pv_broot + 8 * bi) + ST_A_SNODE);
    }
    return mm_w(b, MM_CH + x % 16);
}

// Flushes the touched children together and publishes their references
// into the tables of block parity par; list li (0: phase S, 1: phase A)
// keeps them for the next block, which publishes them again into the
// other parity's tables if it does not touch them itself: so each parity's
// tables hold every child's reference as of its last block. A block's
// tables are read until the next block's phase S barrier at most, and the
// block after it writes them again only after that barrier.
@trusted("raw loads of the touched lists; shared reference stores") fn pv_flush_touched(par: u64, li: u64) -> u64 {
    mm_flush_begin();
    let i = 0;
    while i < pv_tn fuel 1099511627776 {
        mm_flush_add(pv_child(load64(pv_tl + 8 * i)));
        i = i + 1;
    }
    mm_flush_run();
    i = 0;
    while i < pv_tn fuel 1099511627776 {
        let x = load64(pv_tl + 8 * i);
        pv_pub(pv_ref(par, x), pv_child(x));
        i = i + 1;
    }
    // the previous block's children this block did not touch (still
    // clean, hashed then)
    let pl = pv_pl[li];
    i = 0;
    while i < pv_pn[li] fuel 1099511627776 {
        let x = load64(pl + 8 * i);
        if load8(pv_tch + x) == 0 {
            pv_pub(pv_ref(par, x), pv_child(x));
        }
        i = i + 1;
    }
    i = 0;
    while i < pv_tn fuel 1099511627776 {
        store8(pv_tch + load64(pv_tl + 8 * i), 0);
        i = i + 1;
    }
    // this block's list becomes the previous one
    pv_pl[li] = pv_tl;
    pv_pn[li] = pv_tn;
    pv_tl = pl;
    pv_tn = 0;
    return 0;
}

// Big accounts by trie key prefix (pv_setup): k8 the key's first 8 bytes,
// v its big index + 1; a prefix two big accounts share is marked ambiguous
// (PV_BAMB), and lookups of it fall back to the account table.
const PV_BAMB = 4294967295;
@trusted("raw loads and stores of pv_bset cells, probed within its PV_BSZ cells") fn pv_bput(k8: u64, v: u64) -> u64 {
    let h = k8 & (PV_BSZ - 1);
    let n = 0;
    while n < PV_BSZ fuel PV_BSZ {
        let c = pv_bset + 16 * h;
        if load64(c + 8) == 0 {
            store64(c, k8);
            store64(c + 8, v);
            return 0;
        }
        if load64(c) == k8 {
            store64(c + 8, PV_BAMB);
            return 0;
        }
        h = (h + 1) & (PV_BSZ - 1);
        n = n + 1;
    }
    return 0;
}

@trusted("raw loads of pv_bset cells, probed within its PV_BSZ cells") fn pv_bget(k8: u64) -> u64 {
    let h = k8 & (PV_BSZ - 1);
    let n = 0;
    while n < PV_BSZ fuel PV_BSZ {
        let c = pv_bset + 16 * h;
        let v = load64(c + 8);
        if v == 0 {
            return 0;
        }
        if load64(c) == k8 {
            return v;
        }
        h = (h + 1) & (PV_BSZ - 1);
        n = n + 1;
    }
    return 0;
}

// For a slot record at p of an account another process owns: the
// account's record when it is big (its storage is split, so this process
// may own the slot), else 0, without probing the account table (the
// record carries the account's trie key prefix at p + 128).
@trusted("raw loads of a message slot record and of a big account's record") fn pv_big_rec(p: u64) -> u64 {
    let v = pv_bget(load64(p + 128));
    if v == 0 {
        return 0;
    }
    if v == PV_BAMB {
        return st_aget(p);
    }
    let a = load64(pv_broot + 8 * (v - 1));
    if st_eq(a + ST_A_ADDR, p, 32) == 1 {
        return a;
    }
    return 0;
}

// Phase S of this process: its slots of the dirty list.
@trusted("raw loads of the dirty slot list and records") fn pv_phase_s(par: u64) -> u64 {
    let v = pv_scr + 512;
    let ds = st_sync_order(st_ds, st_dsn, ST_S_HSLOT);
    // this process's slots, in that order
    let n = 0;
    let i = 0;
    while i < st_dsn fuel 1099511627776 {
        let s = load64(ds + 8 * i);
        store64(s + ST_S_DIRTY, 0);
        let a = load64(s + ST_S_ACCT);
        let bi = pv_big(a);
        let own = 0;
        if bi != 0 {
            own = pv_own_big(bi - 1, load8(s + ST_S_HSLOT) >> 4);
        } else {
            own = pv_own_acct(load8(a + ST_A_HKEY) >> 4);
        }
        if own == pv_w {
            store64(pv_ol + 8 * n, s);
            n = n + 1;
        }
        i = i + 1;
    }
    st_dsn = 0;
    i = 0;
    while i < n fuel 1099511627776 {
        if i % MM_PFW == 0 {
            st_pf_slots(pv_ol, i, n);
        }
        let s = load64(pv_ol + 8 * i);
        let a = load64(s + ST_S_ACCT);
        let bi = pv_big(a);
        if bi != 0 {
            let g = load8(s + ST_S_HSLOT) >> 4;
            let vl = pv_slot_val(s, v);
            pv_put_child(load64(a + ST_A_SNODE), g, st_nibbles(s + ST_S_HSLOT), v, vl);
            pv_touch(bi - 1, g);
        } else {
            st_put_slot(s);
        }
        i = i + 1;
    }
    pv_flush_touched(par, 0);
    return 0;
}

// Account record a's leaf (storage root sroot32) at acc; its length (0:
// the account is gone).
@trusted("rlp encoding into pv_scr") fn pv_acct_leaf(a: u64, sroot: u64, acc: u64) -> u64 {
    if load64(a + ST_A_EXISTS) != 1 {
        return 0;
    }
    let pay = pv_scr + 1664;
    let p = pay;
    p = p + rlp_put_u64_s(pay, 192, p - pay, load64(a + ST_A_NONCE));
    p = p + rlp_put_uint_be_s(pay, 192, p - pay, a + ST_A_BAL, 32);
    p = p + rlp_put_bytes_s(pay, 192, p - pay, sroot, 32);
    p = p + rlp_put_bytes_s(pay, 192, p - pay, a + ST_A_CH, 32);
    p = p + st_put_ext(p, a + ST_A_CC);
    return mpt_wrap(acc, pay, p - pay);
}

// Phase A, the part that needs no other process: this process's dirty
// accounts whose storage is its own (not big) into the account trie, after
// their small storage tries are hashed together; its big accounts wait in
// pv_al for the barrier (their storage roots come from every process).
@trusted("raw loads of the dirty account list and records") fn pv_phase_a1() -> u64 {
    mm_flush_begin();
    let i = 0;
    while i < st_dan fuel 1099511627776 {
        let a = load64(st_da + 8 * i);
        if load64(a + ST_A_EXISTS) == 1 && pv_big(a) == 0 && pv_own_acct(load8(a + ST_A_HKEY) >> 4) == pv_w {
            mm_flush_add(load64(a + ST_A_SNODE));
        }
        i = i + 1;
    }
    mm_flush_run();
    let sroot = pv_scr + 1600;
    let acc = pv_scr + 1856;
    let da = st_sync_order(st_da, st_dan, ST_A_HKEY);
    let n = 0;
    pv_an = 0;
    i = 0;
    while i < st_dan fuel 1099511627776 {
        let a = load64(da + 8 * i);
        store64(a + ST_A_DIRTY, 0);
        if pv_own_acct(load8(a + ST_A_HKEY) >> 4) == pv_w {
            if load64(a + ST_A_EXISTS) == 1 && pv_big(a) != 0 {
                store64(pv_al + 8 * pv_an, a);
                pv_an = pv_an + 1;
            } else {
                store64(pv_ol + 8 * n, a);
                n = n + 1;
            }
        }
        i = i + 1;
    }
    st_dan = 0;
    i = 0;
    while i < n fuel 1099511627776 {
        if i % MM_PFW == 0 {
            st_pf_accts(pv_ol, i, n);
        }
        let a = load64(pv_ol + 8 * i);
        let g = load8(a + ST_A_HKEY) >> 4;
        let l = 0;
        if load64(a + ST_A_EXISTS) == 1 {
            mm_root_at(load64(a + ST_A_SNODE), sroot);
            l = pv_acct_leaf(a, sroot, acc);
        }
        pv_put_child(st_atrie, g, st_nibbles(a + ST_A_HKEY), acc, l);
        pv_touch(PV_BIGCAP, g);
        i = i + 1;
    }
    return 0;
}

// Phase A after the barrier (block k, parity par): the big accounts with
// their storage roots from the shared references, then the touched
// account children hashed and published. A split storage root left with
// fewer than two members fails block k (PV_FAIL: the first such block).
@trusted("raw loads of pv_al and shared references; shared-page stores") fn pv_phase_a2(k: u64, par: u64) -> u64 {
    let sroot = pv_scr + 1600;
    let acc = pv_scr + 1856;
    let i = 0;
    while i < pv_an fuel 1099511627776 {
        let a = load64(pv_al + 8 * i);
        let g = load8(a + ST_A_HKEY) >> 4;
        let bi = pv_big(a);
        if pv_branch(pv_ref(par, 16 * (bi - 1)), sroot) != 0 && load64(pv_shm + PV_FAIL) == 0 {
            store64(pv_shm + PV_FAIL, k);
        }
        let l = pv_acct_leaf(a, sroot, acc);
        pv_put_child(st_atrie, g, st_nibbles(a + ST_A_HKEY), acc, l);
        pv_touch(PV_BIGCAP, g);
        i = i + 1;
    }
    pv_an = 0;
    pv_flush_touched(par, 1);
    return 0;
}

// Applies the message at pv_msg (records of block k) to this process's
// tables, then its part of the root: phase S, the half of phase A that
// needs nobody, the barrier (every process's phase S of block k done),
// the rest of phase A. Returns without waiting for the others' phase A:
// the verifier checks block k's root after its own phase S barrier of
// block k + 1 (or at the end), when every process has published it.
@trusted("raw loads of records in the shared message (bounded by the verifier before publishing)") fn pv_block(k: u64) -> u64 {
    cr_ev(CR_VAPPLY, CR_SEQ | k);
    ta_apply(pv_msg + TA_HDR, load64(pv_msg + 8), load64(pv_msg + 16), 1);
    let saved = mpt_node_max;
    mpt_node_max = 1024;
    let par = k % 2;
    cr_ev(CR_VPHS, CR_SEQ | k);
    pv_phase_s(par);
    cr_ev(CR_VPHA1, CR_SEQ | k);
    pv_phase_a1();
    store64(pv_shm + PV_DS + 64 * pv_w, k);
    pv_wait_all(PV_DS, k);
    cr_ev(CR_VPHA2, CR_SEQ | k);
    pv_phase_a2(k, par);
    mpt_node_max = saved;
    store64(pv_shm + PV_DA + 64 * pv_w, k);
    return 0;
}

// A helper: blocks as the verifier publishes them, until it quits.
@trusted("prctl(PR_SET_PDEATHSIG); raw loads of the shared page; exits") fn pv_helper() -> u64 {
    syscall6(157, 1, 9, 0, 0, 0, 0);
    let k = 1;
    while 1 == 1 fuel 18446744073709551615 {
        pv_wait(pv_shm + PV_SEQ, k);
        cr_ev(CR_VWORK, CR_SEQ | k);
        pv_block(k);
        k = k + 1;
    }
    exit(0);
    return 0;
}

// Verifier, before its first block: the big accounts, the shared tables
// from the clean tries, the helpers. 1 when the tries do not allow a split
// (the verifier then stays alone: ta_nw = 1).
@trusted("mmap of the shared page, message and tables; raw node and record loads; fork") fn pv_setup() -> u64 {
    if ta_nw > PV_MAXW {
        ta_nw = PV_MAXW;
    }
    if ta_minc < 2 || ta_minc > 16 {
        ta_minc = 16;
    }
    let r = st_atrie;
    if r == 0 || mm_w(r, 0) != MM_BRANCH || mm_w(r, MM_DIRTY) != 0 {
        return 1;
    }
    let tsz = PV_BREF + 2 * PV_REF * 16 * PV_BIGCAP;
    // MAP_SHARED | MAP_ANONYMOUS | MAP_NORESERVE
    pv_shm = syscall6(9, 0, tsz, 3, 0x4021, wsub(0, 1), 0);
    pv_msg = syscall6(9, 0, TA_CAP, 3, 0x4021, wsub(0, 1), 0);
    if slt(pv_shm, 0) == 1 || slt(pv_msg, 0) == 1 {
        return 1;
    }
    pv_scr = mmap(4096);
    pv_bidx = mmap(8 * st_cfg_acc + 8);
    pv_broot = mmap(8 * PV_BIGCAP);
    pv_tch = mmap(16 * PV_BIGCAP + 16);
    pv_tl = mmap(8 * 16 * PV_BIGCAP + 128);
    pv_ol = mmap(8 * ST_D_CAP);
    pv_pl[0] = mmap(8 * 16 * PV_BIGCAP + 128);
    pv_pl[1] = mmap(8 * 16 * PV_BIGCAP + 128);
    pv_pn[0] = 0;
    pv_pn[1] = 0;
    pv_al = mmap(8 * ST_D_CAP);
    pv_bset = mmap(16 * PV_BSZ);
    let g = 0;
    while g < 16 fuel 16 {
        pv_pub(pv_shm + PV_AREF + PV_REF * g, mm_w(r, MM_CH + g));
        pv_pub(pv_shm + PV_AREF + PV_REF * (16 + g), mm_w(r, MM_CH + g));
        g = g + 1;
    }
    pv_nbig = 0;
    let i = 0;
    while i < st_an && pv_nbig < PV_BIGCAP fuel 1099511627776 {
        let a = st_aslab + ST_A_SIZE * i;
        let n = load64(a + ST_A_SNODE);
        if load64(a + ST_A_EXISTS) == 1 && n != 0 && mm_w(n, 0) == MM_BRANCH && mm_w(n, MM_DIRTY) == 0 {
            let cnt = 0;
            g = 0;
            while g < 16 fuel 16 {
                if mm_w(n, MM_CH + g) != 0 {
                    cnt = cnt + 1;
                }
                g = g + 1;
            }
            if cnt >= ta_minc {
                store64(pv_bidx + 8 * i, pv_nbig + 1);
                store64(pv_broot + 8 * pv_nbig, a);
                g = 0;
                while g < 16 fuel 16 {
                    pv_pub(pv_shm + PV_BREF + PV_REF * (16 * pv_nbig + g), mm_w(n, MM_CH + g));
                    pv_pub(pv_shm + PV_BREF + PV_REF * (16 * PV_BIGCAP + 16 * pv_nbig + g), mm_w(n, MM_CH + g));
                    g = g + 1;
                }
                pv_bput(load64(a + ST_A_HKEY), pv_nbig + 1);
                pv_nbig = pv_nbig + 1;
            }
        }
        i = i + 1;
    }
    pv_w = 0;
    let w = 1;
    while w < ta_nw fuel PV_MAXW {
        let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
        if pid == 0 {
            pv_w = w;
            cr_self(CR_VSLOT + w);
            imp_rc_pin(0, w);
            syscall6(3, ta_fd, 0, 0, 0, 0, 0);
            if ta_rcopy == 1 {
                mm_cow_mark();
            }
            pv_helper();
        }
        if slt(pid, 0) == 1 {
            exit(48);
        }
        pv_pid[w] = pid;
        w = w + 1;
    }
    // the helpers share every page the verifier had touched
    if ta_rcopy == 1 {
        mm_cow_mark();
    }
    imp_rc_pin(0, 0);
    return 0;
}

// The verifier's check of block j (number num, header root at want,
// receipts verdict rb): the account root from the 16 references of j's
// parity against want; exits 45 at a bad one.
@trusted("raw loads of shared references; shared-page stores; exits") fn pv_check(j: u64, num: u64, want: u64, rb: u64) -> u64 {
    let root = pv_scr + 2048;
    let bad = pv_branch(pv_ref(j % 2, PV_BIGCAP * 16), root);
    let f = load64(pv_shm + PV_FAIL);
    if f != 0 && f <= j {
        bad = 1;
    }
    if bad == 1 || st_eq(root, want, 32) == 0 {
        store64(ta_shm + 8, 1);
        store64(ta_shm + 16, num);
        pv_stats();
        store64(pv_shm + PV_QUIT, 1);
        exit(45);
    }
    if rb != 0 {
        store64(ta_shm + 8, rb);
        store64(ta_shm + 16, num);
        pv_stats();
        store64(pv_shm + PV_QUIT, 1);
        exit(45);
    }
    store64(ta_shm, load64(ta_shm) + 1);
    return 0;
}

// The verifier with helpers: reads each block into the shared message,
// publishes it, does its part, then checks the block before it (whose
// references every process published before this block's barrier), so
// no process waits for the slowest one's phase A; the last block's root
// after every process is done.
@trusted("verifier: reads bounded by TA_CAP into the shared message; shared-page stores; exits") fn pv_verify() -> u64 {
    let want = ta_tmp + 64;
    let pwant = pv_scr + 2112;
    let pnum = 0;
    let prb = 0;
    let k = 0;
    let t0 = pv_now();
    while ta_read_all(ta_fd, pv_msg, TA_HDR) == 0 fuel 1099511627776 {
        let num = load64(pv_msg);
        let na = load64(pv_msg + 8);
        let ns = load64(pv_msg + 16);
        let rq = load64(pv_msg + 24);
        st_cp32(want, pv_msg + 32);
        if na > TA_CAP / TA_ACC || ns > TA_CAP / TA_SLOT || rq > TA_CAP || TA_ACC * na + TA_SLOT * ns + rq + TA_HDR > TA_CAP || (rq != 0 && rq < TA_RQH) {
            exit(46);
        }
        if ta_read_all(ta_fd, pv_msg + TA_HDR, TA_ACC * na + TA_SLOT * ns + rq) == 1 {
            exit(46);
        }
        cr_ev(CR_VWORK, num);
        let t1 = pv_now();
        ta_idle_us = ta_idle_us + t1 - t0;
        // the receipts (bad 2: their root, 3: the bloom), reported after
        // the block's state root
        let rb = 0;
        if rq != 0 {
            rb = ta_rq_check(pv_msg + TA_HDR + TA_ACC * na + TA_SLOT * ns);
        }
        k = k + 1;
        store64(pv_shm + PV_SEQ, k);
        cr_ev(CR_VROOT, num);
        cr_slowdown();
        pv_block(k);
        if k > 1 {
            cr_ev(CR_VCHECK, CR_SEQ | (k - 1));
            pv_check(k - 1, pnum, pwant, prb);
            cr_mark(CR_VDONE, pnum);
        }
        pnum = num;
        st_cp32(pwant, want);
        prb = rb;
        t0 = pv_now();
        ta_root_us = ta_root_us + t0 - t1;
        if t0 - t1 > ta_max_us {
            ta_max_us = t0 - t1;
        }
    }
    if k > 0 {
        pv_wait_all(PV_DA, k);
        cr_ev(CR_VCHECK, CR_SEQ | k);
        pv_check(k, pnum, pwant, prb);
        cr_mark(CR_VDONE, pnum);
    }
    cr_ev(CR_END, 0);
    pv_stats();
    store64(pv_shm + PV_QUIT, 1);
    exit(0);
    return 0;
}

@trusted("shared-page stores of the verifier's timing") fn pv_stats() -> u64 {
    store64(ta_shm + 72, ta_root_us);
    store64(ta_shm + 80, ta_idle_us);
    store64(ta_shm + 88, ta_max_us);
    store64(ta_shm + 96, ta_nw);
    store64(ta_shm + 104, pv_nbig);
    return 0;
}


// --- pipelined roots: TL_PROOT ----------------------------------------------
// TL_PROOT=1 (or =K, the queue depth, default 64) with a D line: the state
// roots computed and checked off the committer's path. ta_ship writes each
// block's message (the same layout) straight into a shared ring and
// publishes it; nothing is copied through a pipe or a relay. Every root
// process reads the ring itself and the committer waits only when the
// oldest block not yet checked is K blocks behind it (or the ring is full).
// Each root process owns the same key prefixes as the split roots above
// (pv_own_acct, pv_own_big) and runs two stages on its own, with no
// per-block barrier between processes:
//   S(k): its slot records of block k into its storage subtries; the roots
//         of its small accounts' storage tries into a log for A, and every
//         split storage root child it owns published as of block k;
//   A(k): its account records of block k into its account subtries, small
//         accounts with the storage roots S logged, split (big) accounts
//         with storage roots from every process's children as of k (A(k)
//         waits for every process's S(k), doing S(k + 1), S(k + 2), ...
//         meanwhile), then its account root children published as of k.
// Sub-roots go into version tables of K blocks (block k in row k % K),
// written for every block, so readers of block k never see a later one: a
// row is written again only K blocks later, and the committer never ships a
// block K past the oldest one not yet checked. Process 0 checks block k
// once every process's A(k) is done: the account root branch from row k
// against the header's root (a split root left with fewer than two members
// fails the block), in order, so the counts and first bad block are exact;
// the receipts process checks receipts roots and blooms from the same ring.
// Account fields are applied by A only and storage by S only (different
// words of a record), so S may run ahead of A: A takes small accounts'
// storage roots from S's log (or, for an account whose storage S never
// changed, from its trie). ta_finish (EOF) waits for every check, so a
// replay reports and snapshots only checked blocks; the live node path is
// unchanged (it has no D line). TL_TA_HOLD=1 under TL_PROOT publishes
// nothing before ta_finish: the root pipeline's capacity alone.
// ta_canary 5 flips a bit of one account root child a process publishes
// (the last process, from block 5 on), 6 of one split storage root child;
// both must fail that block.
const PR_RCAP = 536870912;        // the ring (shared, touched as used)
const PR_HCAP = 4294967296;       // the ring under TL_TA_HOLD
const PR_PMAX = 65536;            // block positions (row seq % PR_PMAX)
const PR_MAXK = 4096;
const PR_MAXW = 16;
const PR_LOGN = 1048576;          // S's log of small storage roots: 48 bytes each
const PR_SHIP = 0;                // control page words: blocks published
const PR_EOF = 8;                 // 1: no more blocks
const PR_QUIT = 16;
const PR_CK = 24;                 // blocks checked
const PR_RD = 32;                 // blocks the receipts process took
const PR_DS = 1024;               // + 64 w: S done through block
const PR_DA = 2048;               // + 64 w: A done through block
const PR_FL = 3072;               // + 64 w: first block with a split root short of members
const PR_TM = 4096;               // + 64 w: S us, A us, idle us, check us
const PR_POS = 8192;              // + 8 * PR_PMAX: block positions in the ring
const PR_CTL = 532480;            // PR_POS + 8 * PR_PMAX
var ta_pr: u64;                   // TL_PROOT: 0 off, else K
var ta_k_pr: [u8; 16] = "TL_PROOT=";
var pr_ctl: u64;
var pr_ring: u64;
var pr_rcap: u64;
var pr_rq: u64;                   // 1: the receipts process runs
var pr_wpos: u64;                 // committer: next byte position (monotonic)
var pr_pos: u64;                  // committer: the block being written
var pr_pub: u64;                  // committer: blocks published
var pr_wr: u64;                   // committer: blocks written into the ring
var pr_dead: u64;                 // committer: a root or receipts process stopped
var pr_waits: u64;                // committer: waits for room (stats)
var pr_wait_us: u64;
var ta_fin_us: u64;               // ta_finish: wall time (release to the last check)
var pr_s_us: u64;                 // root processes, summed (ta_finish)
var pr_a_us: u64;
var pr_idle_us: u64;
var pr_vt: u64;                   // version tables (shared)
var pr_vrow: u64;                 // bytes per row
var pr_smark: u64;                // per account: S's last block logging it
var pr_amark: u64;                // per account: A's last block taking it
var pr_cache: u64;                // per account: A's storage root (valid word, 32 bytes)
var pr_sl: u64;                   // S: its slot records of a block
var pr_al: u64;                   // S: its small accounts with slots in the block
var pr_aal: u64;                  // A: its accounts of the block
var pr_aan: u64;
var pr_bl: u64;                   // A: its big accounts, for after the wait
var pr_bn: u64;
var pr_log: u64;
var pr_lh: u64;
var pr_lt: u64;
var pr_stf: u64;                  // S: touched big children flags and list
var pr_stl: u64;
var pr_stn: u64;
var pr_atf: [u8; 16];             // A: touched account children
var pr_obl: u64;                  // the big children this process owns
var pr_obn: u64;
var pr_ownb: u64;                 // 1: some big account's key nibble is this process's
var pr_sn: u64;                   // next block for S, A; A's part (1: waiting); next check
var pr_an: u64;
var pr_ap: u64;
var pr_ck: u64;
var pr_can: u64;

@trusted("mmap(2) of n bytes, shared (sh 1) or private, MAP_NORESERVE") fn pr_map(n: u64, sh: u64) -> u64 {
    let fl = 0x4022;
    if sh == 1 {
        fl = 0x4021;
    }
    let m = syscall6(9, 0, n, 3, fl, wsub(0, 1), 0);
    if slt(m, 0) == 1 {
        exit(49);
    }
    return m;
}

@trusted("raw loads of the shared control page") fn pr_ld(off: u64) -> u64 {
    return load64(pr_ctl + off);
}

@trusted("raw stores to the shared control page") fn pr_st(off: u64, v: u64) -> u64 {
    store64(pr_ctl + off, v);
    return 0;
}

@trusted("raw loads and stores of this process's timing words in the control page") fn pr_tadd(i: u64, v: u64) -> u64 {
    let p = pr_ctl + PR_TM + 64 * pv_w + 8 * i;
    store64(p, load64(p) + v);
    return 0;
}

// Block seq's message in the ring (published: seq <= PR_SHIP).
@trusted("offsets into the ring from the shared position table") fn pr_msg(seq: u64) -> u64 {
    return pr_ring + load64(pr_ctl + PR_POS + 8 * (seq % PR_PMAX)) % pr_rcap;
}

// The oldest block a consumer still needs is the one after this.
@trusted("raw loads of the shared control page") fn pr_low() -> u64 {
    let lo = pr_ld(PR_CK);
    if pr_rq == 1 && pr_ld(PR_RD) < lo {
        lo = pr_ld(PR_RD);
    }
    return lo;
}

// Committer: the root or receipts process stopped (a bad block, or a crash).
@trusted("raw loads of the verifier's shared page; wait4 WNOHANG on the verifier and the receipts process") fn pr_stopped() -> u64 {
    if load64(ta_shm + 8) != 0 || load64(ta_shm + 40) != 0 {
        return 1;
    }
    if syscall6(61, ta_pid, 0, 1, 0, 0, 0) != 0 {
        return 1;
    }
    if pr_rq == 1 && syscall6(61, ta_rpid, 0, 1, 0, 0, 0) != 0 {
        return 1;
    }
    return 0;
}

// Committer: room for a message of need bytes for block ta_shipped + 1;
// its ring address, 0 when the pipeline stopped. Waits only while the
// oldest block not checked is K behind (not under TL_TA_HOLD), the ring
// is full, or the position table is.
@trusted("raw stores of the shared position table; sched_yield, nanosleep") fn pr_reserve(need: u64) -> u64 {
    if pr_dead == 1 {
        return 0;
    }
    let seq = ta_shipped + 1;
    let p = pr_wpos;
    let ph = p % pr_rcap;
    if pr_rcap - ph < need {
        p = p + (pr_rcap - ph);
    }
    let t0 = 0;
    let i = 0;
    while 1 == 1 fuel 18446744073709551615 {
        let lo = pr_low();
        let from = p;
        if lo < ta_shipped {
            from = load64(pr_ctl + PR_POS + 8 * ((lo + 1) % PR_PMAX));
        }
        let ok = 1;
        if ta_hold == 0 && seq - lo > ta_pr {
            ok = 0;
        }
        if seq - lo >= PR_PMAX - 1 || p + need - from > pr_rcap {
            ok = 0;
        }
        if ok == 1 {
            break;
        }
        if pr_pub < pr_wr {
            // held blocks (TL_TA_HOLD): out now, so room can come back
            pr_pub = pr_wr;
            pr_st(PR_SHIP, pr_pub);
        }
        if t0 == 0 {
            t0 = imp_now_us();
            pr_waits = pr_waits + 1;
            cr_wk(CR_BLOCK, CR_VSLOT);
        }
        i = i + 1;
        if (i & 63) == 0 && pr_stopped() == 1 {
            pr_dead = 1;
            pr_wait_us = pr_wait_us + (imp_now_us() - t0);
            cr_resume();
            return 0;
        }
        if i < 256 {
            syscall6(24, 0, 0, 0, 0, 0, 0);
        } else {
            store64(pv_ts, 0);
            store64(pv_ts + 8, 20000);
            syscall6(35, pv_ts, 0, 0, 0, 0, 0);
        }
    }
    if t0 != 0 {
        pr_wait_us = pr_wait_us + (imp_now_us() - t0);
        cr_resume();
    }
    store64(pr_ctl + PR_POS + 8 * (seq % PR_PMAX), p);
    pr_pos = p;
    return pr_ring + p % pr_rcap;
}

// Committer: block ta_shipped's message (need bytes at pr_pos) written.
@trusted("the ring position: need is at most TA_CAP (ta_ship)") fn pr_publish(need: u64) -> u64 {
    pr_wpos = pr_pos + need;
    pr_wr = ta_shipped;
    if ta_hold == 0 {
        pr_pub = ta_shipped;
        pr_st(PR_SHIP, pr_pub);
    }
    return 0;
}

// Committer, the pipeline stopped: the block's dirty marks cleared, nothing
// shipped (the block counts as shipped, never as checked).
@trusted("raw stores clearing the dirty marks of the dirty records") fn ta_drop() -> u64 {
    let i = 0;
    while i < st_dan fuel 1099511627776 {
        store64(load64(st_da + 8 * i) + ST_A_DIRTY, 0);
        i = i + 1;
    }
    i = 0;
    while i < st_dsn fuel 1099511627776 {
        store64(load64(st_ds + 8 * i) + ST_S_DIRTY, 0);
        i = i + 1;
    }
    st_dan = 0;
    st_dsn = 0;
    imp_rq_n = 0;
    imp_rq_cnt = 0;
    ta_shipped = ta_shipped + 1;
    return 0;
}

// Consumers: waits until block seq is published (1) or the committer is
// done before it (0); idle time to word ti of this process's timing.
@trusted("sched_yield, nanosleep; raw loads of the control page") fn pr_await(seq: u64, slot: u64) -> u64 {
    let i = 0;
    let t0 = 0;
    while 1 == 1 fuel 18446744073709551615 {
        if pr_ld(PR_SHIP) >= seq {
            break;
        }
        if pr_ld(PR_EOF) == 1 {
            if pr_ld(PR_SHIP) >= seq {
                break;
            }
            if t0 != 0 {
                cr_resume();
            }
            return 0;
        }
        if pr_ld(PR_QUIT) == 1 {
            exit(0);
        }
        if t0 == 0 {
            t0 = pv_now();
            cr_wk(CR_SLEEP, slot);
        }
        pr_nap(i);
        i = i + 1;
    }
    if t0 != 0 {
        cr_resume();
        pr_tadd(2, pv_now() - t0);
    }
    return 1;
}

// The i-th look of a wait: yields for the first 256, then sleeps 20 us.
@trusted("sched_yield, nanosleep of a 20 us timespec in pv_ts") fn pr_nap(i: u64) -> u64 {
    if i < 256 {
        syscall6(24, 0, 0, 0, 0, 0, 0);
    } else {
        store64(pv_ts, 0);
        store64(pv_ts + 8, 20000);
        syscall6(35, pv_ts, 0, 0, 0, 0, 0);
    }
    return 0;
}

// The receipts process: each published block's receipts root and bloom
// against its header's, in order (as ta_rverify, from the ring).
@trusted("receipts process: raw loads of ring messages; shared-page stores; exits") fn pr_rverify() -> u64 {
    pv_w = PR_MAXW;
    let k = 1;
    while pr_await(k, 0) == 1 fuel 18446744073709551615 {
        let m = pr_msg(k);
        let num = load64(m);
        let na = load64(m + 8);
        let ns = load64(m + 16);
        let rq = load64(m + 24);
        if na > TA_CAP / TA_ACC || ns > TA_CAP / TA_SLOT || TA_ACC * na + TA_SLOT * ns + rq + TA_HDR > TA_CAP || (rq != 0 && rq < TA_RQH) {
            exit(46);
        }
        cr_ev(CR_RWORK, num);
        let t1 = imp_now_us();
        if rq != 0 {
            let rb = ta_rq_check(m + TA_HDR + TA_ACC * na + TA_SLOT * ns);
            if rb != 0 {
                store64(ta_shm + 40, rb);
                store64(ta_shm + 48, num);
                exit(45);
            }
        }
        store64(ta_shm + 64, load64(ta_shm + 64) + (imp_now_us() - t1));
        store64(ta_shm + 56, load64(ta_shm + 56) + 1);
        pr_st(PR_RD, k);
        k = k + 1;
    }
    cr_ev(CR_END, 0);
    exit(0);
    return 0;
}

// Row k of the account root's children (16 references).
@trusted("offsets into the version tables") fn pr_vacc(k: u64) -> u64 {
    return pr_vt + pr_vrow * (k % ta_pr);
}

// Row k of split storage root child x (big index * 16 + nibble).
@trusted("offsets into the version tables") fn pr_vbig(k: u64, x: u64) -> u64 {
    return pr_vt + pr_vrow * (k % ta_pr) + PV_REF * (16 + x);
}

@trusted("raw load of a per-account word") fn pr_aidx(a: u64) -> u64 {
    return (a - st_aslab) / ST_A_SIZE;
}

// S(k): this process's slot records of block k into its storage subtries.
@trusted("raw loads of ring messages, records and lists; log and version table stores") fn pr_s(k: u64) -> u64 {
    let t0 = pv_now();
    let m = pr_msg(k);
    let na = load64(m + 8);
    let ns = load64(m + 16);
    cr_ev(CR_VAPPLY, CR_SEQ | k);
    let s0 = m + TA_HDR + TA_ACC * na;
    let n = 0;
    let na2 = 0;
    let j = 0;
    while j < ns fuel 1099511627776 {
        let p = s0 + TA_SLOT * j;
        let own_a = 0;
        let a = 0;
        if pv_own_acct(load8(p + 128) >> 4) == pv_w {
            own_a = 1;
            a = st_amk(p);
            if a == ST_FULL {
                exit(47);
            }
        } else {
            a = pv_big_rec(p);
        }
        if a != 0 {
            let bi = pv_big(a);
            let own_s = own_a;
            if bi != 0 {
                own_s = 0;
                if pv_own_big(bi - 1, load8(p + 96) >> 4) == pv_w {
                    own_s = 1;
                }
            }
            if own_s == 1 {
                let s = st_smk_h(a, p + 32, p + 96);
                if s == ST_FULL {
                    exit(47);
                }
                st_cp32(s + ST_S_VAL, p + 64);
                store64(pr_sl + 8 * n, s);
                n = n + 1;
                if bi == 0 {
                    let ai = pr_aidx(a);
                    if load64(pr_smark + 8 * ai) != k {
                        store64(pr_smark + 8 * ai, k);
                        store64(pr_al + 8 * na2, a);
                        na2 = na2 + 1;
                        // A's view of the storage root before S first
                        // changes the trie (it is clean: S flushes)
                        let c = pr_cache + 40 * ai;
                        if load64(c) == 0 {
                            mm_root_at(load64(a + ST_A_SNODE), c + 8);
                            store64(c, 1);
                        }
                    }
                }
            }
        }
        j = j + 1;
    }
    cr_ev(CR_VPHS, CR_SEQ | k);
    let v = pv_scr + 512;
    let ds = st_sync_order(pr_sl, n, ST_S_HSLOT);
    let i = 0;
    while i < n fuel 1099511627776 {
        if i % MM_PFW == 0 {
            st_pf_slots(ds, i, n);
        }
        let s = load64(ds + 8 * i);
        let a = load64(s + ST_S_ACCT);
        let bi = pv_big(a);
        if bi != 0 {
            let g = load8(s + ST_S_HSLOT) >> 4;
            let vl = pv_slot_val(s, v);
            pv_put_child(load64(a + ST_A_SNODE), g, st_nibbles(s + ST_S_HSLOT), v, vl);
            let x = 16 * (bi - 1) + g;
            if load8(pr_stf + x) == 0 {
                store8(pr_stf + x, 1);
                store64(pr_stl + 8 * pr_stn, x);
                pr_stn = pr_stn + 1;
            }
        } else {
            st_put_slot(s);
        }
        i = i + 1;
    }
    mm_flush_begin();
    i = 0;
    while i < pr_stn fuel 1099511627776 {
        mm_flush_add(pv_child(load64(pr_stl + 8 * i)));
        i = i + 1;
    }
    i = 0;
    while i < na2 fuel 1099511627776 {
        mm_flush_add(load64(load64(pr_al + 8 * i) + ST_A_SNODE));
        i = i + 1;
    }
    mm_flush_run();
    // the log: block, account, storage root
    i = 0;
    while i < na2 fuel 1099511627776 {
        let a = load64(pr_al + 8 * i);
        let e = pr_log + 48 * (pr_lt % PR_LOGN);
        store64(e, k);
        store64(e + 8, a);
        mm_root_at(load64(a + ST_A_SNODE), e + 16);
        pr_lt = pr_lt + 1;
        i = i + 1;
    }
    // every split child this process owns, as of block k
    i = 0;
    while i < pr_obn fuel 1099511627776 {
        let x = load64(pr_obl + 8 * i);
        pv_pub(pr_vbig(k, x), pv_child(x));
        i = i + 1;
    }
    if ta_canary == 6 && pr_can == 0 && pv_w + 1 == ta_nw && k >= 5 && pr_stn > 0 {
        let e = pr_vbig(k, load64(pr_stl));
        if load64(e) > 1 {
            store8(e + 9, load8(e + 9) ^ 1);
            pr_can = 1;
        }
    }
    i = 0;
    while i < pr_stn fuel 1099511627776 {
        store8(pr_stf + load64(pr_stl + 8 * i), 0);
        i = i + 1;
    }
    pr_stn = 0;
    pr_st(PR_DS + 64 * pv_w, k);
    pr_sn = k + 1;
    pr_tadd(0, pv_now() - t0);
    return 0;
}

@trusted("raw loads and stores of the per-account marks and A's list") fn pr_take(a: u64, k: u64) -> u64 {
    let ai = pr_aidx(a);
    if load64(pr_amark + 8 * ai) != k {
        store64(pr_amark + 8 * ai, k);
        store64(pr_aal + 8 * pr_aan, a);
        pr_aan = pr_aan + 1;
    }
    return 0;
}

// A(k), the part that needs no other process: this process's account
// records of block k, its small accounts' leaves; its big accounts wait in
// pr_bl for every process's S(k).
@trusted("raw loads of ring messages, records and S's log; account record stores") fn pr_a1(k: u64) -> u64 {
    let t0 = pv_now();
    let m = pr_msg(k);
    let na = load64(m + 8);
    let ns = load64(m + 16);
    cr_ev(CR_VPHA1, CR_SEQ | k);
    pr_aan = 0;
    let j = 0;
    while j < na fuel 1099511627776 {
        let p = m + TA_HDR + TA_ACC * j;
        if pv_own_acct(load8(p + 144) >> 4) == pv_w {
            let a = st_amk(p);
            if a == ST_FULL {
                exit(47);
            }
            store64(a + ST_A_EXISTS, load64(p + 32));
            store64(a + ST_A_NONCE, load64(p + 40));
            st_cp32(a + ST_A_BAL, p + 48);
            st_cp32(a + ST_A_CH, p + 80);
            st_cp32(a + ST_A_CC, p + 112);
            pr_take(a, k);
        }
        j = j + 1;
    }
    while pr_lh < pr_lt && load64(pr_log + 48 * (pr_lh % PR_LOGN)) == k fuel 1099511627776 {
        let e = pr_log + 48 * (pr_lh % PR_LOGN);
        let a = load64(e + 8);
        let c = pr_cache + 40 * pr_aidx(a);
        store64(c, 1);
        st_cp32(c + 8, e + 16);
        pr_take(a, k);
        pr_lh = pr_lh + 1;
    }
    if pr_ownb == 1 {
        let s0 = m + TA_HDR + TA_ACC * na;
        j = 0;
        while j < ns fuel 1099511627776 {
            let p = s0 + TA_SLOT * j;
            if pv_own_acct(load8(p + 128) >> 4) == pv_w {
                let a = pv_big_rec(p);
                if a != 0 {
                    pr_take(a, k);
                }
            }
            j = j + 1;
        }
    }
    let sroot = pv_scr + 1600;
    let acc = pv_scr + 1856;
    let da = st_sync_order(pr_aal, pr_aan, ST_A_HKEY);
    pr_bn = 0;
    let i = 0;
    while i < pr_aan fuel 1099511627776 {
        let a = load64(da + 8 * i);
        if load64(a + ST_A_EXISTS) == 1 && pv_big(a) != 0 {
            store64(pr_bl + 8 * pr_bn, a);
            pr_bn = pr_bn + 1;
        } else {
            let g = load8(a + ST_A_HKEY) >> 4;
            let l = 0;
            if load64(a + ST_A_EXISTS) == 1 {
                let c = pr_cache + 40 * pr_aidx(a);
                if load64(c) == 1 {
                    st_cp32(sroot, c + 8);
                } else {
                    mm_root_at(load64(a + ST_A_SNODE), sroot);
                }
                l = pv_acct_leaf(a, sroot, acc);
            }
            pv_put_child(st_atrie, g, st_nibbles(a + ST_A_HKEY), acc, l);
            store8(bufaddr(pr_atf) + g, 1);
        }
        i = i + 1;
    }
    pr_ap = 1;
    pr_tadd(1, pv_now() - t0);
    return 0;
}

// Every process's S(k) is done (the split storage roots' children of row k).
@trusted("raw loads of the shared control page") fn pr_sdone(k: u64) -> u64 {
    let w = 0;
    while w < ta_nw fuel PR_MAXW {
        if pr_ld(PR_DS + 64 * w) < k {
            return 0;
        }
        w = w + 1;
    }
    return 1;
}

// A(k) after the wait: the big accounts with their storage roots from row
// k, then the touched account children hashed and every one this process
// owns published into row k.
@trusted("raw loads of pr_bl and the version tables; version table and control page stores") fn pr_a2(k: u64) -> u64 {
    let t0 = pv_now();
    cr_ev(CR_VPHA2, CR_SEQ | k);
    let sroot = pv_scr + 1600;
    let acc = pv_scr + 1856;
    let i = 0;
    while i < pr_bn fuel 1099511627776 {
        let a = load64(pr_bl + 8 * i);
        let g = load8(a + ST_A_HKEY) >> 4;
        let bi = pv_big(a);
        if pv_branch(pr_vbig(k, 16 * (bi - 1)), sroot) != 0 && pr_ld(PR_FL + 64 * pv_w) == 0 {
            pr_st(PR_FL + 64 * pv_w, k);
        }
        let l = pv_acct_leaf(a, sroot, acc);
        pv_put_child(st_atrie, g, st_nibbles(a + ST_A_HKEY), acc, l);
        store8(bufaddr(pr_atf) + g, 1);
        i = i + 1;
    }
    pr_bn = 0;
    mm_flush_begin();
    let g = 0;
    while g < 16 fuel 16 {
        if pr_atf[g] == 1 {
            mm_flush_add(mm_w(st_atrie, MM_CH + g));
        }
        g = g + 1;
    }
    mm_flush_run();
    let row = pr_vacc(k);
    let ft = 16;
    g = 0;
    while g < 16 fuel 16 {
        if pv_own_acct(g) == pv_w {
            pv_pub(row + PV_REF * g, mm_w(st_atrie, MM_CH + g));
            if ft == 16 && pr_atf[g] == 1 {
                ft = g;
            }
        }
        pr_atf[g] = 0;
        g = g + 1;
    }
    if ta_canary == 5 && pr_can == 0 && pv_w + 1 == ta_nw && k >= 5 && ft < 16 && load64(row + PV_REF * ft) > 1 {
        store8(row + PV_REF * ft + 9, load8(row + PV_REF * ft + 9) ^ 1);
        pr_can = 1;
    }
    pr_ap = 0;
    pr_st(PR_DA + 64 * pv_w, k);
    pr_an = k + 1;
    pr_tadd(1, pv_now() - t0);
    return 0;
}

// Process 0: block k's root from row k against its header's; exits 45 at
// a bad one (with ta_shm's bad 1 and block number).
@trusted("raw loads of the version tables, a ring message and the control page; shared-page stores; exits") fn pr_check(k: u64) -> u64 {
    let m = pr_msg(k);
    let num = load64(m);
    cr_ev(CR_VCHECK, CR_SEQ | k);
    let root = pv_scr + 2048;
    let bad = pv_branch(pr_vacc(k), root);
    let w = 0;
    while w < ta_nw fuel PR_MAXW {
        let f = pr_ld(PR_FL + 64 * w);
        if f != 0 && f <= k {
            bad = 1;
        }
        w = w + 1;
    }
    if bad == 1 || st_eq(root, m + 32, 32) == 0 {
        store64(ta_shm + 8, 1);
        store64(ta_shm + 16, num);
        pr_stats();
        pr_st(PR_QUIT, 1);
        exit(45);
    }
    store64(ta_shm, load64(ta_shm) + 1);
    pr_st(PR_CK, k);
    cr_mark(CR_VDONE, num);
    return 0;
}

// Process 0: every block whose A is done everywhere; 1 when it checked any.
@trusted("raw loads of the shared control page") fn pr_checks() -> u64 {
    let did = 0;
    let t0 = pv_now();
    while pr_ck <= pr_ld(PR_SHIP) fuel 1099511627776 {
        let w = 0;
        while w < ta_nw fuel PR_MAXW {
            if pr_ld(PR_DA + 64 * w) < pr_ck {
                if did == 1 {
                    pr_tadd(3, pv_now() - t0);
                }
                return did;
            }
            w = w + 1;
        }
        pr_check(pr_ck);
        pr_ck = pr_ck + 1;
        did = 1;
    }
    if did == 1 {
        pr_tadd(3, pv_now() - t0);
    }
    return did;
}

@trusted("shared-page stores of process 0's timing") fn pr_stats() -> u64 {
    ta_root_us = pr_ld(PR_TM) + pr_ld(PR_TM + 8) + pr_ld(PR_TM + 24);
    ta_idle_us = pr_ld(PR_TM + 16);
    pv_stats();
    return 0;
}

// A root process: S, A and (process 0) the checks, whichever can go, until
// every published block is done after EOF.
@trusted("wait4 WNOHANG on the helpers; exits") fn pr_proc() -> u64 {
    pr_sn = 1;
    pr_an = 1;
    pr_ap = 0;
    pr_ck = 1;
    let i = 0;
    let t0 = 0;
    while 1 == 1 fuel 18446744073709551615 {
        let did = 0;
        if pv_w == 0 && pr_checks() == 1 {
            did = 1;
        }
        if pr_ap == 1 && pr_sdone(pr_an) == 1 {
            pr_a2(pr_an);
            did = 1;
        } else if pr_ap == 0 && pr_an < pr_sn {
            pr_a1(pr_an);
            if pr_bn == 0 {
                pr_a2(pr_an);
            }
            did = 1;
        } else if pr_sn <= pr_ld(PR_SHIP) && pr_sn <= pr_ld(PR_CK) + ta_pr && pr_lt - pr_lh + load64(pr_msg(pr_sn) + 16) <= PR_LOGN {
            pr_s(pr_sn);
            did = 1;
        }
        if did == 1 {
            if t0 != 0 {
                cr_resume();
                pr_tadd(2, pv_now() - t0);
                t0 = 0;
            }
            i = 0;
        } else {
            if pr_ld(PR_EOF) == 1 {
                let sh = pr_ld(PR_SHIP);
                if pr_an > sh && (pv_w != 0 || pr_ck > sh) {
                    if t0 != 0 {
                        cr_resume();
                        pr_tadd(2, pv_now() - t0);
                    }
                    cr_ev(CR_END, 0);
                    if pv_w == 0 {
                        pr_stats();
                    }
                    exit(0);
                }
            }
            if pv_w != 0 && pr_ld(PR_QUIT) == 1 {
                exit(0);
            }
            if pv_w == 0 && (i & 255) == 255 {
                let w = 1;
                while w < ta_nw fuel PR_MAXW {
                    if syscall6(61, pv_pid[w], 0, 1, 0, 0, 0) != 0 {
                        exit(48);
                    }
                    w = w + 1;
                }
            }
            if t0 == 0 {
                t0 = pv_now();
                let to = 0;
                if pr_ap == 1 {
                    let w = 0;
                    while w < ta_nw fuel PR_MAXW {
                        if pr_ld(PR_DS + 64 * w) < pr_an {
                            to = CR_VSLOT + w;
                        }
                        w = w + 1;
                    }
                }
                cr_wk(CR_SLEEP, to);
            }
            pr_nap(i);
            i = i + 1;
        }
    }
    return 0;
}

// Process 0 with tries that do not allow a split: every block applied and
// its root computed here, in order (as ta_verify, from the ring).
@trusted("raw loads of ring messages; shared-page stores; exits") fn pr_seq() -> u64 {
    ta_nw = 1;
    let root = ta_tmp;
    let k = 1;
    while pr_await(k, 0) == 1 fuel 18446744073709551615 {
        let m = pr_msg(k);
        let num = load64(m);
        let na = load64(m + 8);
        let ns = load64(m + 16);
        if na > TA_CAP / TA_ACC || ns > TA_CAP / TA_SLOT || TA_ACC * na + TA_SLOT * ns + TA_HDR > TA_CAP {
            exit(46);
        }
        let t1 = pv_now();
        cr_ev(CR_VROOT, num);
        ta_apply(m + TA_HDR, na, ns, 0);
        state_root(root);
        pr_tadd(0, pv_now() - t1);
        if st_eq(root, m + 32, 32) == 0 {
            store64(ta_shm + 8, 1);
            store64(ta_shm + 16, num);
            pr_stats();
            exit(45);
        }
        store64(ta_shm, load64(ta_shm) + 1);
        pr_st(PR_CK, k);
        cr_mark(CR_VDONE, num);
        k = k + 1;
    }
    pr_stats();
    exit(0);
    return 0;
}

// Process 0 before its first block: the big accounts, the private tables,
// the version tables (K rows), then the other root processes. 1 when the
// tries do not allow a split.
@trusted("mmaps; raw node and record loads; fork") fn pr_setup() -> u64 {
    if ta_nw > PR_MAXW {
        ta_nw = PR_MAXW;
    }
    if ta_nw < 1 {
        ta_nw = 1;
    }
    if ta_minc < 2 || ta_minc > 16 {
        ta_minc = 16;
    }
    let r = st_atrie;
    if r == 0 || mm_w(r, 0) != MM_BRANCH || mm_w(r, MM_DIRTY) != 0 {
        return 1;
    }
    pv_scr = mmap(4096);
    pv_bidx = pr_map(8 * st_cfg_acc + 8, 0);
    pv_broot = mmap(8 * PV_BIGCAP);
    pv_bset = mmap(16 * PV_BSZ);
    pv_nbig = 0;
    let i = 0;
    while i < st_an && pv_nbig < PV_BIGCAP fuel 1099511627776 {
        let a = st_aslab + ST_A_SIZE * i;
        let n = load64(a + ST_A_SNODE);
        if load64(a + ST_A_EXISTS) == 1 && n != 0 && mm_w(n, 0) == MM_BRANCH && mm_w(n, MM_DIRTY) == 0 {
            let cnt = 0;
            let g = 0;
            while g < 16 fuel 16 {
                if mm_w(n, MM_CH + g) != 0 {
                    cnt = cnt + 1;
                }
                g = g + 1;
            }
            if cnt >= ta_minc {
                store64(pv_bidx + 8 * i, pv_nbig + 1);
                store64(pv_broot + 8 * pv_nbig, a);
                pv_bput(load64(a + ST_A_HKEY), pv_nbig + 1);
                pv_nbig = pv_nbig + 1;
            }
        }
        i = i + 1;
    }
    pr_vrow = PV_REF * (16 + 16 * pv_nbig);
    pr_vt = pr_map(pr_vrow * ta_pr, 1);
    pr_smark = pr_map(8 * st_cfg_acc + 8, 0);
    pr_amark = pr_map(8 * st_cfg_acc + 8, 0);
    pr_cache = pr_map(40 * st_cfg_acc + 40, 0);
    pr_sl = pr_map(8 * ST_D_CAP, 0);
    pr_al = pr_map(8 * ST_D_CAP, 0);
    pr_aal = pr_map(8 * ST_D_CAP, 0);
    pr_bl = pr_map(8 * ST_D_CAP, 0);
    pr_log = pr_map(48 * PR_LOGN, 0);
    pr_stf = pr_map(16 * pv_nbig + 16, 0);
    pr_stl = pr_map(8 * 16 * pv_nbig + 8, 0);
    pr_obl = pr_map(8 * 16 * pv_nbig + 8, 0);
    pr_st(PR_DS, 0);
    pv_w = 0;
    let w = 1;
    while w < ta_nw fuel PR_MAXW {
        let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
        if pid == 0 {
            pv_w = w;
            syscall6(157, 1, 9, 0, 0, 0, 0);
            cr_self(CR_VSLOT + w);
            imp_rc_pin(0, w);
            if ta_rcopy == 1 {
                mm_cow_mark();
            }
            break;
        }
        if slt(pid, 0) == 1 {
            exit(48);
        }
        pv_pid[w] = pid;
        w = w + 1;
    }
    if pv_w == 0 {
        if ta_rcopy == 1 {
            mm_cow_mark();
        }
        imp_rc_pin(0, 0);
    }
    // this process's split children and whether it owns a big account
    pr_obn = 0;
    pr_ownb = 0;
    let b = 0;
    while b < pv_nbig fuel PV_BIGCAP {
        let g = 0;
        while g < 16 fuel 16 {
            if pv_own_big(b, g) == pv_w {
                store64(pr_obl + 8 * pr_obn, 16 * b + g);
                pr_obn = pr_obn + 1;
            }
            g = g + 1;
        }
        let a = load64(pv_broot + 8 * b);
        if pv_own_acct(load8(a + ST_A_HKEY) >> 4) == pv_w {
            pr_ownb = 1;
        }
        b = b + 1;
    }
    return 0;
}

// The verifier (process 0) under TL_PROOT: once the first block is out
// (so the other root processes inherit the CPUs the executor pinned it
// to), set up and run its part, or alone without a split.
@trusted("the root processes: runs pr_proc or pr_seq, which exit") fn pr_verify() -> u64 {
    pr_await(1, 0);
    if pr_setup() == 0 {
        pr_proc();
    }
    pr_seq();
    return 0;
}

// ta_start under TL_PROOT: the ring and control page, the verifier and the
// receipts process (both read the ring); no pipes.
@trusted("fork; the children run pr_verify and pr_rverify and exit") fn pr_start() -> u64 {
    pr_ctl = pr_map(PR_CTL, 1);
    pr_rcap = PR_RCAP;
    if ta_hold != 0 {
        pr_rcap = PR_HCAP;
    }
    pr_ring = pr_map(pr_rcap, 1);
    pr_wpos = 0;
    pr_pub = 0;
    pr_wr = 0;
    pr_dead = 0;
    pr_waits = 0;
    pr_wait_us = 0;
    pr_can = 0;
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if slt(pid, 0) == 1 {
        return 1;
    }
    if pid == 0 {
        cr_self(CR_VSLOT);
        if ta_rcopy == 1 {
            mm_cow_mark();
        }
        pr_verify();
    }
    ta_pid = pid;
    ta_fd = 0;
    ta_n = 0;
    ta_shipped = 0;
    ta_rsp = 0;
    ta_rpid = 0;
    ta_rn = 0;
    ta_rshipped = 0;
    pr_rq = 0;
    ta_on = 1;
    if imp_rq_dis != 0 {
        let rp = syscall6(57, 0, 0, 0, 0, 0, 0);
        if rp == 0 {
            cr_self(CR_RSLOT);
            pr_rverify();
        }
        if slt(rp, 0) == 0 {
            ta_rpid = rp;
            pr_rq = 1;
        }
    }
    return 0;
}


// ta_finish under TL_PROOT: the rest published, EOF, then wait for the
// root processes' last check and the receipts process.
@trusted("wait4 on the verifier and the receipts process; raw loads of the shared page and the control page") fn pr_finish() -> u64 {
    let tf = imp_now_us();
    // the blocks written (after a stop, the dropped ones never were)
    pr_pub = pr_wr;
    pr_st(PR_SHIP, pr_pub);
    pr_st(PR_EOF, 1);
    let st = ta_tmp;
    store64(st, 0);
    let st2 = ta_tmp + 8;
    store64(st2, 0);
    cr_wk(CR_BLOCK, CR_VSLOT);
    let r = syscall6(61, ta_pid, st, 0, 0, 0, 0);
    while r == wsub(0, 4) fuel 1048576 {
        r = syscall6(61, ta_pid, st, 0, 0, 0, 0);
    }
    if pr_rq == 1 {
        cr_wk(CR_BLOCK, CR_RSLOT);
        r = syscall6(61, ta_rpid, st2, 0, 0, 0, 0);
        while r == wsub(0, 4) fuel 1048576 {
            r = syscall6(61, ta_rpid, st2, 0, 0, 0, 0);
        }
    }
    cr_resume();
    ta_fin_us = imp_now_us() - tf;
    pr_st(PR_QUIT, 1);
    ta_on = 0;
    imp_rq = 0;
    ta_checked = load64(ta_shm);
    ta_bad = load64(ta_shm + 8);
    ta_first_bad = load64(ta_shm + 16);
    ta_root_us = load64(ta_shm + 72);
    ta_idle_us = load64(ta_shm + 80);
    ta_max_us = load64(ta_shm + 88);
    ta_nw = load64(ta_shm + 96);
    ta_nbig = load64(ta_shm + 104);
    ta_vbusy_us = ta_root_us;
    ta_vidle_us = ta_idle_us;
    pr_s_us = 0;
    pr_a_us = 0;
    pr_idle_us = 0;
    let w = 0;
    while w < ta_nw && w < PR_MAXW fuel PR_MAXW {
        pr_s_us = pr_s_us + pr_ld(PR_TM + 64 * w);
        pr_a_us = pr_a_us + pr_ld(PR_TM + 64 * w + 8);
        pr_idle_us = pr_idle_us + pr_ld(PR_TM + 64 * w + 16);
        w = w + 1;
    }
    // a bad receipts root or bloom (an earlier block than a bad state
    // root's wins), then a stop with no verdict: a crash, or blocks shipped
    // past one (bad 1, block 0)
    if pr_rq == 1 {
        let rb = load64(ta_shm + 40);
        let rf = load64(ta_shm + 48);
        let rc = load64(ta_shm + 56);
        ta_rbusy_us = load64(ta_shm + 64);
        if rb != 0 && (ta_bad == 0 || rf < ta_first_bad) {
            ta_bad = rb;
            ta_first_bad = rf;
        }
        if ta_bad == 0 && (rc != ta_shipped || (load64(st2) & 65535) != 0) {
            ta_bad = 2;
        }
        if rc < ta_checked {
            ta_checked = rc;
        }
    }
    if ta_bad == 0 && (ta_checked != ta_shipped || (load64(st) & 65535) != 0) {
        ta_bad = 1;
    }
    return ta_bad;
}
