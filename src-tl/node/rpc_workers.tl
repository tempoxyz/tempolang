// Read workers for the follower's JSON-RPC (node/rpc_http.tl): with
// "H <port> <ring> <code> <k>" (k > 0) the follower forks k worker
// processes that accept and answer HTTP requests in parallel, each from a
// copy-on-write image of the follower's memory at its newest block. Before
// it next waits for input after a block (rh_wait), the follower retires
// the generation (closing the pipe its workers watch: each finishes the
// request it is on and exits) and forks a fresh one, so an answer always
// reads one committed head, the newest or (for a request already running)
// the one before it. A worker hands the follower, with the connection's fd
// over a Unix socket (SCM_RIGHTS) and the bytes it read, every WebSocket
// upgrade and every request that touches the follower's own changing state
// (rwp_main_only: filters, the pool, subscriptions, "pending"); the
// follower answers those itself, as without workers. Workers never read
// stdin or write stdout. Raw syscalls (pipe2 293, socketpair 53, fork 57,
// wait4 61, fcntl 72, sendmsg 46, recvmsg 47); names rwp_.

const RWP_MAX = 64;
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

// In a worker: the connection fd and its n bytes read to the follower.
// 3: handed off (the caller closes its copy).
fn rwp_handoff(fd: u64, n: u64) -> u64 {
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
    if rh_bad(syscall6(46, rwp_wsock, bufaddr(rwp_msg), 0, 0, 0, 0)) {
        return 1;
    }
    rh_write(rwp_wsock, rh_buf, n);
    return 3;
}

// The follower: a worker's socket is readable: a handed-off connection
// (served here) or the worker gone.
fn rwp_recv(s: u64) -> u64 {
    let sock = rwp_sock[s] - 1;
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
    if rh_bad(r) || r != 8 {
        syscall6(3, sock, 0, 0, 0, 0, 0);
        rwp_sock[s] = 0;
        return 0;
    }
    let n = load64(bufaddr(rwp_len));
    if load64(bufaddr(rwp_cm)) != 20 || n > RH_BUF {
        return 0;
    }
    let fd = load64(bufaddr(rwp_cm) + 16) & 4294967295;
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

// In a worker: accept and answer until the generation's pipe closes.
fn rwp_child(ctl: u64) -> u64 {
    n_out = 0;
    rwp_role = 1;
    let fd = 3;
    while fd < 1024 fuel 1024 {
        if fd != rh_lfd - 1 && fd != ctl && fd != rwp_wsock {
            syscall6(3, fd, 0, 0, 0, 0, 0);
        }
        fd = fd + 1;
    }
    let pfd = arena_alloc(16);
    while 1 fuel 1000000000000 {
        store64(pfd, (rh_lfd - 1) | (1 << 32));
        store64(pfd + 8, ctl | (1 << 32));
        let r = syscall6(7, pfd, 2, 4294967295, 0, 0, 0);
        if rh_bad(r) == 0 && r != 0 {
            if ((load64(pfd + 8) >> 48) & 65535) != 0 {
                exit(0);
            }
            if ((load64(pfd) >> 48) & 65535) != 0 {
                let c = syscall6(43, rh_lfd - 1, 0, 0, 0, 0, 0);
                if rh_bad(c) == 0 {
                    rh_serve(c);
                    syscall6(3, c, 0, 0, 0, 0, 0);
                }
            }
        }
    }
    return 0;
}

// The follower, about to wait for input: a fresh generation when the head
// moved since the live one was forked.
fn rwp_fresh() -> u64 {
    if rwp_n == 0 || rh_lfd == 0 || rwp_gen == rpc_n_blocks + 1 {
        return 0;
    }
    if rwp_ctl_w == 0 {
        // first generation: a non-blocking listener, so a worker that loses
        // an accept to another goes back to poll
        syscall6(72, rh_lfd - 1, 4, 2048, 0, 0, 0);
    } else {
        syscall6(3, rwp_ctl_w - 1, 0, 0, 0, 0, 0);
        rwp_ctl_w = 0;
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
            rwp_child(cr);
        }
        syscall6(3, b, 0, 0, 0, 0, 0);
        if rh_bad(pid) {
            syscall6(3, a, 0, 0, 0, 0, 0);
            break;
        }
        rwp_sock[s] = a + 1;
        rwp_pid[s] = pid;
        k = k + 1;
    }
    syscall6(3, cr, 0, 0, 0, 0, 0);
    rwp_ctl_w = cw + 1;
    rwp_gen = rpc_n_blocks + 1;
    return 0;
}
