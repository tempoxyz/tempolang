// HTTP for the follower's JSON-RPC (node/rpc.tl): "H <port>" on the
// follower's input listens on 127.0.0.1:<port> (0: no listener, the store
// and "J" lines only). Between input lines the follower polls its stdin, the
// listener and the WebSocket connections (rh_wait; a validator polls them
// between its steps, rh_serve_ready); each HTTP connection is
// one POST of a JSON-RPC body (an object or a batch) answered with
// Connection: close, or a WebSocket upgrade that node/rpc_ws.tl keeps. Requests are
// served one at a time and never while a block imports. Raw syscalls
// (socket 41, bind 49, listen 50, accept 43, setsockopt 54, poll 7, read 0,
// write 1, close 3); names rh_.

const RH_BUF = 16777216;     // request bytes
var rh_lfd: u64;             // listening socket + 1, 0 none
var rh_buf: u64;
var rh_sa: [u8; 16];
var rh_one: [u8; 8];
var rh_tv: [u8; 16];
var rh_pfd: [u8; 1040];      // stdin, the listener, then node/rpc_ws.tl's connections
var rh_pmap: [u64; 130];     // pollfd slot -> WebSocket connection
var rh_hdr: u64;             // 256 bytes response header
var rh_n_conn: u64;
var rh_iov: [u8; 32];
var rh_pre: u64;              // request bytes already in rh_buf (rh_serve)

@total fn rh_bad(r: u64) -> u64 {
    return r >= 0xfffffffffffff000;
}

fn rh_listen(port: u64) -> u64 {
    rpc_init();
    if port == 0 || rh_lfd != 0 {
        return 0;
    }
    rh_buf = mmap(RH_BUF);
    rh_hdr = arena_alloc(256);
    let fd = syscall6(41, 2, 1, 0, 0, 0, 0);
    if rh_bad(fd) {
        return 1;
    }
    rh_one[0] = 1;
    syscall6(54, fd, 1, 2, bufaddr(rh_one), 4, 0);
    let i = 0;
    while i < 16 fuel 16 {
        rh_sa[i] = 0;
        i = i + 1;
    }
    rh_sa[0] = 2;
    rh_sa[2] = (port >> 8) & 255;
    rh_sa[3] = port & 255;
    rh_sa[4] = 127;
    rh_sa[7] = 1;
    if rh_bad(syscall6(49, fd, bufaddr(rh_sa), 16, 0, 0, 0)) {
        syscall6(3, fd, 0, 0, 0, 0, 0);
        return 1;
    }
    if rh_bad(syscall6(50, fd, 1024, 0, 0, 0, 0)) {
        syscall6(3, fd, 0, 0, 0, 0, 0);
        return 1;
    }
    rh_lfd = fd + 1;
    return 0;
}

// Whether the follower's input holds a complete line (or ended).
fn rh_line_ready() -> u64 {
    if fol_eof == 1 {
        return 1;
    }
    // the previous line's newline (and blank lines) do not count
    let p = ip;
    while p < in_len && (inb[p] == 10 || inb[p] == 13 || inb[p] == ' ') fuel IN_CAP {
        p = p + 1;
    }
    if fol_scan > p {
        p = fol_scan;
    }
    while p < in_len fuel IN_CAP {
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
    let r = syscall6(7, bufaddr(rh_pfd), np, ms, 0, 0, 0);
    if rh_bad(r) || r == 0 {
        return 0;
    }
    rwp_poll_done(bufaddr(rh_pfd) + 16);
    let pi = nk;
    while pi < np fuel RW_N {
        if ((load64(bufaddr(rh_pfd) + 8 * pi) >> 48) & 65535) != 0 {
            rws_readable(rh_pmap[pi]);
        }
        pi = pi + 1;
    }
    let ev1 = (load64(bufaddr(rh_pfd) + 8) >> 48) & 65535;
    if ev1 != 0 {
        let c = syscall6(43, rh_lfd - 1, 0, 0, 0, 0, 0);
        if rh_bad(c) == 0 {
            // 2: the connection became a WebSocket (node/rpc_ws.tl keeps it)
            if rh_serve(c) != 2 {
                syscall6(3, c, 0, 0, 0, 0, 0);
            }
        }
    }
    if sin == 1 && ((load64(bufaddr(rh_pfd)) >> 48) & 65535) != 0 {
        return 1;
    }
    return 2;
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

fn rh_write(fd: u64, a: u64, n: u64) -> u64 {
    let k = 0;
    while k < n fuel 1048576 {
        let r = syscall6(1, fd, a + k, n - k, 0, 0, 0);
        if rh_bad(r) || r == 0 {
            return 1;
        }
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
    // 5 s receive timeout (SO_RCVTIMEO 20) so a silent client cannot stall the follower
    store64(bufaddr(rh_tv), 5);
    store64(bufaddr(rh_tv) + 8, 0);
    syscall6(54, fd, 1, 20, bufaddr(rh_tv), 16, 0);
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
        if rh_bad(r) || r == 0 {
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
        if rh_bad(r2) || r2 == 0 {
            return 1;
        }
        n = n + r2;
    }
    // and the methods that change or read the follower's own pool, filters
    // or subscriptions
    if rwp_role == 1 && rwp_main_only(rh_buf + body, clen) == 1 {
        return rwp_handoff(fd, n);
    }
    // a read worker keeps an HTTP/1.1 connection open (4) unless it asked
    // for Connection: close
    let ka = 0;
    if rwp_role == 1 {
        ka = rwp_keep(body);
    }
    rpc_handle(rh_buf + body, clen);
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
    // head and body in one writev (20), so a kept connection's response
    // leaves in one go rather than its body waiting on the head's ACK
    store64(bufaddr(rh_iov), rh_hdr);
    store64(bufaddr(rh_iov) + 8, h);
    store64(bufaddr(rh_iov) + 16, rj);
    store64(bufaddr(rh_iov) + 24, rj_n);
    let w = syscall6(20, fd, bufaddr(rh_iov), 2, 0, 0, 0);
    if rh_bad(w) {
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
