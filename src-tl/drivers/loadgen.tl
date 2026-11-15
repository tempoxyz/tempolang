// A pre-signed transaction blaster (scripts/mixnet/blast.sh): it signs
// nothing. loadgen <a.b.c.d:port> <file> <connections> <batch> <rate>
// [<seconds>] reads <file> (any size: mapped, not stdin), one signed
// transaction per line (the last word of the line, from 0x, so
// drivers/node_load.tl's "X <sender> <kind> 0x.." lines serve as they
// are), renders every request before the first is sent (HTTP/1.1 POST /
// with a JSON batch of <batch> eth_sendRawTransaction calls) and then only
// writes them: each of <connections> keep-alive connections holds one
// request in flight, and a new one starts while the transactions sent stay
// under <rate> per second since the first (0: as fast as the connections
// answer). It stops when the file is sent or after <seconds>. Each second
// it prints "B <unix> sent=<tx> ok=<tx> err=<tx>" (the second's
// transactions written and answered with a result or an error), and at the
// end "T sent=<n> ok=<n> err=<n> batches=<n> ms=<first write to last
// answer> offered=<tx/s written> acked=<tx/s answered>". The first error
// answer's first 300 bytes (from its first "error" key) go to stderr. A response is read whole (by its
// Content-Length) and its "result" and "error" keys counted; a non-200
// status or a closed connection counts every transaction of the batch as
// an error (the connection is opened again for the next request).
// Build: rt.tl drivers/loadgen.tl. Names lg_.

const LG_MAXC = 512;
const LG_RCAP = 8388608;     // response bytes per connection
var lg_arg: [u8; 256];
var lg_sa: [u8; 16];
var lg_ts: [u8; 16];
var lg_fd: [u64; 512];       // per connection: fd + 1, busy, batch, bytes read, buffer
var lg_busy: [u64; 512];
var lg_bt: [u64; 512];
var lg_n: [u64; 512];
var lg_buf: [u64; 512];
var lg_pfd: u64;
var lg_req: u64;             // every request, rendered
var lg_ro: u64;              // per batch: offset, length, transactions
var lg_rl: u64;
var lg_rk: u64;
var lg_nb: u64;
var lg_ok: u64;
var lg_err: u64;
var lg_sok: u64;             // this second's
var lg_serr: u64;
var lg_ssent: u64;
var lg_shown: u64;
var lg_hd: [u8; 96] = "POST / HTTP/1.1|Host: loadgen|Content-Type: application/json|Content-Length: ";
var lg_pre: [u8; 64] = "{\"jsonrpc\":\"2.0\",\"id\":";
var lg_mid: [u8; 64] = ",\"method\":\"eth_sendRawTransaction\",\"params\":[\"";
var lg_cl: [u8; 24] = "content-length:";
var lg_k: [u8; 96] = "sent\0ok\0err\0batches\0ms\0offered\0acked\0";

fn lg_bad(r: u64) -> u64 {
    return r >= 0xfffffffffffff000;
}

fn lg_now() -> u64 {
    syscall6(228, 1, bufaddr(lg_ts), 0, 0, 0, 0);
    return load64(bufaddr(lg_ts)) * 1000000000 + load64(bufaddr(lg_ts) + 8);
}

fn lg_unix() -> u64 {
    syscall6(228, 0, bufaddr(lg_ts), 0, 0, 0, 0);
    return load64(bufaddr(lg_ts));
}

fn lg_clear() -> u64 {
    let k = 0;
    while k < 256 fuel 256 {
        lg_arg[k] = 0;
        k = k + 1;
    }
    return 0;
}

fn lg_num(i: u64) -> u64 {
    lg_clear();
    argv(i, lg_arg, 0, 255);
    let v = 0;
    let k = 0;
    while k < 24 && lg_arg[k] >= '0' && lg_arg[k] <= '9' fuel 24 {
        v = v * 10 + lg_arg[k] - '0';
        k = k + 1;
    }
    return v;
}

// "a.b.c.d:port" into lg_sa.
fn lg_addr() -> u64 {
    lg_clear();
    argv(1, lg_arg, 0, 255);
    lg_sa[0] = 2;
    let k = 0;
    let part = 0;
    let v = 0;
    while k < 32 fuel 32 {
        let c = lg_arg[k];
        if c >= '0' && c <= '9' {
            v = v * 10 + c - '0';
        } else {
            if part < 4 {
                lg_sa[4 + part] = v & 255;
            } else {
                lg_sa[2] = (v >> 8) & 255;
                lg_sa[3] = v & 255;
            }
            part = part + 1;
            v = 0;
            if c == 0 {
                break;
            }
        }
        k = k + 1;
    }
    if part != 5 {
        exit(1);
    }
    return 0;
}

