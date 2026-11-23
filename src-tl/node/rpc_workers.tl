// Read workers for the follower's JSON-RPC (node/rpc_http.tl): with
// "H <port> <ring> <code> <k>" (k > 0) k worker processes answer HTTP in
// parallel, each from a copy-on-write image of the follower at its newest
// block (a read snapshot no import touches). Per head (rh_wait) the
// follower forks the fresh generation first, then retires the live one (a
// generation word in MAP_SHARED memory: an old worker exits at its next
// event), so no request waits on the forks. Workers are cloned with
// CLONE_FILES (one file table, not memory) and take connections from one
// shared epoll set: the listener and each kept connection (EPOLLONESHOT),
// so a ready connection goes to an idle worker and none waits behind a busy
// one or for a hand-over. With a core for every two workers (rwp_hold),
// while another worker idles in the set a worker that answered a kept
// connection holds it for its next request (poll, RWP_HOLD ms) instead of
// handing it back, so the connection stays on one warm worker and core and
// its requests touch no shared epoll state. WebSocket upgrades and requests on the follower's own state
// (rwp_main_only) go to it over the worker's socket (SCM_RIGHTS) with the
// bytes read; it answers them and puts a kept connection back in the set. Call, proof and trace answers are shared through memory
// mapped MAP_SHARED before the first clone (node/rpc_memo.tl; a worker
// writes the partition of its slot). Workers die with the follower (PR_SET_PDEATHSIG). Raw
// syscalls: socketpair 53, clone 56, wait4 61, fcntl 72, sendmsg 46,
// recvmsg 47, epoll_wait 232, epoll_ctl 233, epoll_create1 291, prctl 157,
// getppid 110, mmap 9, sched_getaffinity 204. Names rwp_.
//
// Front workers (a validator's RPC, node/val_rpc.tl rfr_on): one generation,
// forked once (rwp_front), that read and answer the HTTP of
// eth_sendRawTransaction requests themselves: each call's hex is decoded,
// hashed, decoded as a transaction and its sender recovered in the worker
// (rfr_stage), then the calls go in order to the validator over the
// worker's ring in MAP_SHARED memory (rfr_ent: the raw bytes, hash and
// sender), whose thread only admits them (node/val_rpc.tl vr_fr_drain:
// node/rpc_pool.tl's pl_admit, taking the sender found here) and writes
// each result back; the worker then answers the request (rfr_answer).
// A request with any other method, or a transaction over RFR_RAW bytes, is
// handed to the validator whole, as the read workers hand theirs. Names
// rfr_.

const RWP_MAX = 64;
const RWP_ONESHOT = 1073741825;  // EPOLLIN | EPOLLONESHOT
const RWP_HOLD = 1;              // ms a worker waits on a kept connection
var rwp_n: u64;              // workers per generation, 0: none
var rwp_role: u64;           // 1 in a worker
var rwp_gen: u64;            // rpc_n_blocks + 1 of the live generation, 0 none
var rwp_ep: u64;             // the shared epoll set + 1
var rwp_live: u64;           // MAP_SHARED: the live generation, then a cache line per slot (1: idle in the set)
var rwp_seq: u64;            // generations forked
var rwp_mg: u64;             // in a worker: its generation
var rwp_ms: u64;             // in a worker: its slot
var rwp_hold: u64;           // 1: workers hold kept connections (2 k <= the cores)
var rwp_cpu: [u8; 128];
var rwp_sock: [u64; 64];     // follower ends of the workers' sockets + 1
var rwp_wsk: [u64; 64];      // worker ends + 1 (the file table is shared)
var rwp_pid: [u64; 64];      // their pids (0: reaped)
var rwp_ret: [u64; 64];      // 1: told to retire
var rwp_wsock: u64;          // in a worker: its socket
var rwp_ppid: u64;           // in a worker: the follower's pid
var rwp_fds: [u8; 8];
var rwp_msg: [u8; 64];
var rwp_iov: [u8; 16];
var rwp_cm: [u8; 24];
var rwp_len: [u8; 8];
var rwp_st: [u8; 8];
var rwp_ev: [u8; 16];
var rwp_pf: [u8; 8];
var rwp_npoll: u64;
var rwp_sgen: [u64; 64];     // the generation of each socket's worker
var rwp_conn: [u8; 24] = "connection:";
var rwp_close: [u8; 8] = "close";
var rwp_h11: [u8; 16] = "HTTP/1.1";
var rwp_pidx: [u64; 64];     // poll entry -> rwp_sock slot
var rwp_up: [u8; 16] = "upgrade:";
var rwp_k1: [u8; 8] = "Filter";
var rwp_k2: [u8; 16] = "eth_send";
var rwp_k3: [u8; 8] = "txpool_";
var rwp_k4: [u8; 16] = "pending";
var rwp_k5: [u8; 16] = "subscribe";

