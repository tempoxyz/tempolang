// A JSON-RPC sink for measuring drivers/loadgen.tl alone: it accepts and
// discards. loadsink <port> [<workers>] listens on 127.0.0.1:<port> with
// <workers> processes (default 2, forked, sharing the listening socket),
// each polling its own keep-alive connections. Every HTTP/1.1 request is
// read whole (by its Content-Length; pipelined requests one after another)
// and answered 200 at once: a batch (a body starting with '[') with one
// {"jsonrpc":"2.0","id":0,"result":"0x0"} per call in it (the calls are
// counted by their "id": keys), anything else with one such object. It
// checks nothing and keeps nothing. Each worker prints, when its last
// connection closes after at least one request, "S <worker> requests=<n>
// calls=<n>". Build: rt.tl drivers/loadsink.tl. Names ls_.

const LS_MAXC = 1024;
const LS_RCAP = 16777216;    // request bytes buffered per connection
const LS_MAXB = 4096;        // calls answered per batch at most
var ls_ts: [u8; 16];
var ls_sa: [u8; 16];
var ls_arg: [u8; 64];
var ls_fd: [u64; 1024];      // per connection: fd + 1 (0: free), buffer, bytes, parse offset
var ls_buf: [u64; 1024];
var ls_n: [u64; 1024];
var ls_off: [u64; 1024];
var ls_pfd: u64;
var ls_body: u64;            // "[" E ("," E)*: every batch answer is a prefix of it, then "]"
var ls_hdr: u64;
var ls_iov: u64;
var ls_e: [u8; 64] = "{\"jsonrpc\":\"2.0\",\"id\":0,\"result\":\"0x0\"}";
var ls_h: [u8; 96] = "HTTP/1.1 200 OK|Content-Type: application/json|Content-Length: ";
var ls_cl: [u8; 24] = "content-length:";
var ls_close: [u8; 4] = "]";
var ls_reqs: u64;
var ls_calls: u64;
var ls_k: [u8; 32] = "requests\0calls\0";

fn ls_bad(r: u64) -> u64 {
    return r >= 0xfffffffffffff000;
}

fn ls_num(i: u64) -> u64 {
    let k = 0;
    while k < 64 fuel 64 {
        ls_arg[k] = 0;
        k = k + 1;
    }
    argv(i, ls_arg, 0, 63);
    let v = 0;
    k = 0;
    while k < 24 && ls_arg[k] >= '0' && ls_arg[k] <= '9' fuel 24 {
        v = v * 10 + ls_arg[k] - '0';
        k = k + 1;
    }
    return v;
}

fn ls_len(s: u64) -> u64 {
    let i = 0;
    while load8(s + i) != 0 fuel 256 {
        i = i + 1;
    }
    return i;
}

// The answer bodies ("[" E, then ",E" up to LS_MAXB calls) and the header
// up to its Content-Length value; returns E's length.
fn ls_init() -> u64 {
    let e = bufaddr(ls_e);
    let el = ls_len(e);
    ls_body = mmap((el + 1) * LS_MAXB + 64);
    store8(ls_body, '[');
    let o = 1;
    let k = 0;
    while k < LS_MAXB fuel LS_MAXB {
        if k > 0 {
            store8(ls_body + o, ',');
            o = o + 1;
        }
        let i = 0;
        while i < el fuel 64 {
            store8(ls_body + o + i, load8(e + i));
            i = i + 1;
        }
        o = o + el;
        k = k + 1;
    }
    ls_hdr = mmap(4096);
    let h = bufaddr(ls_h);
    let w = 0;
    let q = 0;
    while load8(h + q) != 0 fuel 128 {
        if load8(h + q) == '|' {
            store8(ls_hdr + w, 13);
            store8(ls_hdr + w + 1, 10);
            w = w + 2;
        } else {
            store8(ls_hdr + w, load8(h + q));
            w = w + 1;
        }
        q = q + 1;
    }
    store64(ls_hdr + 4088, w);
    ls_iov = mmap(4096);
    ls_pfd = mmap((LS_MAXC + 1) * 8);
    return el;
}