fn lg_connect() -> u64 {
    let fd = syscall6(41, 2, 1, 0, 0, 0, 0);
    if lg_bad(fd) {
        exit(2);
    }
    store64(bufaddr(lg_ts), 1);
    syscall6(54, fd, 6, 1, bufaddr(lg_ts), 4, 0);
    if lg_bad(syscall6(42, fd, bufaddr(lg_sa), 16, 0, 0, 0)) {
        exit(2);
    }
    return fd;
}

// The file named by argv 2, mapped read-only; its size goes to lg_rk
// (scratch until the batches exist).
fn lg_map() -> u64 {
    lg_clear();
    argv(2, lg_arg, 0, 255);
    let fd = syscall6(2, bufaddr(lg_arg), 0, 0, 0, 0, 0);
    if lg_bad(fd) {
        exit(1);
    }
    let size = syscall6(8, fd, 0, 2, 0, 0, 0);
    if lg_bad(size) || size == 0 {
        exit(1);
    }
    // mmap(0, size, PROT_READ, MAP_PRIVATE, fd, 0)
    let p = syscall6(9, 0, size, 1, 2, fd, 0);
    if lg_bad(p) {
        exit(1);
    }
    lg_rk = size;
    return p;
}

fn lg_lit(o: u64, s: u64) -> u64 {
    let i = 0;
    while load8(s + i) != 0 fuel 256 {
        if load8(s + i) == '|' {
            store8(lg_req + o, 13);
            store8(lg_req + o + 1, 10);
            o = o + 2;
        } else {
            store8(lg_req + o, load8(s + i));
            o = o + 1;
        }
        i = i + 1;
    }
    return o;
}

fn lg_dec(o: u64, v: u64) -> u64 {
    let d = 1;
    while d * 10 <= v fuel 20 {
        d = d * 10;
    }
    while d > 0 fuel 20 {
        store8(lg_req + o, '0' + (v / d) % 10);
        o = o + 1;
        d = d / 10;
    }
    return o;
}

fn lg_close(o: u64, bs: u64, body: u64, slot: u64, inb: u64) -> u64 {
    store8(lg_req + o, ']');
    o = o + 1;
    let bn = o - body;
    let d = 0;
    while d < 10 fuel 10 {
        store8(lg_req + slot + 9 - d, '0' + bn % 10);
        bn = bn / 10;
        d = d + 1;
    }
    store64(lg_ro + lg_nb * 8, bs);
    store64(lg_rl + lg_nb * 8, o - bs);
    store64(lg_rk + lg_nb * 8, inb);
    lg_nb = lg_nb + 1;
    return o;
}

// Renders the batches: per request the header with a fixed-width
// (10 digit, zero-padded) Content-Length filled in once the body is out.
fn lg_render(f: u64, size: u64, batch: u64) -> u64 {
    lg_req = mmap(size * 2 + 65536);
    lg_ro = mmap(size / 64 * 8 + 64);
    lg_rl = mmap(size / 64 * 8 + 64);
    lg_rk = mmap(size / 64 * 8 + 64);
    let o = 0;
    let i = 0;
    let inb = 0;        // transactions in the open batch
    let bs = 0;         // its request start, body start, length slot
    let body = 0;
    let slot = 0;
    let id = 0;
    while i < size fuel 1073741824 {
        let e = i;
        while e < size && load8(f + e) != 10 fuel 1048576 {
            e = e + 1;
        }
        let w = e;
        while w > i && (load8(f + w - 1) == 13 || load8(f + w - 1) == ' ') fuel 1048576 {
            w = w - 1;
        }
        // the line's last word
        let s = w;
        while s > i && load8(f + s - 1) != ' ' fuel 1048576 {
            s = s - 1;
        }
        if w > s + 2 && load8(f + s) == '0' && load8(f + s + 1) == 'x' {
            if inb == 0 {
                bs = o;
                o = lg_lit(o, bufaddr(lg_hd));
                slot = o;
                o = o + 10;
                store64(lg_req + o, 0x0a0d0a0d);
                o = o + 4;
                body = o;
                store8(lg_req + o, '[');
                o = o + 1;
            } else {
                store8(lg_req + o, ',');
                o = o + 1;
            }
            o = lg_lit(o, bufaddr(lg_pre));
            o = lg_dec(o, id);
            id = id + 1;
            o = lg_lit(o, bufaddr(lg_mid));
            let k = s;
            while k < w fuel 1048576 {
                store8(lg_req + o, load8(f + k));
                o = o + 1;
                k = k + 1;
            }
            store8(lg_req + o, '"');
            store8(lg_req + o + 1, ']');
            store8(lg_req + o + 2, '}');
            o = o + 3;
            inb = inb + 1;
            if inb == batch {
                o = lg_close(o, bs, body, slot, inb);
                inb = 0;
            }
        }
        i = e + 1;
    }
    if inb > 0 {
        o = lg_close(o, bs, body, slot, inb);
    }
    return lg_nb;
}

