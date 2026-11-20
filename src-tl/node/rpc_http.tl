// HTTP for the follower's JSON-RPC (node/rpc.tl): "H <port>" on the
// follower's input listens on 127.0.0.1:<port> (0: no listener, the store
// and "J" lines only). Between input lines the follower polls its stdin, the
// listener, the kept HTTP connections and the WebSocket connections
// (rh_wait; a validator polls them between its steps, rh_serve_ready). An
// HTTP connection carries POSTs of a JSON-RPC body (an object or a batch):
// an HTTP/1.1 one without Connection: close is kept (RH_KN at most, the
// least recently used closed past that) and served whenever poll finds it
// readable, so a keep-alive client's next request is answered on it and an
// idle connection never holds up the loop; pipelined requests read with one
// are each answered, in order (rh_serve_all). A WebSocket upgrade goes to
// node/rpc_ws.tl. Requests are served one at a time and never while a block
// imports. Raw syscalls (socket 41, bind 49, listen 50, accept 43,
// setsockopt 54, poll 7, read 0, write 1, close 3); names rh_.

const RH_BUF = 16777216;     // request bytes
var rh_lfd: u64;             // listening socket + 1, 0 none
var rh_lfd2: u64;            // a second listener (rh_listen2) + 1, 0 none
var rh_addr: u64;            // the IPv4 address to bind: 1 << 32 | a << 24 | ... | d (node/val_harness.tl vh_addr); 0: 127.0.0.1
var rh_buf: u64;
var rh_sa: [u8; 16];
var rh_one: [u8; 8];
var rh_tv: [u8; 16];
const RH_KN = 128;           // kept HTTP connections
var rh_pfd: [u8; 2072];      // stdin, the listener, read workers, WebSocket then kept HTTP connections, the second listener
var rh_pmap: [u64; 259];     // pollfd slot -> WebSocket connection or kept HTTP slot
var rh_kfd: [u64; RH_KN];    // kept HTTP connections: fd + 1, 0 free
var rh_kuse: [u64; RH_KN];   // when each was last served (rh_kseq)
var rh_kseq: u64;
var rh_krr: u64;             // the kept slot polled first
var rh_n_kept: u64;          // requests answered on a kept connection
var rh_n_pipe: u64;          // requests answered from bytes read with an earlier one
var rh_keep_ok: u64;         // 1: the caller keeps this connection when the client asks
var rh_used: u64;            // rh_serve: the request's bytes in rh_buf
var rh_rest: u64;            // and the bytes read past it (the next pipelined request)
var rh_hdr: u64;             // 256 bytes response header
var rh_n_conn: u64;
var rh_iov: [u8; 32];
// rh_serve's struct msghdr { name, namelen, iov, iovlen, control,
// controllen, flags }: only iov and iovlen are set (sendmsg reads it only)
var rh_msg: [u8; 56];
var rh_pre: u64;              // request bytes already in rh_buf (rh_serve)

// A listening TCP socket on rh_addr:port (SO_REUSEADDR, backlog 65535,
// which the kernel caps at net.core.somaxconn): its fd + 1, 0 when it
// could not be made. A load generator opens its whole pool at once (txgen:
// up to --max-concurrent 5000 connections per run); a full accept queue
// drops their SYNs, which clients retry only after 1, 3 and 7 s, so a
// short backlog showed up as requests stalling for seconds.
const RH_BACKLOG = 65535;
fn rh_sock(port: u64) -> u64 {
    let fd = syscall6(41, 2, 1, 0, 0, 0, 0);
    if sk_bad(fd) {
        return 0;
    }
    rh_one[0] = 1;
    syscall6(54, fd, 1, 2, bufaddr(rh_one), 4, 0);
    let i = 0;
    while i < 16 fuel 16 {
        rh_sa[i] = 0;
        i = i + 1;
    }
    let a = 2130706433;    // 127.0.0.1
    if (rh_addr >> 32) != 0 {
        a = rh_addr & 4294967295;
    }
    rh_sa[0] = 2;
    rh_sa[2] = (port >> 8) & 255;
    rh_sa[3] = port & 255;
    rh_sa[4] = (a >> 24) & 255;
    rh_sa[5] = (a >> 16) & 255;
    rh_sa[6] = (a >> 8) & 255;
    rh_sa[7] = a & 255;
    if sk_bad(syscall6(49, fd, bufaddr(rh_sa), 16, 0, 0, 0)) {
        syscall6(3, fd, 0, 0, 0, 0, 0);
        return 0;
    }
    if sk_bad(syscall6(50, fd, RH_BACKLOG, 0, 0, 0, 0)) {
        syscall6(3, fd, 0, 0, 0, 0, 0);
        return 0;
    }
    return fd + 1;
}