fn ls_ieq(p: u64, s: u64) -> u64 {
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

fn ls_isid(b: u64, i: u64, n: u64) -> u64 {
    if i + 5 <= n && load8(b + i) == '"' && load8(b + i + 1) == 'i' && load8(b + i + 2) == 'd' && load8(b + i + 3) == '"' && load8(b + i + 4) == ':' {
        return 1;
    }
    return 0;
}

// The "id": keys in b..b+n, eight bytes a step: only words holding a '"'
// are looked at byte by byte.
fn ls_count(b: u64, n: u64) -> u64 {
    let m = 0;
    let i = 0;
    while i + 8 <= n fuel 1073741824 {
        let v = load64(b + i) ^ 0x2222222222222222;
        let t = wsub(v, 0x0101010101010101) & (v ^ 0xffffffffffffffff) & 0x8080808080808080;
        if t != 0 {
            let j = 0;
            while j < 8 fuel 8 {
                m = m + ls_isid(b, i + j, n);
                j = j + 1;
            }
        }
        i = i + 8;
    }
    while i < n fuel 8 {
        m = m + ls_isid(b, i, n);
        i = i + 1;
    }
    return m;
}

fn ls_answer(fd: u64, calls: u64, batch: u64, el: u64) -> u64 {
    let start = ls_body + 1;
    let bl = el;                 // body bytes before the closing "]" (if any)
    let tail = 0;
    if batch == 1 {
        if calls == 0 {
            calls = 1;
        }
        if calls > LS_MAXB {
            calls = LS_MAXB;
        }
        start = ls_body;
        bl = 1 + el + (calls - 1) * (el + 1);
        tail = 1;
    }
    let w = load64(ls_hdr + 4088);
    let cl = bl + tail;
    let d = 1;
    while d * 10 <= cl fuel 20 {
        d = d * 10;
    }
    while d > 0 fuel 20 {
        store8(ls_hdr + w, '0' + (cl / d) % 10);
        w = w + 1;
        d = d / 10;
    }
    store64(ls_hdr + w, 0x0a0d0a0d);
    w = w + 4;
    store64(ls_iov, ls_hdr);
    store64(ls_iov + 8, w);
    store64(ls_iov + 16, start);
    store64(ls_iov + 24, bl);
    store64(ls_iov + 32, bufaddr(ls_close));
    store64(ls_iov + 40, tail);
    let total = w + cl;
    let r = syscall6(20, fd, ls_iov, 3, 0, 0, 0);
    if ls_bad(r) {
        return 1;
    }
    // a short writev: the rest by write, from a flat copy
    if r < total {
        let flat = mmap(total + 8);
        let i = 0;
        while i < w fuel 4096 {
            store8(flat + i, load8(ls_hdr + i));
            i = i + 1;
        }
        i = 0;
        while i < bl fuel 1073741824 {
            store8(flat + w + i, load8(start + i));
            i = i + 1;
        }
        if tail == 1 {
            store8(flat + w + bl, ']');
        }
        let k = r;
        while k < total fuel 1073741824 {
            let x = syscall6(1, fd, flat + k, total - k, 0, 0, 0);
            if ls_bad(x) || x == 0 {
                syscall6(11, flat, total + 8, 0, 0, 0, 0);
                return 1;
            }
            k = k + x;
        }
        syscall6(11, flat, total + 8, 0, 0, 0, 0);
    }
    return 0;
}

// Answers every whole request buffered on connection c; 1 when the
// connection is to be dropped.
fn ls_serve(c: u64, el: u64) -> u64 {
    let b = ls_buf[c];
    while ls_off[c] < ls_n[c] fuel 1073741824 {
        let s = b + ls_off[c];
        let n = ls_n[c] - ls_off[c];
        let he = 0;
        let i = 3;
        while i < n fuel LS_RCAP {
            if load8(s + i) == 10 && load8(s + i - 1) == 13 && load8(s + i - 2) == 10 && load8(s + i - 3) == 13 {
                he = i + 1;
                break;
            }
            i = i + 1;
        }
        if he == 0 {
            return 0;
        }
        let cl = 0;
        i = 0;
        while i < he fuel 65536 {
            if load8(s + i) == 10 && ls_ieq(s + i + 1, bufaddr(ls_cl)) == 1 {
                let j = i + 16;
                while load8(s + j) == ' ' fuel 16 {
                    j = j + 1;
                }
                cl = 0;
                while load8(s + j) >= '0' && load8(s + j) <= '9' fuel 20 {
                    cl = cl * 10 + load8(s + j) - '0';
                    j = j + 1;
                }
            }
            i = i + 1;
        }
        if n < he + cl {
            if he + cl > LS_RCAP {
                return 1;
            }
            return 0;
        }
        let x = he;
        while x < he + cl && (load8(s + x) == ' ' || load8(s + x) == 10 || load8(s + x) == 13) fuel 1048576 {
            x = x + 1;
        }
        let batch = 0;
        let calls = 1;
        if x < he + cl && load8(s + x) == '[' {
            batch = 1;
            calls = ls_count(s + he, cl);
        }
        ls_reqs = ls_reqs + 1;
        ls_calls = ls_calls + calls;
        if ls_answer(ls_fd[c] - 1, calls, batch, el) == 1 {
            return 1;
        }
        ls_off[c] = ls_off[c] + he + cl;
    }
    ls_off[c] = 0;
    ls_n[c] = 0;
    return 0;
}

fn ls_drop(c: u64) -> u64 {
    syscall6(3, ls_fd[c] - 1, 0, 0, 0, 0, 0);
    ls_fd[c] = 0;
    ls_n[c] = 0;
    ls_off[c] = 0;
    return 0;
}

fn ls_kv(k: u64, v: u64) -> u64 {
    put(' ');
    let i = 0;
    while load8(k + i) != 0 fuel 16 {
        put(load8(k + i));
        i = i + 1;
    }
    put('=');
    put_num(v);
    return 0;
}

fn ls_worker(lfd: u64, wid: u64) -> u64 {
    let el = ls_init();
    let live = 0;
    while 1 == 1 fuel 4611686018427387904 {
        store64(ls_pfd, lfd | (1 << 32));
        let c = 0;
        while c < LS_MAXC fuel LS_MAXC {
            if ls_fd[c] != 0 {
                store64(ls_pfd + (c + 1) * 8, (ls_fd[c] - 1) | (1 << 32));
            } else {
                store64(ls_pfd + (c + 1) * 8, 0xffffffff);
            }
            c = c + 1;
        }
        let r = syscall6(7, ls_pfd, LS_MAXC + 1, 1000, 0, 0, 0);
        if ls_bad(r) {
            r = 0;
        }
        if r > 0 && ((load64(ls_pfd) >> 48) & 65535) != 0 {
            // accept4 on the nonblocking listener: another worker may have it
            let fd = syscall6(288, lfd, 0, 0, 0, 0, 0);
            if ls_bad(fd) == 0 {
                c = 0;
                while c < LS_MAXC && ls_fd[c] != 0 fuel LS_MAXC {
                    c = c + 1;
                }
                if c == LS_MAXC {
                    syscall6(3, fd, 0, 0, 0, 0, 0);
                } else {
                    store64(bufaddr(ls_ts), 1);
                    syscall6(54, fd, 6, 1, bufaddr(ls_ts), 4, 0);
                    ls_fd[c] = fd + 1;
                    if ls_buf[c] == 0 {
                        ls_buf[c] = mmap(LS_RCAP);
                    }
                    ls_n[c] = 0;
                    ls_off[c] = 0;
                    live = live + 1;
                }
            }
        }
        c = 0;
        while c < LS_MAXC && r > 0 fuel LS_MAXC {
            if ls_fd[c] != 0 && ((load64(ls_pfd + (c + 1) * 8) >> 48) & 65535) != 0 {
                if ls_n[c] == LS_RCAP && ls_off[c] > 0 {
                    let i = 0;
                    let m = ls_n[c] - ls_off[c];
                    while i < m fuel LS_RCAP {
                        store8(ls_buf[c] + i, load8(ls_buf[c] + ls_off[c] + i));
                        i = i + 1;
                    }
                    ls_n[c] = m;
                    ls_off[c] = 0;
                }
                let k = syscall6(0, ls_fd[c] - 1, ls_buf[c] + ls_n[c], LS_RCAP - ls_n[c], 0, 0, 0);
                let drop = 0;
                if ls_bad(k) || k == 0 {
                    drop = 1;
                } else {
                    ls_n[c] = ls_n[c] + k;
                    drop = ls_serve(c, el);
                }
                if drop == 1 {
                    ls_drop(c);
                    live = live - 1;
                    if live == 0 && ls_reqs > 0 {
                        put('S');
                        put(' ');
                        put_num(wid);
                        ls_kv(bufaddr(ls_k), ls_reqs);
                        ls_kv(bufaddr(ls_k) + 9, ls_calls);
                        put(10);
                        flush();
                        ls_reqs = 0;
                        ls_calls = 0;
                    }
                }
            }
            c = c + 1;
        }
    }
    return 0;
}

fn main() -> u64 {
    if argc() < 2 {
        exit(1);
    }
    let port = ls_num(1);
    let workers = 2;
    if argc() > 2 {
        workers = ls_num(2);
    }
    if port == 0 || port > 65535 || workers == 0 || workers > 256 {
        exit(1);
    }
    // a nonblocking listener (SOCK_STREAM | SOCK_NONBLOCK), SO_REUSEADDR
    let lfd = syscall6(41, 2, 1 | 2048, 0, 0, 0, 0);
    if ls_bad(lfd) {
        exit(2);
    }
    store64(bufaddr(ls_ts), 1);
    syscall6(54, lfd, 1, 2, bufaddr(ls_ts), 4, 0);
    ls_sa[0] = 2;
    ls_sa[2] = (port >> 8) & 255;
    ls_sa[3] = port & 255;
    ls_sa[4] = 127;
    ls_sa[7] = 1;
    if ls_bad(syscall6(49, lfd, bufaddr(ls_sa), 16, 0, 0, 0)) {
        exit(2);
    }
    if ls_bad(syscall6(50, lfd, 4096, 0, 0, 0, 0)) {
        exit(2);
    }
    let w = 1;
    while w < workers fuel 256 {
        if syscall6(57, 0, 0, 0, 0, 0, 0) == 0 {
            ls_worker(lfd, w);
            exit(0);
        }
        w = w + 1;
    }
    ls_worker(lfd, 0);
    return 0;
}

@legacy;
