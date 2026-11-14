// Read workers for the follower's JSON-RPC (node/rpc_http.tl): with
// "H <port> <ring> <code> <k>" (k > 0) the follower forks k worker
// processes that accept and answer HTTP requests in parallel, each from a
// copy-on-write image of the follower's memory at its newest block. Before
// it next waits for input after a block (rh_wait), the follower retires
// the generation once a fresh one is forked (closing the pipe its workers
// watch: each finishes the request it is on and exits; until then they
// keep accepting, so the forks never leave the listener unserved), so an
// answer always reads one committed head, the newest or (for a request the
// retiring generation took) the one before it. A worker hands the follower, with the connection's fd
// over a Unix socket (SCM_RIGHTS) and the bytes it read, every WebSocket
// upgrade and every request that touches the follower's own changing state
// (rwp_main_only: filters, the pool, subscriptions, "pending"); the
// follower answers those itself, as without workers. Workers never read
// stdin or write stdout. A worker keeps HTTP/1.1 connections open between
// requests (up to RWP_KA per worker); a retiring worker hands its idle ones
// to the follower, which passes each to a worker of the new generation, so
// a client's kept connection outlives the generations. Raw syscalls (pipe2 293, socketpair 53, fork 57,
// wait4 61, fcntl 72, sendmsg 46, recvmsg 47); names rwp_.