fn lg_write(c: u64, b: u64) -> u64 {
    if lg_fd[c] == 0 {
        lg_fd[c] = lg_connect() + 1;
    }
    let p = lg_req + load64(lg_ro + b * 8);
    let n = load64(lg_rl + b * 8);
    let k = 0;
    while k < n fuel 1073741824 {
        let r = syscall6(1, lg_fd[c] - 1, p + k, n - k, 0, 0, 0);
        if lg_bad(r) || r == 0 {
            // a kept connection the server closed: once more on a new one
            syscall6(3, lg_fd[c] - 1, 0, 0, 0, 0, 0);
            lg_fd[c] = lg_connect() + 1;
            k = 0;
        } else {
            k = k + r;
        }
    }
    lg_busy[c] = 1;
    lg_bt[c] = b;
    lg_n[c] = 0;
    lg_ssent = lg_ssent + load64(lg_rk + b * 8);
    return 0;
}

fn lg_ieq(p: u64, s: u64) -> u64 {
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

// The keys "result": (r 1) or "error": (r 0) in b..b+n.
fn lg_count(b: u64, n: u64, r: u64) -> u64 {
    let m = 0;
    let i = 0;
    while i + 9 <= n fuel 1073741824 {
        if load8(b + i) == '"' {
            if r == 1 && load8(b + i + 1) == 'r' && load8(b + i + 2) == 'e' && load8(b + i + 3) == 's' && load8(b + i + 7) == '"' && load8(b + i + 8) == ':' {
                m = m + 1;
            }
            if r == 0 && load8(b + i + 1) == 'e' && load8(b + i + 2) == 'r' && load8(b + i + 3) == 'r' && load8(b + i + 6) == '"' && load8(b + i + 7) == ':' {
                m = m + 1;
            }
        }
        i = i + 1;
    }
    return m;
}

fn lg_show(b: u64, n: u64) -> u64 {
    if lg_shown == 0 {
        lg_shown = 1;
        if n > 300 {
            n = 300;
        }
        syscall6(1, 2, b, n, 0, 0, 0);
        store8(bufaddr(lg_ts), 10);
        syscall6(1, 2, bufaddr(lg_ts), 1, 0, 0, 0);
    }
    return 0;
}

fn lg_fail(b: u64, n: u64, txs: u64) -> u64 {
    lg_serr = lg_serr + txs;
    lg_err = lg_err + txs;
    lg_show(b, n);
    return 1;
}

// Whether connection c's response is whole (1) or not yet (0); eof: the
// server closed it. Counts its transactions when whole.
fn lg_done(c: u64, eof: u64) -> u64 {
    let b = lg_buf[c];
    let n = lg_n[c];
    let txs = load64(lg_rk + lg_bt[c] * 8);
    let he = 0;
    let i = 3;
    while i < n fuel LG_RCAP {
        if load8(b + i) == 10 && load8(b + i - 1) == 13 && load8(b + i - 2) == 10 && load8(b + i - 3) == 13 {
            he = i + 1;
            break;
        }
        i = i + 1;
    }
    let cl = 0xffffffffffffffff;
    if he > 0 {
        i = 0;
        while i < he fuel 65536 {
            if load8(b + i) == 10 && lg_ieq(b + i + 1, bufaddr(lg_cl)) == 1 {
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
            i = i + 1;
        }
    }
    if he == 0 || cl == 0xffffffffffffffff || n < he + cl {
        if eof == 0 && n < LG_RCAP {
            return 0;
        }
        return lg_fail(b, n, txs);
    }
    if load8(b + 9) != '2' || load8(b + 10) != '0' || load8(b + 11) != '0' {
        return lg_fail(b, n, txs);
    }
    let ok = lg_count(b + he, cl, 1);
    let er = lg_count(b + he, cl, 0);
    if ok + er < txs {
        er = txs - ok;
    }
    if er > 0 {
        // from the first error's object
        let x = he;
        while x + 9 <= he + cl && lg_count(b + x, 9, 0) == 0 fuel LG_RCAP {
            x = x + 1;
        }
        lg_show(b + x, he + cl - x);
    }
    lg_sok = lg_sok + ok;
    lg_ok = lg_ok + ok;
    lg_serr = lg_serr + er;
    lg_err = lg_err + er;
    return 1;
}

fn lg_kv(k: u64, v: u64) -> u64 {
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

fn lg_line(t: u64) -> u64 {
    let kk = bufaddr(lg_k);
    put('B');
    put(' ');
    put_num(t);
    lg_kv(kk, lg_ssent);
    lg_kv(kk + 5, lg_sok);
    lg_kv(kk + 8, lg_serr);
    put(10);
    flush();
    lg_ssent = 0;
    lg_sok = 0;
    lg_serr = 0;
    return 0;
}

fn main() -> u64 {
    if argc() < 6 {
        exit(1);
    }
    lg_addr();
    let conns = lg_num(3);
    let batch = lg_num(4);
    let rate = lg_num(5);
    let secs = 0;
    if argc() > 6 {
        secs = lg_num(6);
    }
    if conns == 0 || conns > LG_MAXC || batch == 0 {
        exit(1);
    }
    let f = lg_map();
    let nb = lg_render(f, lg_rk, batch);
    if nb == 0 {
        exit(1);
    }
    lg_pfd = mmap(LG_MAXC * 8);
    let c = 0;
    while c < conns fuel LG_MAXC {
        lg_buf[c] = mmap(LG_RCAP);
        lg_fd[c] = lg_connect() + 1;
        c = c + 1;
    }
    let t0 = lg_now();
    let tw = t0;          // the last write's
    let next = 0;         // the next batch
    let sent = 0;         // transactions written
    let live = 0;         // requests in flight
    let sec = lg_unix();
    let stop = 0;
    while (next < nb && stop == 0) || live > 0 fuel 1073741824 {
        let now = lg_now();
        if secs > 0 && now - t0 >= secs * 1000000000 {
            stop = 1;
        }
        // start what the rate allows on idle connections
        let wait = 0;
        c = 0;
        while c < conns && next < nb && stop == 0 fuel LG_MAXC {
            if lg_busy[c] == 0 {
                if rate > 0 && (sent + load64(lg_rk + next * 8)) * 1000 > rate * ((now - t0) / 1000000 + 1) {
                    wait = 1;
                    break;
                }
                sent = sent + load64(lg_rk + next * 8);
                lg_write(c, next);
                tw = lg_now();
                next = next + 1;
                live = live + 1;
            }
            c = c + 1;
        }
        c = 0;
        while c < conns fuel LG_MAXC {
            if lg_busy[c] == 1 {
                store64(lg_pfd + c * 8, (lg_fd[c] - 1) | (1 << 32));
            } else {
                store64(lg_pfd + c * 8, 0xffffffff);
            }
            c = c + 1;
        }
        let to = 1000;
        if wait == 1 {
            to = 1;
        }
        let r = syscall6(7, lg_pfd, conns, to, 0, 0, 0);
        if lg_bad(r) {
            r = 0;
        }
        c = 0;
        while c < conns && r > 0 fuel LG_MAXC {
            if ((load64(lg_pfd + c * 8) >> 48) & 65535) != 0 && lg_busy[c] == 1 {
                let k = syscall6(0, lg_fd[c] - 1, lg_buf[c] + lg_n[c], LG_RCAP - lg_n[c], 0, 0, 0);
                let eof = 0;
                if lg_bad(k) || k == 0 {
                    eof = 1;
                } else {
                    lg_n[c] = lg_n[c] + k;
                }
                if lg_done(c, eof) == 1 {
                    lg_busy[c] = 0;
                    live = live - 1;
                    if eof == 1 {
                        syscall6(3, lg_fd[c] - 1, 0, 0, 0, 0, 0);
                        lg_fd[c] = 0;
                    }
                }
            }
            c = c + 1;
        }
        let u = lg_unix();
        if u != sec {
            lg_line(sec);
            sec = u;
        }
    }
    lg_line(sec);
    let ms = (lg_now() - t0) / 1000000;
    let wms = (tw - t0) / 1000000;
    if ms == 0 {
        ms = 1;
    }
    if wms == 0 {
        wms = 1;
    }
    let kk = bufaddr(lg_k);
    put('T');
    lg_kv(kk, sent);
    lg_kv(kk + 5, lg_ok);
    lg_kv(kk + 8, lg_err);
    lg_kv(kk + 12, next);
    lg_kv(kk + 20, ms);
    lg_kv(kk + 23, sent * 1000 / wms);
    lg_kv(kk + 31, (lg_ok + lg_err) * 1000 / ms);
    put(10);
    flush();
    return 0;
}

@legacy;
