// A closed-loop JSON-RPC load generator for scripts/node-rpc/bench.sh:
// rpc_bench <port> <connections> <requests> [<close>] reads lines
// "<tag> <JSON-RPC body>" from stdin and keeps <connections> HTTP/1.1
// requests in flight against 127.0.0.1:<port> until <requests> have been
// answered, taking the lines in order and wrapping round. A connection is
// kept alive unless the server answers Connection: close (or <close> is 1,
// a new connection per request). Each request's latency runs from its
// first byte written to its whole response read; at the end it prints per
// tag "L <tag> <n> <errors> <p50 us> <p90 us> <p99 us> <max us>" (an error:
// a non-200 status, a dropped connection or a body without a top-level
// "result"), sorted by first appearance, then "T <requests> <ms> <req/s>".
// With <dump> 1 (a fifth argument) it prints each response's body on a
// line as it completes instead (in request order with one connection):
// tests/node/rpc checks the read workers' answers this way.
// Build: rt.tl drivers/rpc_bench.tl. Names rb_.

const RB_MAXL = 65536;       // request lines
const RB_MAXT = 128;         // tags
const RB_MAXC = 512;         // connections
const RB_CAP = 33554432;     // response bytes per connection
var rb_arg: [u8; 24];
var rb_sa: [u8; 16];
var rb_ts: [u8; 16];
var rb_ls: u64;              // per line: body start, body end, tag
var rb_le: u64;
var rb_lt: u64;
var rb_nl: u64;
var rb_ts0: [u64; 128];      // tag name start, end
var rb_te0: [u64; 128];
var rb_nt: u64;
var rb_fd: [u64; 512];       // per connection: fd + 1 (0: none), start ns, line, bytes read, buffer
var rb_t0: [u64; 512];
var rb_ln: [u64; 512];
var rb_n: [u64; 512];
var rb_buf: [u64; 512];
var rb_busy: [u64; 512];
var rb_pfd: u64;
var rb_req: u64;             // request bytes
var rb_smp: u64;             // samples: tag << 40 | ns
var rb_ns: u64;
var rb_err: [u64; 128];
var rb_close: u64;
var rb_dump: u64;
var rb_port: u64;
var rb_next: u64;
var rb_hd1: [u8; 96] = "POST / HTTP/1.1|Host: 127.0.0.1|Content-Type: application/json|Content-Length: ";
var rb_cl: [u8; 24] = "content-length:";
var rb_cc: [u8; 24] = "connection: close";
var rb_res: [u8; 16] = "\"result\"";

fn rb_bad(r: u64) -> u64 {
    return r >= 0xfffffffffffff000;
}

fn rb_now() -> u64 {
    syscall6(228, 1, bufaddr(rb_ts), 0, 0, 0, 0);
    return load64(bufaddr(rb_ts)) * 1000000000 + load64(bufaddr(rb_ts) + 8);
}

fn rb_num(i: u64) -> u64 {
    let k = 0;
    while k < 24 fuel 24 {
        rb_arg[k] = 0;
        k = k + 1;
    }
    argv(i, rb_arg, 0, 23);
    let v = 0;
    k = 0;
    while k < 24 && rb_arg[k] >= '0' && rb_arg[k] <= '9' fuel 24 {
        v = v * 10 + rb_arg[k] - '0';
        k = k + 1;
    }
    return v;
}

fn rb_tag(s: u64, e: u64) -> u64 {
    let t = 0;
    while t < rb_nt fuel RB_MAXT {
        if rb_te0[t] - rb_ts0[t] == e - s {
            let i = 0;
            while i < e - s && load8(rb_ts0[t] + i) == load8(s + i) fuel 256 {
                i = i + 1;
            }
            if i == e - s {
                return t;
            }
        }
        t = t + 1;
    }
    if rb_nt == RB_MAXT {
        exit(4);
    }
    rb_ts0[rb_nt] = s;
    rb_te0[rb_nt] = e;
    rb_nt = rb_nt + 1;
    return rb_nt - 1;
}