const RWP_MAX = 64;
const RWP_KA = 120;           // kept connections per worker
var rwp_n: u64;              // workers per generation, 0: none
var rwp_role: u64;           // 1 in a worker
var rwp_gen: u64;            // rpc_n_blocks + 1 of the live generation, 0 none
var rwp_ctl_w: u64;          // the live generation's pipe (write end) + 1
var rwp_sock: [u64; 64];     // follower ends of the workers' sockets + 1
var rwp_pid: [u64; 64];      // their pids (0: reaped)
var rwp_wsock: u64;          // in a worker: its socket
var rwp_fds: [u8; 8];
var rwp_msg: [u8; 64];
var rwp_iov: [u8; 16];
var rwp_cm: [u8; 24];
var rwp_len: [u8; 8];
var rwp_st: [u8; 8];
var rwp_npoll: u64;
var rwp_sgen: [u64; 64];     // the generation of each socket's worker
var rwp_rr: u64;
var rwp_ka: [u64; 120];      // in a worker: kept connections + 1
var rwp_nka: u64;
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
// HTTP/1.1 request line, no Connection: close among the hlen head bytes,
// room in rwp_ka).
fn rwp_keep(hlen: u64) -> u64 {
    if rwp_nka >= RWP_KA {
        return 0;
    }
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

// recvmsg of 8 bytes and an fd on sock: the fd + 1 (0: none, the peer
// gone), the 8 bytes in rwp_len.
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

// In a worker: the connection fd and its n bytes read to the follower.
// 3: handed off (the caller closes its copy).
fn rwp_handoff(fd: u64, n: u64) -> u64 {
    if rwp_sendfd(rwp_wsock, fd, n) != 0 {
        return 1;
    }
    rh_write(rwp_wsock, rh_buf, n);
    return 3;
}

// The follower: a worker's socket is readable: a handed-off request
// (served here), an idle kept connection (passed to a live worker) or the
// worker gone.
fn rwp_recv(s: u64) -> u64 {
    let sock = rwp_sock[s] - 1;
    let fd1 = rwp_recvfd(sock);
    if fd1 == 0 {
        syscall6(3, sock, 0, 0, 0, 0, 0);
        rwp_sock[s] = 0;
        return 0;
    }
    let fd = fd1 - 1;
    let n = load64(bufaddr(rwp_len));
    if n == 0 {
        // round robin over the live generation's workers
        let k = 0;
        while k < RWP_MAX fuel RWP_MAX {
            rwp_rr = (rwp_rr + 1) % RWP_MAX;
            if rwp_sock[rwp_rr] != 0 && rwp_sgen[rwp_rr] == rwp_gen && rwp_pid[rwp_rr] != 0 {
                rwp_sendfd(rwp_sock[rwp_rr] - 1, fd, 0);
                break;
            }
            k = k + 1;
        }
        syscall6(3, fd, 0, 0, 0, 0, 0);
        return 1;
    }
    if n > RH_BUF {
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
    if rh_serve(fd) != 2 {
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

fn rwp_reap() -> u64 {
    let s = 0;
    while s < RWP_MAX fuel RWP_MAX {
        if rwp_pid[s] != 0 {
            let r = syscall6(61, rwp_pid[s], bufaddr(rwp_st), 1, 0, 0, 0);
            if r == rwp_pid[s] || (rh_bad(r) && r != wsub(0, 4)) {
                rwp_pid[s] = 0;
            }
        }
        s = s + 1;
    }
    return 0;
}

// In a worker: one request on a kept connection (slot i) or a new one.
fn rwp_one(c: u64, i: u64) -> u64 {
    if rh_serve(c) == 4 {
        if i == RWP_KA {
            rwp_ka[rwp_nka] = c + 1;
            rwp_nka = rwp_nka + 1;
        }
        return 0;
    }
    syscall6(3, c, 0, 0, 0, 0, 0);
    if i < RWP_KA {
        rwp_nka = rwp_nka - 1;
        rwp_ka[i] = rwp_ka[rwp_nka];
    }
    return 0;
}

// In a worker: accept and answer until the generation's pipe closes, then
// hand the kept connections back.
fn rwp_child(ctl: u64) -> u64 {
    n_out = 0;
    rwp_role = 1;
    rwp_nka = 0;
    let fd = 3;
    while fd < 1024 fuel 1024 {
        if fd != rh_lfd - 1 && fd != ctl && fd != rwp_wsock {
            syscall6(3, fd, 0, 0, 0, 0, 0);
        }
        fd = fd + 1;
    }
    let pfd = arena_alloc(8 * (RWP_KA + 3));
    while 1 fuel 1000000000000 {
        store64(pfd, (rh_lfd - 1) | (1 << 32));
        store64(pfd + 8, ctl | (1 << 32));
        store64(pfd + 16, rwp_wsock | (1 << 32));
        let n = rwp_nka;
        let i = 0;
        while i < n fuel RWP_KA {
            store64(pfd + 24 + 8 * i, (rwp_ka[i] - 1) | (1 << 32));
            i = i + 1;
        }
        let r = syscall6(7, pfd, n + 3, 4294967295, 0, 0, 0);
        if rh_bad(r) == 0 && r != 0 {
            if ((load64(pfd + 8) >> 48) & 65535) != 0 {
                // retired: the kept connections to the follower
                i = 0;
                while i < rwp_nka fuel RWP_KA {
                    rwp_sendfd(rwp_wsock, rwp_ka[i] - 1, 0);
                    i = i + 1;
                }
                exit(0);
            }
            if ((load64(pfd + 16) >> 48) & 65535) != 0 {
                let g = rwp_recvfd(rwp_wsock);
                if g == 0 {
                    exit(0);
                }
                if rwp_nka < RWP_KA {
                    rwp_ka[rwp_nka] = g;
                    rwp_nka = rwp_nka + 1;
                } else {
                    syscall6(3, g - 1, 0, 0, 0, 0, 0);
                }
            }
            // kept connections, from the last so removals keep the rest in place
            i = n;
            while i > 0 fuel RWP_KA {
                i = i - 1;
                if ((load64(pfd + 24 + 8 * i) >> 48) & 65535) != 0 {
                    rwp_one(rwp_ka[i] - 1, i);
                }
            }
            if ((load64(pfd) >> 48) & 65535) != 0 {
                let c = syscall6(43, rh_lfd - 1, 0, 0, 0, 0, 0);
                if rh_bad(c) == 0 {
                    rwp_one(c, RWP_KA);
                }
            }
        }
    }
    return 0;
}

// The follower, about to wait for input: a fresh generation when the head
// moved since the live one was forked. Times its parts
// (node/rpc_cache.tl rjc_warm, then the forks) for the summary line.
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
    // the live generation keeps accepting while the next one forks; its
    // pipe closes only once the next one is up, so no moment has nobody
    // accepting
    let old = rwp_ctl_w;
    if old == 0 {
        // first generation: a non-blocking listener, so a worker that loses
        // an accept to another goes back to poll; the answers the workers
        // share (node/rpc_memo.tl), mapped before any fork
        syscall6(72, rh_lfd - 1, 4, 2048, 0, 0, 0);
        rjm_init();
    }
    rwp_reap();
    if rh_bad(syscall6(293, bufaddr(rwp_fds), 0, 0, 0, 0, 0)) {
        return 1;
    }
    let cr = load64(bufaddr(rwp_fds)) & 4294967295;
    let cw = load64(bufaddr(rwp_fds)) >> 32;
    flush();
    let k = 0;
    while k < rwp_n fuel RWP_MAX {
        let s = 0;
        while s < RWP_MAX && (rwp_sock[s] != 0 || rwp_pid[s] != 0) fuel RWP_MAX {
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
        let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
        if pid == 0 {
            rwp_wsock = b;
            rjm_me = s;
            rwp_child(cr);
        }
        syscall6(3, b, 0, 0, 0, 0, 0);
        if rh_bad(pid) {
            syscall6(3, a, 0, 0, 0, 0, 0);
            break;
        }
        rwp_sock[s] = a + 1;
        rwp_pid[s] = pid;
        rwp_sgen[s] = rpc_n_blocks + 1;
        k = k + 1;
    }
    syscall6(3, cr, 0, 0, 0, 0, 0);
    if k == 0 && old != 0 {
        // no worker forked: the live generation stays
        syscall6(3, cw, 0, 0, 0, 0, 0);
        return 1;
    }
    if old != 0 {
        syscall6(3, old - 1, 0, 0, 0, 0, 0);
    }
    rwp_ctl_w = cw + 1;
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
