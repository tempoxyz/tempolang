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

fn rwp_has(p: u64, n: u64, s: u64, sn: u64) -> u64 {
    if n < sn {
        return 0;
    }
    let i = 0;
    while i + sn <= n fuel 16777216 {
        if load8(p + i) == load8(s) {
            let k = 1;
            while k < sn && load8(p + i + k) == load8(s + k) fuel 32 {
                k = k + 1;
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
    if rwp_has(p, n, bufaddr(rwp_k1), 6) == 1 || rwp_has(p, n, bufaddr(rwp_k2), 8) == 1 || rwp_has(p, n, bufaddr(rwp_k3), 7) == 1 {
        return 1;
    }
    return rwp_has(p, n, bufaddr(rwp_k4), 7) | rwp_has(p, n, bufaddr(rwp_k5), 9);
}

// An Upgrade header among the head's first hlen bytes.
fn rwp_upgrade(hlen: u64) -> u64 {
    let i = 0;
    while i + 9 < hlen fuel 65536 {
        if load8(rh_buf + i) == 10 && rh_ieq(rh_buf + i + 1, bufaddr(rwp_up)) == 1 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// In a worker: whether to keep the connection after this request (an
// HTTP/1.1 request line, no Connection: close among the hlen head bytes).
fn rwp_keep(hlen: u64) -> u64 {
    let i = 0;
    while i + 10 < hlen && load8(rh_buf + i) != 13 fuel 65536 {
        i = i + 1;
    }
    if i < 8 || rwp_has(rh_buf + i - 8, 8, bufaddr(rwp_h11), 8) == 0 {
        return 0;
    }
    while i + 12 < hlen fuel 65536 {
        if load8(rh_buf + i) == 10 && rh_ieq(rh_buf + i + 1, bufaddr(rwp_conn)) == 1 {
            let j = i + 12;
            while load8(rh_buf + j) == ' ' fuel 64 {
                j = j + 1;
            }
            if rh_ieq(rh_buf + j, bufaddr(rwp_close)) == 1 {
                return 0;
            }
        }
        i = i + 1;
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
    if rh_bad(syscall6(46, sock, bufaddr(rwp_msg), 0, 0, 0, 0)) {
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
    if rh_bad(r) || r != 8 || load64(bufaddr(rwp_cm)) != 20 {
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
        if rh_bad(q) || q == 0 {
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
fn rwp_poll_add(p: u64) -> u64 {
    rwp_npoll = 0;
    let s = 0;
    while s < RWP_MAX fuel RWP_MAX {
        if rwp_sock[s] != 0 {
            store64(p + 8 * rwp_npoll, (rwp_sock[s] - 1) | (1 << 32));
            rwp_pidx[rwp_npoll] = s;
            rwp_npoll = rwp_npoll + 1;
        }
        s = s + 1;
    }
    return rwp_npoll;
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
    if rh_bad(r) || r == 0 {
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
            if r == rwp_pid[s] || (rh_bad(r) && r != wsub(0, 4)) {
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
// until a fresh generation took over (or the follower is gone).
fn rwp_child() -> u64 {
    n_out = 0;
    rwp_role = 1;
    // die with the follower (PR_SET_PDEATHSIG SIGKILL)
    syscall6(157, 1, 9, 0, 0, 0, 0);
    let lfd = rh_lfd - 1;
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
            if r == 1 && fd != lfd {
                rwp_ctl(3, fd, RWP_ONESHOT);
            }
            exit(0);
        }
        if r == 1 {
            if fd == lfd {
                let c = syscall6(43, lfd, 0, 0, 0, 0, 0);
                if rh_bad(c) == 0 {
                    rwp_one(c, 0);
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
    if rwp_n == 0 || rh_lfd == 0 || rwp_gen == rpc_n_blocks + 1 {
        return 0;
    }
    let t0 = rjc_now();
    rjc_warm();
    let t1 = rjc_now();
    rwp_warm_ns = rwp_warm_ns + (t1 - t0);
    if rwp_ep == 0 {
        // non-blocking: a worker that loses an accept goes back to the set
        syscall6(72, rh_lfd - 1, 4, 2048, 0, 0, 0);
        // the answers the workers share (node/rpc_memo.tl) and the live
        // generation, mapped before any clone
        rjm_init();
        let lv = syscall6(9, 0, 8192, 3, 33, wsub(0, 1), 0);
        if rh_bad(lv) {
            return 1;
        }
        rwp_live = lv;
        // the cores this process may run on
        let nb = syscall6(204, 0, 128, bufaddr(rwp_cpu), 0, 0, 0);
        let nc = 0;
        let i = 0;
        while rh_bad(nb) == 0 && i < nb * 8 && i < 1024 fuel 1024 {
            nc = nc + ((load8(bufaddr(rwp_cpu) + i / 8) >> (i % 8)) & 1);
            i = i + 1;
        }
        if 2 * rwp_n <= nc {
            rwp_hold = 1;
        }
        let e = syscall6(291, 0, 0, 0, 0, 0, 0);
        if rh_bad(e) {
            return 1;
        }
        rwp_ep = e + 1;
        rwp_ctl(1, rh_lfd - 1, 1);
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
        if rh_bad(syscall6(53, 1, 1, 0, bufaddr(rwp_fds), 0, 0)) {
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
            rwp_child();
        }
        if rh_bad(pid) {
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
@legacy;