fn rh_listen(port: u64) -> u64 {
    rpc_init();
    if port == 0 || rh_lfd != 0 {
        return 0;
    }
    rh_buf = mmap(RH_BUF);
    rh_hdr = arena_alloc(256);
    let f = rh_sock(port);
    if f == 0 {
        return 1;
    }
    rh_lfd = f;
    return 0;
}

// A second port serving the same JSON-RPC (HTTP and WebSocket upgrades),
// as a node's --ws.port beside its --http.port: after rh_listen, before
// the read or front workers start (they take it into their set). 0 when
// listening.
fn rh_listen2(port: u64) -> u64 {
    if rh_lfd == 0 || rh_lfd2 != 0 || rwp_ep != 0 {
        return 1;
    }
    let f = rh_sock(port);
    if f == 0 {
        return 1;
    }
    rh_lfd2 = f;
    return 0;
}

// The connection accepted from listener l (fd + 1) served as rh_step
// serves the first listener's.
fn rh_accept(l: u64) -> u64 {
    let c = syscall6(43, l - 1, 0, 0, 0, 0, 0);
    if sk_bad(c) == 0 {
        // served now when its request is already here, else kept
        // until poll finds it readable (an idle keep-alive connection
        // a client opened ahead holds up nothing)
        if rwp_ready(c) == 1 {
            rh_conn(c, RH_KN);
        } else {
            rh_kput(c);
        }
    }
    return 0;
}

// Whether the follower's input holds a complete line (or ended).
@total fn rh_line_ready() -> u64 {
    if fol_eof == 1 {
        return 1;
    }
    let n = in_len;
    if n > IN_CAP {
        exit(5);
    }
    // the previous line's newline (and blank lines) do not count
    let p = ip;
    while p < n && (inb[p] == 10 || inb[p] == 13 || inb[p] == ' ') fuel IN_CAP {
        p = p + 1;
    }
    if fol_scan > p {
        p = fol_scan;
    }
    while p < n fuel IN_CAP {
        if inb[p] == '\n' {
            return 1;
        }
        p = p + 1;
    }
    return 0;
}