const RFR_N = 1024;          // ring entries per front worker (a power of two)
const RFR_ES = 12288;        // entry bytes: header, error message, error data, raw bytes
const RFR_RAW = 3840;        // raw transaction bytes an entry holds
const RFR_MAXB = 4096;       // calls of one request a front worker answers itself
var rwp_front: u64;          // 1: front workers (no generations, sendRawTransaction only)
var rfr_ring: u64;           // MAP_SHARED: per worker two cache lines (posted, done), then its entries
var rfr_stg: u64;            // in a worker: the request's entries, staged
@capacity(RFR_MAXB, drop) var rfr_ns: u64;   // staged (full: the request goes to the validator)
var rfr_k: u64;              // answering: the next staged entry
var rfr_ph: u64;             // 1 staging, 2 answering, 0 neither
var rfr_main: u64;           // 1: the request goes to the validator
var rfr_post: u64;           // in a worker: entries posted on its ring
var rfr_ts: [u8; 16];

// Whether the sn bytes at s occur in the n bytes at p (the first 2^24
// starts only).
@total @span(p, n, s, sn) fn rwp_has(p: u64, n: u64, s: u64, sn: u64) -> u64 {
    if n < sn || sn == 0 || sn > 32 {
        return 0;
    }
    let i = 0;
    while i < n && i < 16777216 fuel 16777216 {
        if n - i < sn {
            return 0;
        }
        if load8(p + i) == load8(s) {
            let k = 1;
            let j = i + 1;
            while k < sn && j < n && load8(p + j) == load8(s + k) fuel 32 {
                k = k + 1;
                j = j + 1;
            }
            if k == sn {
                return 1;
            }
        }
        i = i + 1;
    }
    return 0;
}

fn rwp_main_only(p: u64, n: u64) -> u64 {
    if rwp_front == 1 {
        return rfr_stage(p, n);
    }
    if rwp_has(p, n, bufaddr(rwp_k1), 6) == 1 || rwp_has(p, n, bufaddr(rwp_k2), 8) == 1 || rwp_has(p, n, bufaddr(rwp_k3), 7) == 1 {
        return 1;
    }
    return rwp_has(p, n, bufaddr(rwp_k4), 7) | rwp_has(p, n, bufaddr(rwp_k5), 9);
}