fn rb_lines() -> u64 {
    read_all();
    let base = bufaddr(src);
    let s = 0;
    let i = 0;
    while i <= len fuel 8388608 {
        if i == len || load8(base + i) == 10 {
            let sp = s;
            while sp < i && load8(base + sp) != ' ' fuel 256 {
                sp = sp + 1;
            }
            if sp > s && sp + 1 < i {
                if rb_nl == RB_MAXL {
                    exit(4);
                }
                store64(rb_lt + rb_nl * 8, rb_tag(base + s, base + sp));
                store64(rb_ls + rb_nl * 8, base + sp + 1);
                store64(rb_le + rb_nl * 8, base + i);
                rb_nl = rb_nl + 1;
            }
            s = i + 1;
        }
        i = i + 1;
    }
    return rb_nl;
}

fn rb_connect() -> u64 {
    let fd = syscall6(41, 2, 1, 0, 0, 0, 0);
    if rb_bad(fd) {
        exit(2);
    }
    // TCP_NODELAY
    store64(bufaddr(rb_ts), 1);
    syscall6(54, fd, 6, 1, bufaddr(rb_ts), 4, 0);
    if rb_bad(syscall6(42, fd, bufaddr(rb_sa), 16, 0, 0, 0)) {
        exit(2);
    }
    return fd;
}

fn rb_put_lit(o: u64, s: u64) -> u64 {
    let i = 0;
    while load8(s + i) != 0 fuel 256 {
        if load8(s + i) == '|' {
            store8(rb_req + o, 13);
            store8(rb_req + o + 1, 10);
            o = o + 2;
        } else {
            store8(rb_req + o, load8(s + i));
            o = o + 1;
        }
        i = i + 1;
    }
    return o;
}

// Starts the next line's request on connection c.
fn rb_start(c: u64) -> u64 {
    let l = rb_next % rb_nl;
    rb_next = rb_next + 1;
    if rb_fd[c] == 0 {
        rb_fd[c] = rb_connect() + 1;
    }
    let s = load64(rb_ls + l * 8);
    let bn = load64(rb_le + l * 8) - s;
    let o = rb_put_lit(0, bufaddr(rb_hd1));
    // the length in decimal
    let d = 1;
    while d * 10 <= bn fuel 20 {
        d = d * 10;
    }
    while d > 0 fuel 20 {
        store8(rb_req + o, '0' + (bn / d) % 10);
        o = o + 1;
        d = d / 10;
    }
    store64(rb_req + o, 0x0a0d0a0d);
    o = o + 4;
    let i = 0;
    while i < bn fuel RB_CAP {
        store8(rb_req + o + i, load8(s + i));
        i = i + 1;
    }
    o = o + bn;
    rb_ln[c] = l;
    rb_n[c] = 0;
    rb_busy[c] = 1;
    rb_t0[c] = rb_now();
    let k = 0;
    while k < o fuel 1048576 {
        let r = syscall6(1, rb_fd[c] - 1, rb_req + k, o - k, 0, 0, 0);
        if rb_bad(r) || r == 0 {
            // a kept connection the server closed: once more on a new one
            syscall6(3, rb_fd[c] - 1, 0, 0, 0, 0, 0);
            rb_fd[c] = rb_connect() + 1;
            k = 0;
            rb_t0[c] = rb_now();
        } else {
            k = k + r;
        }
    }
    return 0;
}