// One poll of the listener and the WebSocket connections (and stdin when
// sin is 1), waiting at most ms (4294967295: no limit); serves what is
// ready. Bit 0: stdin is readable; bit 1: a connection was served.
fn rh_step(sin: u64, ms: u64) -> u64 {
    // pollfd { int fd; short events; short revents; }: POLLIN 1
    let fd0 = 0;
    if sin == 0 {
        fd0 = 4294967295;    // -1: the slot is ignored
    }
    store64(bufaddr(rh_pfd), fd0 | (1 << 32));
    // with read workers (node/rpc_workers.tl) they accept, the follower
    // serves what they hand it
    if rwp_n == 0 {
        store64(bufaddr(rh_pfd) + 8, (rh_lfd - 1) | (1 << 32));
    } else {
        store64(bufaddr(rh_pfd) + 8, 4294967295 | (1 << 32));
    }
    let np = 2 + rwp_poll_add(bufaddr(rh_pfd) + 16);
    let nk = np;
    let w = 0;
    while w < RW_N fuel RW_N {
        if rw_fd[w] != 0 {
            store64(bufaddr(rh_pfd) + 8 * np, (rw_fd[w] - 1) | (1 << 32));
            rh_pmap[np] = w;
            np = np + 1;
        }
        w = w + 1;
    }
    // kept connections from a slot that moves on every poll, so the ones
    // in the first slots are not always served first
    let nh = np;
    let ki = 0;
    rh_krr = (rh_krr + 1) % RH_KN;
    while ki < RH_KN fuel RH_KN {
        let ks = (rh_krr + ki) % RH_KN;
        if rh_kfd[ks] != 0 {
            store64(bufaddr(rh_pfd) + 8 * np, (rh_kfd[ks] - 1) | (1 << 32));
            rh_pmap[np] = ks;
            np = np + 1;
        }
        ki = ki + 1;
    }
    // the second listener (rh_listen2), last
    let nl2 = 0;
    if rwp_n == 0 && rh_lfd2 != 0 {
        nl2 = np;
        store64(bufaddr(rh_pfd) + 8 * np, (rh_lfd2 - 1) | (1 << 32));
        np = np + 1;
    }
    let r = syscall6(7, bufaddr(rh_pfd), np, ms, 0, 0, 0);
    if sk_bad(r) || r == 0 {
        return 0;
    }
    rwp_poll_done(bufaddr(rh_pfd) + 16);
    let pi = nk;
    while pi < nh fuel RW_N {
        if ((load64(bufaddr(rh_pfd) + 8 * pi) >> 48) & 65535) != 0 {
            rws_readable(rh_pmap[pi]);
        }
        pi = pi + 1;
    }
    // kept HTTP connections with a request (or a close) waiting
    pi = nh;
    let npk = np;
    if nl2 != 0 {
        npk = nl2;
    }
    while pi < npk fuel RH_KN {
        if ((load64(bufaddr(rh_pfd) + 8 * pi) >> 48) & 65535) != 0 {
            rh_kserve(rh_pmap[pi]);
        }
        pi = pi + 1;
    }
    let ev1 = (load64(bufaddr(rh_pfd) + 8) >> 48) & 65535;
    if ev1 != 0 {
        rh_accept(rh_lfd);
    }
    if nl2 != 0 && ((load64(bufaddr(rh_pfd) + 8 * nl2) >> 48) & 65535) != 0 {
        rh_accept(rh_lfd2);
    }
    if sin == 1 && ((load64(bufaddr(rh_pfd)) >> 48) & 65535) != 0 {
        return 1;
    }
    return 2;
}

// Kept connection slot k's fd (closing the least recently used one when
// every slot is taken); RH_KN when it cannot be kept.
fn rh_kput(c: u64) -> u64 {
    let k = 0;
    let old = 0;
    while k < RH_KN fuel RH_KN {
        if rh_kfd[k] == 0 {
            break;
        }
        if rh_kuse[k] < rh_kuse[old] {
            old = k;
        }
        k = k + 1;
    }
    if k == RH_KN {
        syscall6(3, rh_kfd[old] - 1, 0, 0, 0, 0, 0);
        k = old;
    }
    rh_kseq = rh_kseq + 1;
    rh_kfd[k] = c + 1;
    rh_kuse[k] = rh_kseq;
    return k;
}

// Serves connection c (in kept slot k, or RH_KN when not kept yet): the
// requests read on it; kept when the client keeps it, else closed (a
// WebSocket goes to node/rpc_ws.tl).
fn rh_conn(c: u64, k: u64) -> u64 {
    rh_keep_ok = 1;
    let r = rh_serve_all(c);
    rh_keep_ok = 0;
    if r == 4 {
        if k == RH_KN {
            rh_kput(c);
        } else {
            rh_kseq = rh_kseq + 1;
            rh_kuse[k] = rh_kseq;
        }
        return 1;
    }
    if k != RH_KN {
        rh_kfd[k] = 0;
    }
    if r != 2 {
        syscall6(3, c, 0, 0, 0, 0, 0);
    }
    return 1;
}

fn rh_kserve(k: u64) -> u64 {
    if rh_kfd[k] == 0 {
        return 0;
    }
    rh_n_kept = rh_n_kept + 1;
    return rh_conn(rh_kfd[k] - 1, k);
}

// rh_serve on fd, then each pipelined request read along with it (moved to
// the front of rh_buf; one cut short is read whole by rh_serve, the client
// having sent it already), while the connection stays kept (4).
fn rh_serve_all(fd: u64) -> u64 {
    let r = rh_serve(fd);
    while r == 4 && rh_rest > 0 fuel 1000000 {
        mem_copy(rh_buf, rh_buf + rh_used, rh_rest);
        rh_pre = rh_rest;
        rh_n_pipe = rh_n_pipe + 1;
        r = rh_serve(fd);
    }
    return r;
}