// An Upgrade header among the head's first hlen bytes.
fn rwp_upgrade(hlen: u64) -> u64 {
    let i = 0;
    while i + 9 < hlen fuel 65536 {
        if load8(rh_buf + i) == 10 && rh_ieq(rh_buf + i + 1, RH_BUF - i - 1, bufaddr(rwp_up), 16) == 1 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// In a worker: whether to keep the connection after this request (an
// HTTP/1.1 request line, no Connection: close among the hlen head bytes).
@total fn rwp_keep(hlen: u64) -> u64 {
    if rh_buf == 0 || hlen > RH_BUF {
        return 0;
    }
    let b = mem_sl(rh_buf, RH_BUF, 0, RH_BUF);
    let i = 0;
    while i + 10 < hlen && i < 65536 && mem_ld8(b, RH_BUF, i) != 13 fuel 65536 {
        i = i + 1;
    }
    if i < 8 || rwp_has(mem_sl(b, RH_BUF, i - 8, 8), 8, bufaddr(rwp_h11), 8) == 0 {
        return 0;
    }
    let t = 0;
    while i + 12 < hlen && t < 65536 fuel 65536 {
        let rn = RH_BUF - i - 1;
        if mem_ld8(b, RH_BUF, i) == 10 && rh_ieq(mem_sl(b, RH_BUF, i + 1, rn), rn, bufaddr(rwp_conn), 24) == 1 {
            let j = i + 12;
            let u = 0;
            while u < 64 && j < RH_BUF && mem_ld8(b, RH_BUF, j) == ' ' fuel 64 {
                j = j + 1;
                u = u + 1;
            }
            let jn = RH_BUF - j;
            if j < RH_BUF && rh_ieq(mem_sl(b, RH_BUF, j, jn), jn, bufaddr(rwp_close), 8) == 1 {
                return 0;
            }
        }
        i = i + 1;
        t = t + 1;
    }
    return 1;
}

// sendmsg of the 8 bytes n with fd attached on sock.
fn rwp_sendfd(sock: u64, fd: u64, n: u64) -> u64 {
    store64(bufaddr(rwp_len), n);
    store64(bufaddr(rwp_iov), bufaddr(rwp_len));
    store64(bufaddr(rwp_iov) + 8, 8);
    let i = 0;
    while i < 64 fuel 64 {
        rwp_msg[i] = 0;
        i = i + 1;
    }
    store64(bufaddr(rwp_msg) + 16, bufaddr(rwp_iov));
    store64(bufaddr(rwp_msg) + 24, 1);
    store64(bufaddr(rwp_msg) + 32, bufaddr(rwp_cm));
    store64(bufaddr(rwp_msg) + 40, 24);
    // cmsghdr { len 20, SOL_SOCKET 1, SCM_RIGHTS 1, fd }
    store64(bufaddr(rwp_cm), 20);
    store64(bufaddr(rwp_cm) + 8, 1 | (1 << 32));
    store64(bufaddr(rwp_cm) + 16, fd);
    if sk_bad(syscall6(46, sock, bufaddr(rwp_msg), 0, 0, 0, 0)) {
        return 1;
    }
    return 0;
}

// recvmsg of 8 bytes and an fd on sock: the fd + 1 (0: none), the 8 bytes
// in rwp_len.
fn rwp_recvfd(sock: u64) -> u64 {
    store64(bufaddr(rwp_iov), bufaddr(rwp_len));
    store64(bufaddr(rwp_iov) + 8, 8);
    let i = 0;
    while i < 64 fuel 64 {
        rwp_msg[i] = 0;
        i = i + 1;
    }
    i = 0;
    while i < 24 fuel 24 {
        rwp_cm[i] = 0;
        i = i + 1;
    }
    store64(bufaddr(rwp_msg) + 16, bufaddr(rwp_iov));
    store64(bufaddr(rwp_msg) + 24, 1);
    store64(bufaddr(rwp_msg) + 32, bufaddr(rwp_cm));
    store64(bufaddr(rwp_msg) + 40, 24);
    let r = syscall6(47, sock, bufaddr(rwp_msg), 0, 0, 0, 0);
    if sk_bad(r) || r != 8 || load64(bufaddr(rwp_cm)) != 20 {
        return 0;
    }
    return (load64(bufaddr(rwp_cm) + 16) & 4294967295) + 1;
}

// In a worker: fd and its n bytes read to the follower. 3: handed off.
fn rwp_handoff(fd: u64, n: u64) -> u64 {
    if rwp_sendfd(rwp_wsock, fd, n) != 0 {
        return 1;
    }
    rh_write(rwp_wsock, rh_buf, n);
    return 3;
}

// node/rpc_http.tl rh_serve's request on fd (n bytes read, its head hlen).
// With p 0 (a read worker, its head read): rwp_handoff's result when it
// asks for a WebSocket, else 0. Else its body p..p+pn: in a read worker
// handed to the follower (rwp_handoff's result) when it calls a method only
// the follower serves (rwp_main_only); else answered into rj (rfr_handle)
// and 0.
fn rwp_req(fd: u64, n: u64, hlen: u64, p: u64, pn: u64) -> u64 {
    if p == 0 {
        if rwp_upgrade(hlen) == 1 {
            return rwp_handoff(fd, n);
        }
        return 0;
    }
    if rwp_role == 1 && rwp_main_only(p, pn) == 1 {
        return rwp_handoff(fd, n);
    }
    rfr_handle(p, pn);
    return 0;
}

// The follower: a handed-off request on a worker's socket, served here.
fn rwp_recv(s: u64) -> u64 {
    let sock = rwp_sock[s] - 1;
    let fd1 = rwp_recvfd(sock);
    if fd1 == 0 {
        return 0;
    }
    let fd = fd1 - 1;
    let n = load64(bufaddr(rwp_len));
    if n == 0 || n > RH_BUF {
        syscall6(3, fd, 0, 0, 0, 0, 0);
        return 0;
    }
    let k = 0;
    while k < n fuel 16777216 {
        let q = syscall6(0, sock, rh_buf + k, n - k, 0, 0, 0);
        if sk_bad(q) || q == 0 {
            syscall6(3, fd, 0, 0, 0, 0, 0);
            return 0;
        }
        k = k + q;
    }
    rh_pre = n;
    // a kept connection goes back to the workers' set for its next request
    rh_keep_ok = 1;
    let r = rh_serve_all(fd);
    rh_keep_ok = 0;
    if r == 4 {
        rwp_ctl(1, fd, RWP_ONESHOT);
    } else if r != 2 {
        syscall6(3, fd, 0, 0, 0, 0, 0);
    }
    return 1;
}

// pollfds for the workers' sockets at p; returns how many.
@total fn rwp_poll_add() -> u64 {
    let k = 0;
    let s = 0;
    while s < RWP_MAX fuel RWP_MAX {
        if rwp_sock[s] != 0 && k < RWP_MAX {
            mem_st64(bufaddr(rh_pfd), RH_PN, 2 + k, wsub(rwp_sock[s], 1) | (1 << 32));
            rwp_pidx[k] = s;
            k = k + 1;
        }
        s = s + 1;
    }
    rwp_npoll = k;
    return k;
}

fn rwp_poll_done(p: u64) -> u64 {
    let i = 0;
    while i < rwp_npoll fuel RWP_MAX {
        if ((load64(p + 8 * i) >> 48) & 65535) != 0 {
            rwp_recv(rwp_pidx[i]);
        }
        i = i + 1;
    }
    rwp_reap();
    return 0;
}

// Whether fd is readable now.
fn rwp_ready(fd: u64) -> u64 {
    store64(bufaddr(rwp_pf), fd | (1 << 32));
    let r = syscall6(7, bufaddr(rwp_pf), 1, 0, 0, 0, 0);
    if sk_bad(r) || r == 0 {
        return 0;
    }
    return 1;
}

// The follower: workers that exited, their sockets closed (a hand-off
// they sent before exiting is served first).
fn rwp_reap() -> u64 {
    let s = 0;
    while s < RWP_MAX fuel RWP_MAX {
        if rwp_pid[s] != 0 {
            let r = syscall6(61, rwp_pid[s], bufaddr(rwp_st), 1, 0, 0, 0);
            if r == rwp_pid[s] || (sk_bad(r) && r != wsub(0, 4)) {
                rwp_pid[s] = 0;
                let k = 0;
                while rwp_sock[s] != 0 && k < 64 && rwp_ready(rwp_sock[s] - 1) == 1 fuel 64 {
                    if rwp_recv(s) == 0 {
                        break;
                    }
                    k = k + 1;
                }
                if rwp_sock[s] != 0 {
                    syscall6(3, rwp_sock[s] - 1, 0, 0, 0, 0, 0);
                }
                if rwp_wsk[s] != 0 {
                    syscall6(3, rwp_wsk[s] - 1, 0, 0, 0, 0, 0);
                }
                rwp_sock[s] = 0;
                rwp_wsk[s] = 0;
                rwp_ret[s] = 0;
            }
        }
        s = s + 1;
    }
    return 0;
}

// epoll_ctl(op) of fd in the shared set with events ev (data: the fd).
fn rwp_ctl(op: u64, fd: u64, ev: u64) -> u64 {
    // struct epoll_event { u32 events; u64 data; } (packed)
    store64(bufaddr(rwp_ev), ev | (fd << 32));
    store64(bufaddr(rwp_ev) + 8, 0);
    return syscall6(233, rwp_ep - 1, op, fd, bufaddr(rwp_ev), 0, 0);
}

// In a worker: whether a fresh generation took over.
fn rwp_old() -> u64 {
    if load64(rwp_live) > rwp_mg {
        return 1;
    }
    return 0;
}

// In a worker: whether another worker waits in the shared set (so a ready
// connection there does not wait on this one).
fn rwp_idle() -> u64 {
    let i = 1;
    while i < RWP_MAX fuel RWP_MAX {
        if load64(rwp_live + 64 + 64 * ((rwp_ms + i) % RWP_MAX)) != 0 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// In a worker: requests on connection c (armed 1: a kept connection the
// set already holds) while it is held; a kept one then goes back to the
// set for any worker.
fn rwp_one(c: u64, armed: u64) -> u64 {
    let r = rh_serve_all(c);
    while r == 4 && rwp_hold == 1 && rwp_old() == 0 && rwp_idle() == 1 fuel 1000000000000 {
        store64(bufaddr(rwp_pf), c | (1 << 32));
        if syscall6(7, bufaddr(rwp_pf), 1, RWP_HOLD, 0, 0, 0) != 1 || rwp_old() == 1 {
            break;
        }
        r = rh_serve_all(c);
    }
    if r == 4 {
        if armed == 1 {
            rwp_ctl(3, c, RWP_ONESHOT);
        } else {
            rwp_ctl(1, c, RWP_ONESHOT);
        }
        return 0;
    }
    if armed == 1 {
        rwp_ctl(2, c, 0);
    }
    syscall6(3, c, 0, 0, 0, 0, 0);
    return 0;
}

// In a worker: take ready connections from the shared set and answer them
// until a fresh generation took over (or the follower is gone). A connection
// it accepts is answered at once only when its request is already here;
// otherwise it goes into the set (one-shot) until it is readable, since a
// client that opens connections ahead (txgen's pool, up to --max-concurrent)
// would hold the worker in rh_serve's read for the 5 s receive timeout per
// idle connection while every other client waits.
fn rwp_child() -> u64 {
    n_out = 0;
    rwp_role = 1;
    // die with the follower (PR_SET_PDEATHSIG SIGKILL), at once when it
    // died before the prctl
    syscall6(157, 1, 9, 0, 0, 0, 0);
    if syscall6(110, 0, 0, 0, 0, 0, 0) != rwp_ppid {
        syscall6(231, 9, 0, 0, 0, 0, 0);
    }
    let lfd = rh_lfd - 1;
    let lfd2 = 4294967295;
    if rh_lfd2 != 0 {
        lfd2 = rh_lfd2 - 1;
    }
    let ev = arena_alloc(16);
    let idle = rwp_live + 64 + 64 * rwp_ms;
    while 1 fuel 1000000000000 {
        store64(idle, 1);
        let r = syscall6(232, rwp_ep - 1, ev, 1, 50, 0, 0);
        store64(idle, 0);
        let fd = 0;
        if r == 1 {
            fd = load64(ev + 4) & 4294967295;
        }
        if rwp_old() == 1 || (r != 1 && syscall6(110, 0, 0, 0, 0, 0, 0) != rwp_ppid) {
            // retired: an event taken goes back for the next generation
            if r == 1 && fd != lfd && fd != lfd2 {
                rwp_ctl(3, fd, RWP_ONESHOT);
            }
            exit(0);
        }
        if r == 1 {
            if fd == lfd || fd == lfd2 {
                let c = syscall6(43, fd, 0, 0, 0, 0, 0);
                if sk_bad(c) == 0 {
                    if rwp_ready(c) == 1 { rwp_one(c, 0); } else { rwp_ctl(1, c, RWP_ONESHOT); }
                }
            } else {
                rwp_one(fd, 1);
            }
        }
    }
    return 0;
}

// The follower, about to wait for input: a fresh generation when the head
// moved, then the live one retired; timed for the summary line.
var rwp_gens: u64;
var rwp_warm_ns: u64;
var rwp_fork_ns: u64;
var rwp_fork_max: u64;
fn rwp_fresh() -> u64 {
    if rwp_n == 0 || rh_lfd == 0 || (rwp_front == 0 && rwp_gen == rpc_n_blocks + 1) || (rwp_front == 1 && rwp_gen != 0) {
        return 0;
    }
    let t0 = rjc_now();
    if rwp_front == 0 {
        rjc_warm();
    }
    let t1 = rjc_now();
    rwp_warm_ns = rwp_warm_ns + (t1 - t0);
    if rwp_ep == 0 {
        // non-blocking: a worker that loses an accept goes back to the set
        syscall6(72, rh_lfd - 1, 4, 2048, 0, 0, 0);
        if rh_lfd2 != 0 {
            syscall6(72, rh_lfd2 - 1, 4, 2048, 0, 0, 0);
        }
        // the answers the workers share (node/rpc_memo.tl) and the live
        // generation, mapped before any clone
        if rwp_front == 0 {
            rjm_init();
        } else {
            // the front workers' rings (shared, so mapped before any clone)
            let rg = syscall6(9, 0, 128 * RWP_MAX + rwp_n * RFR_N * RFR_ES, 3, 33, wsub(0, 1), 0);
            if sk_bad(rg) {
                return 1;
            }
            rfr_ring = rg;
        }
        let lv = syscall6(9, 0, 8192, 3, 33, wsub(0, 1), 0);
        if sk_bad(lv) {
            return 1;
        }
        rwp_live = lv;
        // the cores this process may run on
        let nb = syscall6(204, 0, 128, bufaddr(rwp_cpu), 0, 0, 0);
        let nc = 0;
        let i = 0;
        while sk_bad(nb) == 0 && i < nb * 8 && i < 1024 fuel 1024 {
            nc = nc + ((load8(bufaddr(rwp_cpu) + i / 8) >> (i % 8)) & 1);
            i = i + 1;
        }
        if 2 * rwp_n <= nc {
            rwp_hold = 1;
        }
        let e = syscall6(291, 0, 0, 0, 0, 0, 0);
        if sk_bad(e) {
            return 1;
        }
        rwp_ep = e + 1;
        rwp_ctl(1, rh_lfd - 1, 1);
        if rh_lfd2 != 0 {
            rwp_ctl(1, rh_lfd2 - 1, 1);
        }
    }
    rwp_reap();
    flush();
    let me = syscall6(39, 0, 0, 0, 0, 0, 0);
    rwp_seq = rwp_seq + 1;
    let g = rwp_seq;
    let k = 0;
    while k < rwp_n fuel RWP_MAX {
        let s = 0;
        while s < RWP_MAX && rwp_pid[s] != 0 fuel RWP_MAX {
            s = s + 1;
        }
        if s == RWP_MAX {
            break;
        }
        if sk_bad(syscall6(53, 1, 1, 0, bufaddr(rwp_fds), 0, 0)) {
            break;
        }
        let a = load64(bufaddr(rwp_fds)) & 4294967295;
        let b = load64(bufaddr(rwp_fds)) >> 32;
        // clone(CLONE_FILES | SIGCHLD): copy-on-write memory, one file table
        let pid = syscall6(56, 1024 | 17, 0, 0, 0, 0, 0);
        if pid == 0 {
            rwp_wsock = b;
            rwp_ppid = me;
            rwp_mg = g;
            rwp_ms = s;
            rjm_me = s;    // node/rpc_memo.tl: the slot's partition
            rfr_post = 0;
            // a front worker forks before the node set up its generated
            // code (exec/pc_jit.tl): its recoveries and hashes build their own
            if rwp_front == 1 {
                pc_jit_init();
            }
            rwp_child();
        }
        if sk_bad(pid) {
            syscall6(3, a, 0, 0, 0, 0, 0);
            syscall6(3, b, 0, 0, 0, 0, 0);
            break;
        }
        rwp_sock[s] = a + 1;
        rwp_wsk[s] = b + 1;
        rwp_pid[s] = pid;
        rwp_ret[s] = 0;
        rwp_sgen[s] = g;
        k = k + 1;
    }
    // the fresh generation answers from here on: retire the rest
    if k > 0 {
        store64(rwp_live, g);
        let s2 = 0;
        while s2 < RWP_MAX fuel RWP_MAX {
            if rwp_pid[s2] != 0 && rwp_sgen[s2] != g {
                rwp_ret[s2] = 1;
            }
            s2 = s2 + 1;
        }
    }
    rwp_gen = rpc_n_blocks + 1;
    let df = rjc_now() - t1;
    rwp_gens = rwp_gens + 1;
    rwp_fork_ns = rwp_fork_ns + df;
    if df > rwp_fork_max {
        rwp_fork_max = df;
    }
    return 0;
}

// ---- front workers ---------------------------------------------------------

// Worker s's ring: its header (the entries it posted at +0, the ones the
// validator answered at +64), and its entry for position i.
fn rfr_hdr(s: u64) -> u64 {
    return rfr_ring + 128 * s;
}

fn rfr_ent(s: u64, i: u64) -> u64 {
    return rfr_ring + 128 * RWP_MAX + (s * RFR_N + (i & (RFR_N - 1))) * RFR_ES;
}

// An entry (rfr_ent, rfr_stg): n at +0, flags at +8 (1: the sender at +48
// was recovered), the hash at +16; the validator's answer: pl_admit's
// result at +72, then the error's sign, code, message length, data flag,
// data kind and data length at +80..+120, the message at +256, the data at
// +4352; the raw bytes at +8448.
const RFR_EMSG = 256;
const RFR_EDATA = 4352;
const RFR_EBYTES = 8448;

// In a worker: waits (at most 5 ms) for the validator to answer past done
// d of its ring's header h: futex(2) FUTEX_WAIT on the done word (shared:
// the ring is MAP_SHARED), which node/val_rpc.tl vr_fr_drain wakes after
// answering; a store before the wait returns at once. The validator gone:
// exit.
var rfr_naps: u64;
fn rfr_nap(h: u64, d: u64) -> u64 {
    store64(bufaddr(rfr_ts), 0);
    store64(bufaddr(rfr_ts) + 8, 5000000);
    syscall6(202, h + 64, 0, d & 4294967295, bufaddr(rfr_ts), 0, 0);
    rfr_naps = rfr_naps + 1;
    if (rfr_naps & 255) == 0 && syscall6(110, 0, 0, 0, 0, 0, 0) != rwp_ppid {
        exit(0);
    }
    return 0;
}

// The validator: worker s's waiter woken (rfr_nap).
fn rfr_wake(s: u64) -> u64 {
    return syscall6(202, rfr_hdr(s) + 64, 1, 1, 0, 0, 0);
}

// Holding under a backlog (node/val_rpc.tl vr_hold_tick): the validator
// sets the hold word (the control line after the workers' headers,
// rfr_hdr(RWP_MAX - 1); RWP_MAX - 1 workers at most) while its pool's pending
// subpool is TL_RPC_HOLD deep or more. A front worker then takes no new
// request with an eth_sendRawTransaction call: it waits on the word
// (FUTEX_WAIT, 2 ms at a time; the validator wakes it as the word clears)
// for up to rfr_hold_ms, so a client's requests wait at the RPC and its
// connections fill, instead of filling a pool the chain cannot drain or
// refusing a transaction and leaving its sender a nonce gap. A request
// still held then has every call answered "txpool is full" (-32003)
// before its hex is decoded or a sender recovered. Counted in the
// worker's header (the line it writes): requests held at +8, calls
// refused at +16, ms held at +24.
var rfr_hold_ms: u64;        // the validator's TL_RPC_HOLD_MS, set before the fork
var rfr_shed: u64;           // 1: the request's calls are refused
var rfr_hnap: u64;
var rfr_clk: [u8; 16];
// The workers fork at the H line (val_rpc.tl vr_listen), before the B line's
// imp_init allocates imp_clk: imp_now_us read a null clock there and a held
// worker died, the RPC dead for good (bj-tl-overload: 0 landed). Their own.
fn rfr_now_us() -> u64 {
    syscall6(228, 1, bufaddr(rfr_clk), 0, 0, 0, 0);
    return load64(bufaddr(rfr_clk)) * 1000000 + load64(bufaddr(rfr_clk) + 8) / 1000;
}

fn rfr_hold_word() -> u64 {
    return rfr_hdr(RWP_MAX - 1);
}

fn rfr_hold_wait(p: u64, n: u64) -> u64 {
    rfr_shed = 0;
    if rfr_ring == 0 || rwp_role != 1 {
        return 0;
    }
    let w = rfr_hold_word();
    if load64(w) == 0 || rwp_has(p, n, bufaddr(rwp_k2), 8) == 0 {
        return 0;
    }
    let h = rfr_hdr(rwp_ms);
    store64(h + 8, load64(h + 8) + 1);
    let t0 = rfr_now_us();
    let t = t0;
    while load64(w) != 0 && t - t0 < rfr_hold_ms * 1000 fuel 100000000 {
        store64(bufaddr(rfr_ts), 0);
        store64(bufaddr(rfr_ts) + 8, 2000000);
        syscall6(202, w, 0, 1, bufaddr(rfr_ts), 0, 0);
        rfr_hnap = rfr_hnap + 1;
        if (rfr_hnap & 255) == 0 && syscall6(110, 0, 0, 0, 0, 0, 0) != rwp_ppid {
            exit(0);
        }
        t = rfr_now_us();
    }
    store64(h + 24, load64(h + 24) + (t - t0) / 1000);
    if load64(w) != 0 {
        rfr_shed = 1;
    }
    return 0;
}

// The validator: the hold word set (1) or cleared (0, waking the workers).
fn rfr_hold_set(v: u64) -> u64 {
    if rfr_ring == 0 {
        return 0;
    }
    store64(rfr_hold_word(), v);
    if v == 0 {
        syscall6(202, rfr_hold_word(), 1, 2147483647, 0, 0, 0);
    }
    return 0;
}

// The validator: worker header word off summed over the front workers.
fn rfr_hold_sum(off: u64) -> u64 {
    if rfr_ring == 0 {
        return 0;
    }
    let s = 0;
    let t = 0;
    while s < rwp_n && s < RWP_MAX - 1 fuel RWP_MAX {
        t = t + load64(rfr_hdr(s) + off);
        s = s + 1;
    }
    return t;
}

// node/rpc.tl rpc_dispatch in a front worker: staging (rfr_ph 1), an
// eth_sendRawTransaction call's checks as m_send_raw makes them before
// admission, then its bytes, hash and sender staged; any other method
// sends the request to the validator. Answering (2): the staged call's
// answer from the validator.
fn rfr_dispatch(m: u64, mn: u64) -> u64 {
    if rq_eq(m, mn, rn_sendRaw) == 0 {
        rfr_main = 1;
        return rpc_fail(1, 32601, rm_nometh, 24);
    }
    // the call's place among the request's eth_sendRawTransaction calls:
    // answering one that staging staged (rfr_cs) needs no second hex decode
    let ci = rfr_ci;
    rfr_ci = rfr_ci + 1;
    if ci < RFR_MAXB {
        if rfr_ph == 2 && rfr_cs[ci] == 1 {
            return rfr_reply();
        }
        rfr_cs[ci] = 0;
    }
    pl_init();
    if rpc_np < 1 {
        return flt_no_more();
    }
    let n = rq_hex(rq_param(0, rpc_pl[0]), rpc_pl[0], pl_buf, PL_BUFCAP);
    if n == 4294967295 {
        return rpc_inv();
    }
    if n == 0 {
        return rpc_fail(1, 32602, pm_empty, 24);
    }
    if rfr_ph == 1 {
        if rfr_shed == 1 {
            let hs = rfr_hdr(rwp_ms);
            store64(hs + 16, load64(hs + 16) + 1);
            return rpc_fail(1, 32003, pm_full, 16);
        }
        if n > RFR_RAW {
            rfr_main = 1;
            return 1;
        }
        if rfr_ns == RFR_MAXB {
            rfr_main = 1;
            return 1;
        }
        let e = rfr_stg + rfr_ns * RFR_ES;
        rfr_ns = rfr_ns + 1;
        if ci < RFR_MAXB {
            rfr_cs[ci] = 1;
        }
        store64(e, n);
        store64(e + 8, 0);
        mem_copy(e + RFR_EBYTES, pl_buf, n);
        keccak256(pl_buf, n, e + 16);
        // the sender, as pl_admit would recover it (a 0x76 transaction's
        // keychain fields stay the validator's)
        // queued for the batched recovery (crypto/hooks.tl srq_*: one
        // inversion for up to EB_MAX signatures), flushed when the queue
        // fills and after the request's last call (rfr_flush)
        rs_pool_mark();
        let t = pl_decode(n);
        if t < POOL && TxType(po[t]) != TxType.Tempo {
            let pos = srq_arm(e + 48);
            let rc = recover_sender(t, e + 48);
            srq_disarm();
            if rc == IF_OK {
                if srq_n > pos && pos < 256 {
                    rfr_qi[pos] = rfr_ns;
                    if srq_full() == 1 {
                        rfr_flush();
                    }
                } else {
                    store64(e + 8, 1);
                }
            }
        }
        rs_pool_release();
        return 0;
    }
    return rfr_reply();
}

// Answering (rfr_ph 2): the next staged call's answer from the validator.
var rfr_cs: [u8; 4096];      // per call (rfr_ci): 1 staged
var rfr_ci: u64;
fn rfr_reply() -> u64 {
    let e2 = rfr_stg + rfr_k * RFR_ES;
    rfr_k = rfr_k + 1;
    if load64(e2 + 72) == 0 {
        return rj_hex(e2 + 16, 32);
    }
    rpc_fail_buf(load64(e2 + 80), load64(e2 + 88), e2 + RFR_EMSG, load64(e2 + 96));
    if load64(e2 + 104) == 1 {
        rpc_set_data(e2 + RFR_EDATA, load64(e2 + 120));
        rpc_edata_str = load64(e2 + 112);
    }
    return 1;
}

// In a front worker: the queued recoveries done; each valid one marks its
// entry's sender found (rfr_qi: the staged entry + 1 of each position).
var rfr_qi: [u64; 256];
fn rfr_flush() -> u64 {
    let n = srq_flush();
    let i = 0;
    while i < n && i < 256 fuel 256 {
        if srq_rc[i] == 0 && rfr_qi[i] != 0 {
            store64(rfr_stg + (rfr_qi[i] - 1) * RFR_ES + 8, 1);
        }
        rfr_qi[i] = 0;
        i = i + 1;
    }
    return n;
}

// In a front worker (node/rpc_http.tl rh_serve, through rwp_main_only):
// the request body p..p+n staged; 1 when the validator serves it instead.
fn rfr_stage(p: u64, n: u64) -> u64 {
    if rfr_stg == 0 {
        rfr_stg = nd_mmap(RFR_MAXB * RFR_ES);
    }
    rfr_hold_wait(p, n);
    rfr_ph = 1;
    rfr_ns = 0;
    rfr_ci = 0;
    rfr_main = 0;
    rpc_handle(p, n);
    rfr_flush();
    rfr_ph = 0;
    rfr_shed = 0;
    return rfr_main;
}

// A front worker's request as a session (tl0c/session.tl, docs/TYPESTATE.md):
// its staged admissions (a Staged: their count, 0 for none) are replayed
// on the ring exactly once, and only once checked non-zero (127): with no
// admissions staging already answered, and a replay after rfr_shed clears
// would read a previous request's entry (#644).
session FrontReq {
    -> Staged by rfr_staged;
    Staged -> by rfr_answer;
}

// The admissions rfr_stage staged for this request (0: none).
@total fn rfr_staged() -> Staged {
    return rfr_ns;
}

// In a front worker: the s staged calls posted in order on its ring as it
// has room, each answer copied back as the validator writes it, then the
// request answered into rj (node/rpc.tl rpc_handle, answering).
fn rfr_answer(s: Staged, p: u64, n: u64) -> u64 {
    let h = rfr_hdr(rwp_ms);
    let base = rfr_post;
    let pi = 0;
    let ci = 0;
    while ci < s fuel 1000000000000 {
        let moved = 0;
        let dn = load64(h + 64);
        while pi < s && rfr_post - load64(h + 64) < RFR_N fuel RFR_MAXB {
            let e = rfr_ent(rwp_ms, rfr_post);
            let st = rfr_stg + pi * RFR_ES;
            mem_copy(e, st, 72);
            mem_copy(e + RFR_EBYTES, st + RFR_EBYTES, load64(st));
            rfr_post = rfr_post + 1;
            store64(h, rfr_post);
            pi = pi + 1;
            moved = 1;
        }
        while ci < pi && load64(h + 64) > base + ci fuel RFR_MAXB {
            let e2 = rfr_ent(rwp_ms, base + ci);
            let st2 = rfr_stg + ci * RFR_ES;
            mem_copy(st2 + 72, e2 + 72, 56);
            if load64(e2 + 72) != 0 {
                mem_copy(st2 + RFR_EMSG, e2 + RFR_EMSG, load64(e2 + 96));
                if load64(e2 + 104) == 1 {
                    mem_copy(st2 + RFR_EDATA, e2 + RFR_EDATA, load64(e2 + 120));
                }
            }
            ci = ci + 1;
            moved = 1;
        }
        if moved == 0 {
            rfr_nap(h, dn);
        }
    }
    rfr_ph = 2;
    rfr_k = 0;
    rfr_ci = 0;
    rpc_handle(p, n);
    rfr_ph = 0;
    return 0;
}

// node/rpc_http.tl rh_serve: the request body answered into rj.
fn rfr_handle(p: u64, n: u64) -> u64 {
    if rwp_front == 1 && rwp_role == 1 {
        let s = rfr_staged();
        if s == 0 {
            return 0;
        }
        return rfr_answer(s, p, n);
    }
    return rpc_handle(p, n);
}

// The validator (node/val_rpc.tl): k front workers on the listener, at
// most RWP_MAX - 1 (slot RWP_MAX - 1's header line is the hold word,
// rfr_hold_word).
fn rfr_start(k: u64) -> u64 {
    if k == 0 || rh_lfd == 0 || rwp_n != 0 {
        return 0;
    }
    if k > RWP_MAX - 1 {
        k = RWP_MAX - 1;
    }
    rwp_front = 1;
    rwp_n = k;
    rwp_fresh();
    if rwp_gen == 0 || rfr_ring == 0 {
        // no worker: the validator serves its RPC itself
        rwp_front = 0;
        rwp_n = 0;
        return 0;
    }
    return rwp_n;
}
@legacy;
