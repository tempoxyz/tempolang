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
// commitment 32; per slot: address 32, slot 32, value 32; then, with the
// receipts staged (node/import.tl imp_rq), the header's receipts root 32
// and logs bloom 256, the count u64, 0 u64, and node/import.tl's entries.
// The verifier checks the receipts after the block's state root: their trie
// root and the OR of their blooms (imp_rq_roots) against the header's, so
// the executor neither hashes nor blooms a receipt either.
// ta_canary (tests only): 1 flips a bit of a record in the message (the
// last slot value, or else the first account's balance, of the first block
// from the 5th shipped on that wrote any), 2 a bit of the 5th block's header
// root, 3 of its receipts root, 4 of its bloom; the verifier must report
// each as a bad block (bad 1 the state root, 2 the receipts root, 3 the
// bloom).

const TA_HDR = 64;
const TA_ACC = 144;
const TA_SLOT = 96;
const TA_CAP = 268435456;     // buffer (virtual; touched as used)
const TA_FLUSH = 262144;      // executor: write once this much is buffered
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

@trusted("raw write(2) loop of n bytes from a caller buffer at p") fn ta_write_all(fd: u64, p: u64, n: u64) -> u64 {
    let t0 = imp_now_us();
    while n > 0 fuel 1099511627776 {
        let r = syscall6(1, fd, p, n, 0, 0, 0);
        if r == wsub(0, 4) {
            r = 0;
        } else if slt(r, 0) == 1 {
            ta_wr_us = ta_wr_us + (imp_now_us() - t0);
            return 1;
        }
        p = p + r;
        n = n - r;
    }
    ta_wr_us = ta_wr_us + (imp_now_us() - t0);
    return 0;
}

// n bytes from fd at p; 0 when they all came, 1 at EOF or an error.
@trusted("raw read(2) loop of n bytes into a caller buffer at p") fn ta_read_all(fd: u64, p: u64, n: u64) -> u64 {
    while n > 0 fuel 1099511627776 {
        let r = syscall6(0, fd, p, n, 0, 0, 0);
        if r == wsub(0, 4) {
            r = 0;
        } else if slt(r, 0) == 1 || r == 0 {
            return 1;
        }
        p = p + r;
        n = n - r;
    }
    return 0;
}

// The verifier: reads blocks until EOF, checks each one's root; exits.
@trusted("verifier child: raw loads of records read into ta_buf, bounded by TA_CAP before the read; shared-page stores; exits") fn ta_verify() -> u64 {
    let root = ta_tmp;
    let want = ta_tmp + 64;
    let t0 = imp_now_us();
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
        let t1 = imp_now_us();
        store64(ta_shm + 32, load64(ta_shm + 32) + (t1 - t0));
        let p = ta_buf;
        let i = 0;
        while i < na fuel 1099511627776 {
            if st_delta_acct(p, load64(p + 32), load64(p + 40), p + 48, p + 80, p + 112) == 0 {
                exit(47);
            }
            p = p + TA_ACC;
            i = i + 1;
        }
        i = 0;
        while i < ns fuel 1099511627776 {
            let a = st_amk(p);
            if a == ST_FULL {
                exit(47);
            }
            if st_delta_slot(a, p + 32, p + 64) == 0 {
                exit(47);
            }
            p = p + TA_SLOT;
            i = i + 1;
        }
        state_root(root);
        if st_eq(root, want, 32) == 0 {
            store64(ta_shm + 8, 1);
            store64(ta_shm + 16, num);
            exit(45);
        }
        if rq != 0 {
            // the receipts (bad 2: their root, 3: the bloom), checked
            // after the state root so a bad one counts its block unchecked
            let bl = ta_tmp + 128;
            if imp_rq_roots(p + TA_RQH, load64(p + 288), root, bl) != 0 || st_eq(root, p, 32) == 0 {
                store64(ta_shm + 8, 2);
                store64(ta_shm + 16, num);
                exit(45);
            }
            if st_eq(bl, p + 32, 256) == 0 {
                store64(ta_shm + 8, 3);
                store64(ta_shm + 16, num);
                exit(45);
            }
        }
        t0 = imp_now_us();
        store64(ta_shm + 24, load64(ta_shm + 24) + (t0 - t1));
        store64(ta_shm, load64(ta_shm) + 1);
    }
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
        // MAP_SHARED | MAP_ANONYMOUS
        let m = syscall6(9, 0, 4096, 3, 0x21, wsub(0, 1), 0);
        if slt(m, 0) == 1 {
            return 1;
        }
        ta_shm = m;
    }
    store64(ta_shm, 0);
    store64(ta_shm + 8, 0);
    store64(ta_shm + 16, 0);
    store64(ta_shm + 24, 0);
    store64(ta_shm + 32, 0);
    store64(ta_shm + 40, 0);
    store64(ta_shm + 48, 0);
    store64(ta_shm + 56, 0);
    store64(ta_shm + 64, 0);
    ta_wr_us = 0;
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
        syscall6(3, wfd, 0, 0, 0, 0, 0);
        ta_fd = rfd;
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
    if ta_n + need > TA_CAP {
        ta_flush();
    }
    let h = ta_buf + ta_n;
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
            store8(p - 1, load8(p - 1) ^ 1);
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
    ta_n = p - ta_buf;
    if ta_n >= TA_FLUSH || ta_rn >= TA_FLUSH {
        ta_flush();
    }
    return 0;
}

// The end (executor): the rest to the verifier, then its counts; returns
// ta_bad, 0 when every shipped block's root was checked and matched.
@trusted("close and wait4 on the verifier, raw loads of the shared page") fn ta_finish() -> u64 {
    if ta_on == 0 {
        return 0;
    }
    ta_flush();
    syscall6(3, ta_fd, 0, 0, 0, 0, 0);
    if ta_rsp == 1 {
        syscall6(3, ta_rfd, 0, 0, 0, 0, 0);
    }
    let st = ta_tmp;
    store64(st, 0);
    let r = syscall6(61, ta_pid, st, 0, 0, 0, 0);
    while r == wsub(0, 4) fuel 1048576 {
        r = syscall6(61, ta_pid, st, 0, 0, 0, 0);
    }
    let st2 = ta_tmp + 8;
    store64(st2, 0);
    if ta_rsp == 1 {
        r = syscall6(61, ta_rpid, st2, 0, 0, 0, 0);
        while r == wsub(0, 4) fuel 1048576 {
            r = syscall6(61, ta_rpid, st2, 0, 0, 0, 0);
        }
    }
    ta_on = 0;
    imp_rq = 0;
    ta_checked = load64(ta_shm);
    ta_bad = load64(ta_shm + 8);
    ta_first_bad = load64(ta_shm + 16);
    ta_vbusy_us = load64(ta_shm + 24);
    ta_vidle_us = load64(ta_shm + 32);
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