fn rb_ieq(p: u64, s: u64) -> u64 {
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

fn rb_record(c: u64, ok: u64) -> u64 {
    let t = load64(rb_lt + rb_ln[c] * 8);
    let ns = rb_now() - rb_t0[c];
    if ns >= (1 << 40) {
        ns = (1 << 40) - 1;
    }
    store64(rb_smp + rb_ns * 8, (t << 40) | ns);
    rb_ns = rb_ns + 1;
    if ok == 0 {
        rb_err[t] = rb_err[t] + 1;
    }
    return 0;
}

// Whether connection c's response is whole: 0 no, 1 ok, 2 an error.
// eof: the server closed it.
fn rb_done(c: u64, eof: u64) -> u64 {
    let b = rb_buf[c];
    let n = rb_n[c];
    let he = 0;
    let i = 3;
    while i < n fuel RB_CAP {
        if load8(b + i) == 10 && load8(b + i - 1) == 13 && load8(b + i - 2) == 10 && load8(b + i - 3) == 13 {
            he = i + 1;
            break;
        }
        i = i + 1;
    }
    if he == 0 {
        return 2 * eof;
    }
    let cl = 0xffffffffffffffff;
    let cc = 0;
    i = 0;
    while i < he fuel 65536 {
        if load8(b + i) == 10 {
            if rb_ieq(b + i + 1, bufaddr(rb_cl)) == 1 {
                let j = i + 16;
                while load8(b + j) == ' ' fuel 16 {
                    j = j + 1;
                }
                cl = 0;
                while load8(b + j) >= '0' && load8(b + j) <= '9' fuel 20 {
                    cl = cl * 10 + load8(b + j) - '0';
                    j = j + 1;
                }
            }
            if rb_ieq(b + i + 1, bufaddr(rb_cc)) == 1 {
                cc = 1;
            }
        }
        i = i + 1;
    }
    if cl == 0xffffffffffffffff {
        if eof == 0 {
            return 0;
        }
        cl = n - he;
    }
    if n < he + cl {
        return 2 * eof;
    }
    if cc == 1 || rb_close == 1 {
        syscall6(3, rb_fd[c] - 1, 0, 0, 0, 0, 0);
        rb_fd[c] = 0;
    }
    if rb_dump == 1 {
        i = he;
        while i < he + cl fuel RB_CAP {
            put(load8(b + i));
            i = i + 1;
        }
        put(10);
    }
    // status 200 and "result" before any other key of the body's object
    if load8(b + 9) != '2' || load8(b + 10) != '0' || load8(b + 11) != '0' {
        return 2;
    }
    i = he;
    let lim = he + 64;
    if lim > n {
        lim = n;
    }
    while i + 8 <= lim fuel 64 {
        let k = 0;
        while k < 8 && load8(b + i + k) == rb_res[k] fuel 8 {
            k = k + 1;
        }
        if k == 8 {
            return 1;
        }
        i = i + 1;
    }
    return 2;
}

fn rb_sift(a: u64, i: u64, n: u64) -> u64 {
    while 2 * i + 1 < n fuel 64 {
        let c = 2 * i + 1;
        if c + 1 < n && load64(a + c * 8 + 8) > load64(a + c * 8) {
            c = c + 1;
        }
        if load64(a + i * 8) >= load64(a + c * 8) {
            return 0;
        }
        let t = load64(a + i * 8);
        store64(a + i * 8, load64(a + c * 8));
        store64(a + c * 8, t);
        i = c;
    }
    return 0;
}

fn rb_sort(a: u64, n: u64) -> u64 {
    let i = n / 2;
    while i > 0 fuel 1073741824 {
        i = i - 1;
        rb_sift(a, i, n);
    }
    let e = n;
    while e > 1 fuel 1073741824 {
        e = e - 1;
        let t = load64(a);
        store64(a, load64(a + e * 8));
        store64(a + e * 8, t);
        rb_sift(a, 0, e);
    }
    return 0;
}

fn rb_us(v: u64) -> u64 {
    // microseconds with one decimal
    let x = (v & ((1 << 40) - 1)) / 100;
    put_num(x / 10);
    put('.');
    put_num(x % 10);
    return 0;
}

fn main() -> u64 {
    rb_port = rb_num(1);
    let conns = rb_num(2);
    let total = rb_num(3);
    if argc() > 4 {
        rb_close = rb_num(4);
    }
    if argc() > 5 {
        rb_dump = rb_num(5);
    }
    if conns == 0 || conns > RB_MAXC || total == 0 || rb_port == 0 {
        exit(1);
    }
    rb_sa[0] = 2;
    rb_sa[2] = (rb_port >> 8) & 255;
    rb_sa[3] = rb_port & 255;
    rb_sa[4] = 127;
    rb_sa[7] = 1;
    rb_ls = mmap(RB_MAXL * 8);
    rb_le = mmap(RB_MAXL * 8);
    rb_lt = mmap(RB_MAXL * 8);
    rb_req = mmap(RB_CAP);
    rb_smp = mmap(total * 8 + 8);
    rb_pfd = mmap(RB_MAXC * 8);
    if rb_lines() == 0 {
        exit(1);
    }
    let c = 0;
    while c < conns fuel RB_MAXC {
        rb_buf[c] = mmap(RB_CAP);
        c = c + 1;
    }
    let t0 = rb_now();
    let started = 0;
    c = 0;
    while c < conns && started < total fuel RB_MAXC {
        rb_start(c);
        started = started + 1;
        c = c + 1;
    }
    let live = c;
    while rb_ns < total fuel 1073741824 {
        c = 0;
        while c < live fuel RB_MAXC {
            if rb_busy[c] == 1 {
                store64(rb_pfd + c * 8, (rb_fd[c] - 1) | (1 << 32));
            } else {
                store64(rb_pfd + c * 8, 0xffffffff);
            }
            c = c + 1;
        }
        let r = syscall6(7, rb_pfd, live, 30000, 0, 0, 0);
        if rb_bad(r) || r == 0 {
            exit(3);
        }
        c = 0;
        while c < live fuel RB_MAXC {
            if ((load64(rb_pfd + c * 8) >> 48) & 65535) != 0 && rb_busy[c] == 1 {
                let k = syscall6(0, rb_fd[c] - 1, rb_buf[c] + rb_n[c], RB_CAP - rb_n[c], 0, 0, 0);
                let eof = 0;
                if rb_bad(k) || k == 0 {
                    eof = 1;
                } else {
                    rb_n[c] = rb_n[c] + k;
                }
                let d = rb_done(c, eof);
                if d == 0 && eof == 1 {
                    d = 2;
                }
                if d != 0 {
                    if eof == 1 && rb_fd[c] != 0 {
                        syscall6(3, rb_fd[c] - 1, 0, 0, 0, 0, 0);
                        rb_fd[c] = 0;
                    }
                    rb_record(c, d == 1);
                    rb_busy[c] = 0;
                    if started < total {
                        rb_start(c);
                        started = started + 1;
                    }
                }
            }
            c = c + 1;
        }
    }
    if rb_dump == 1 {
        flush();
        return 0;
    }
    let ms = (rb_now() - t0) / 1000000;
    rb_sort(rb_smp, rb_ns);
    let t = 0;
    let s = 0;
    while t < rb_nt fuel RB_MAXT {
        let e = s;
        while e < rb_ns && (load64(rb_smp + e * 8) >> 40) == t fuel 1073741824 {
            e = e + 1;
        }
        let n = e - s;
        if n > 0 {
            put('L');
            put(' ');
            let p = rb_ts0[t];
            while p < rb_te0[t] fuel 256 {
                put(load8(p));
                p = p + 1;
            }
            put(' ');
            put_num(n);
            put(' ');
            put_num(rb_err[t]);
            put(' ');
            rb_us(load64(rb_smp + (s + (n - 1) / 2) * 8));
            put(' ');
            rb_us(load64(rb_smp + (s + (n - 1) * 90 / 100) * 8));
            put(' ');
            rb_us(load64(rb_smp + (s + (n - 1) * 99 / 100) * 8));
            put(' ');
            rb_us(load64(rb_smp + (e - 1) * 8));
            put(10);
        }
        s = e;
        t = t + 1;
    }
    put('T');
    put(' ');
    put_num(rb_ns);
    put(' ');
    put_num(ms);
    put(' ');
    put_num(rb_ns * 1000 / (ms + 1));
    put(10);
    flush();
    return 0;
}
@legacy;