// Serves connections until stdin has input.
fn rh_wait() -> u64 {
    if rh_lfd == 0 {
        return 0;
    }
    if rh_line_ready() == 1 {
        return 0;
    }
    rwp_fresh();
    while 1 fuel 1000000000000 {
        if rh_step(1, 4294967295) == 1 {
            return 0;
        }
    }
    return 0;
}

// Serves what is ready without waiting (a validator between its consensus
// steps, node/val_rpc.tl): at most n connections or frames.
fn rh_serve_ready(n: u64) -> u64 {
    if rh_lfd == 0 {
        return 0;
    }
    let k = 0;
    while k < n && rh_step(0, 0) == 2 fuel 1024 {
        k = k + 1;
    }
    return k;
}

// Case-insensitive match of the literal s (lower case) at p.
fn rh_ieq(p: u64, s: u64) -> u64 {
    let i = 0;
    while load8(s + i) != 0 fuel 64 {
        let c = load8(p + i);
        if c >= 'A' && c <= 'Z' {
            c = c + 32;
        }
        if c != load8(s + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

var rh_cl: [u8; 24] = "content-length:";
// Response heads, '|' standing for CRLF (rh_crlf writes them).
var rh_ok: [u8; 96] = "HTTP/1.1 200 OK|Content-Type: application/json|Connection: close|Content-Length: ";
var rh_ok_ka: [u8; 80] = "HTTP/1.1 200 OK|Content-Type: application/json|Content-Length: ";
var rh_bad_req: [u8; 96] = "HTTP/1.1 400 Bad Request|Content-Length: 0|Connection: close||";

// The literal s into dst with each '|' as CRLF; returns the bytes written.
fn rh_crlf(dst: u64, s: u64) -> u64 {
    let i = 0;
    let o = 0;
    while load8(s + i) != 0 fuel 4096 {
        if load8(s + i) == '|' {
            store8(dst + o, 13);
            store8(dst + o + 1, 10);
            o = o + 2;
        } else {
            store8(dst + o, load8(s + i));
            o = o + 1;
        }
        i = i + 1;
    }
    return o;
}

fn rh_send_bad(fd: u64) -> u64 {
    let n = rh_crlf(rh_hdr, bufaddr(rh_bad_req));
    return rh_write(fd, rh_hdr, n);
}

// Every write to a client is send/sendmsg with MSG_NOSIGNAL: a client that
// closed before its answer (txgen's request timeout, a pool it dropped) is
// an EPIPE here, not a SIGPIPE that kills the whole RPC process and its
// workers; a non-socket fd (ENOTSOCK: a test's stderr) is written plainly.
// rh_serve sends head and body in one sendmsg, so a kept connection's
// response leaves in one go rather than its body waiting on the head's ACK.
const RH_NOSIG = 16384;

fn rh_write(fd: u64, a: u64, n: u64) -> u64 {
    let k = 0;
    while k < n fuel 1048576 {
        let r = syscall6(44, fd, a + k, n - k, RH_NOSIG, 0, 0);
        if r == wsub(0, 88) { r = syscall6(1, fd, a + k, n - k, 0, 0, 0); }
        if sk_bad(r) || r == 0 { return 1; }
        k = k + r;
    }
    return 0;
}

fn rh_lit_len(s: u64) -> u64 {
    let n = 0;
    while load8(s + n) != 0 fuel 4096 {
        n = n + 1;
    }
    return n;
}

// One request on fd: headers, then Content-Length bytes of body.
fn rh_serve(fd: u64) -> u64 {
    rh_n_conn = rh_n_conn + 1;
    rh_rest = 0;
    // 5 s receive and send timeouts (SO_RCVTIMEO 20, SO_SNDTIMEO 21) so a
    // silent client, or one that reads no answers, cannot stall the follower
    store64(bufaddr(rh_tv), 5);
    store64(bufaddr(rh_tv) + 8, 0);
    syscall6(54, fd, 1, 20, bufaddr(rh_tv), 16, 0);
    syscall6(54, fd, 1, 21, bufaddr(rh_tv), 16, 0);
    // bytes a read worker already read (node/rpc_workers.tl rwp_recv)
    let n = rh_pre;
    rh_pre = 0;
    let body = 0;
    let clen = 0;
    while body == 0 fuel 65536 {
        let i = 3;
        while i < n fuel RH_BUF {
            if load8(rh_buf + i) == 10 && load8(rh_buf + i - 1) == 13 && load8(rh_buf + i - 2) == 10 && load8(rh_buf + i - 3) == 13 {
                body = i + 1;
                break;
            }
            i = i + 1;
        }
        if body != 0 {
            break;
        }
        if n >= 65536 {
            return rh_send_bad(fd);
        }
        let r = syscall6(0, fd, rh_buf + n, RH_BUF - n, 0, 0, 0);
        if sk_bad(r) || r == 0 {
            return 1;
        }
        n = n + r;
    }
    // a read worker hands WebSocket upgrades to the follower
    if rwp_role == 1 && rwp_upgrade(body) == 1 {
        return rwp_handoff(fd, n);
    }
    if rws_try_upgrade(fd, rh_buf, body, rh_buf + body, n - body) == 1 {
        return 2;
    }
    // Content-Length
    let p = 0;
    while p + 15 < body fuel RH_BUF {
        if (p == 0 || load8(rh_buf + p - 1) == 10) && rh_ieq(rh_buf + p, bufaddr(rh_cl)) == 1 {
            let q = p + 15;
            while load8(rh_buf + q) == ' ' fuel 64 {
                q = q + 1;
            }
            while load8(rh_buf + q) >= '0' && load8(rh_buf + q) <= '9' fuel 20 {
                clen = clen * 10 + load8(rh_buf + q) - '0';
                q = q + 1;
            }
            break;
        }
        p = p + 1;
    }
    if clen > RH_BUF - body {
        return rh_send_bad(fd);
    }
    while n < body + clen fuel 1048576 {
        let r2 = syscall6(0, fd, rh_buf + n, body + clen - n, 0, 0, 0);
        if sk_bad(r2) || r2 == 0 {
            return 1;
        }
        n = n + r2;
    }
    // and the methods that change or read the follower's own pool, filters
    // or subscriptions
    if rwp_role == 1 && rwp_main_only(rh_buf + body, clen) == 1 {
        return rwp_handoff(fd, n);
    }
    // an HTTP/1.1 connection stays open (4) unless it asked for
    // Connection: close, in a read worker or where the caller keeps it
    // (rh_keep_ok); the bytes read past this request are the next one's
    let ka = 0;
    if rwp_role == 1 || rh_keep_ok == 1 {
        ka = rwp_keep(body);
    }
    rh_used = body + clen;
    rh_rest = n - rh_used;
    if ka == 0 {
        rh_rest = 0;
    }
    // (a front worker's eth_sendRawTransaction calls: node/rpc_workers.tl)
    rfr_handle(rh_buf + body, clen);
    let h = 0;
    if ka == 1 {
        h = rh_crlf(rh_hdr, bufaddr(rh_ok_ka));
    } else {
        h = rh_crlf(rh_hdr, bufaddr(rh_ok));
    }
    // decimal length + CRLF CRLF
    let v = rj_n;
    let d = 0;
    let t = v;
    while 1 fuel 24 {
        d = d + 1;
        t = t / 10;
        if t == 0 {
            break;
        }
    }
    let k = d;
    while k > 0 fuel 24 {
        k = k - 1;
        store8(rh_hdr + h + k, '0' + v % 10);
        v = v / 10;
    }
    h = h + d;
    store8(rh_hdr + h, 13);
    store8(rh_hdr + h + 1, 10);
    store8(rh_hdr + h + 2, 13);
    store8(rh_hdr + h + 3, 10);
    h = h + 4;
    store64(bufaddr(rh_iov), rh_hdr);
    store64(bufaddr(rh_iov) + 8, h);
    store64(bufaddr(rh_iov) + 16, rj);
    store64(bufaddr(rh_iov) + 24, rj_n);
    store64(bufaddr(rh_msg) + 16, bufaddr(rh_iov));
    store64(bufaddr(rh_msg) + 24, 2);
    let w = syscall6(46, fd, bufaddr(rh_msg), RH_NOSIG, 0, 0, 0);
    if sk_bad(w) {
        return 1;
    }
    if w < h {
        if rh_write(fd, rh_hdr + w, h - w) != 0 {
            return 1;
        }
        w = h;
    }
    if rh_write(fd, rj + (w - h), rj_n - (w - h)) != 0 {
        return 1;
    }
    return 4 * ka;
}
@legacy;
