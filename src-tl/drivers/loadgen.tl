// A pre-signed transaction blaster (scripts/mixnet/blast.sh): it signs
// nothing. loadgen <a.b.c.d:port>[,<a.b.c.d:port>..] <file> <connections>
// <batch> <rate> [<seconds>] [<depth>] reads <file> (any size: mapped, not
// stdin), one signed transaction per line (the last word of the line, from
// 0x, so drivers/node_load.tl's "X <sender> <kind> 0x.." lines serve as
// they are). It indexes batch counts before sending and renders one request
// at a time (HTTP/1.1 POST / with a JSON batch of <batch>
// eth_sendRawTransaction calls) into a reusable buffer. The mapped input
// must stay unchanged until the process exits. Connection c goes to address
// c mod the number of addresses; each keeps up to <depth> requests in flight (HTTP/1.1
// pipelining, default 1, at most 64: answers come back in order), and a
// new one starts while the transactions sent stay under <rate> per second
// since the first
// (0: as fast as the connections answer). It stops when the file is sent
// or after <seconds> (0: no limit). Each second it prints "B <unix>
// sent=<tx> ok=<tx> err=<tx> wait_ms=<ms>" (the second's transactions
// written and answered with a result or an error, and its answers' mean
// wait). B labels are the starting Unix second plus elapsed monotonic seconds,
// not repeated wall-clock reads. Events are observed at their counter commit;
// closed empty intervals mean no counted complete event was observed there.
// The final B alone appends "partial=1" (even at an exact boundary); it is
// excluded from full-second throughput comparisons, but included in B/T sums.
// At the end "T sent=<n> ok=<n>
// err=<n> batches=<n> ms=<first write to last answer> offered=<tx/s
// written, over the first to the last write> acked=<tx/s answered>
// wait_ms=<mean ms from a request's write to its answer> wait_max=<ms>
// short=<tx the rate asked by the last write but not written: every
// connection's <depth> requests were waiting on answers>". The
// first error answer's first 300 bytes (from its first "error" key) go to
// stderr. A response is read whole (by its Content-Length) and its
// "result" and "error" keys counted; a non-200 status counts every
// transaction of its batch as an error, and a closed connection every
// transaction of the batches in flight on it (the connection is opened
// again for the next request). Build: rt.tl drivers/loadgen.tl. Names lg_.

const LG_MAXC = 512;
const LG_MAXT = 64;          // addresses
const LG_QD = 64;            // requests in flight per connection at most
const LG_RCAP = 8388608;     // response bytes per connection
var lg_arg: [u8; 1024];
var lg_sa: [u8; 1024];       // per address: a sockaddr_in (16 bytes)
@capacity(LG_MAXT, drop) var lg_nt: u64;   // addresses parsed (more are left out)
var lg_ts: [u8; 16];
var lg_fd: [u64; 512];       // per connection: fd + 1 (0: closed)
var lg_q: [u64; 512];        // requests in flight
var lg_qh: [u64; 512];       // the oldest's slot in lg_fifo
var lg_fifo: [u64; 32768];   // [c * LG_QD + slot]: the batch of each request in flight
var lg_ft: [u64; 32768];     // [c * LG_QD + slot]: its write's time (ns)
var lg_wsum: u64;            // answer waits: first write to answer, summed (ns)
var lg_wn: u64;              // requests answered
var lg_wmax: u64;            // the longest wait (ns)
var lg_swsum: u64;           // this second's
var lg_swn: u64;
var lg_n: [u64; 512];        // response bytes buffered
var lg_off: [u64; 512];      // the next response's offset in them
var lg_buf: [u64; 512];
var lg_pfd: u64;
var lg_req: u64;             // one request, stable throughout lg_write retries
var lg_input: u64;           // immutable mapped input, size and next line
var lg_size: u64;
var lg_cursor: u64;
var lg_id: u64;              // the next JSON-RPC id across batches
var lg_rk: u64;              // per batch: transactions (no rendered HTTP index)
var lg_nb: u64;
var lg_ok: u64;
var lg_err: u64;
var lg_cer: u64;             // lg_count's "error" keys
var lg_sok: u64;             // this second's
var lg_serr: u64;
var lg_ssent: u64;
var lg_shown: u64;
// Event-bin state belongs to the one synchronous client thread. No oracle data.
var lg_bt0: u64;             // monotonic measurement origin
var lg_bu0: u64;             // starting Unix label, sampled once
var lg_bsec: u64;            // current open interval's monotonic index
var lg_bkey: [u8; 16] = "partial\0";
var lg_hd: [u8; 96] = "POST / HTTP/1.1|Host: loadgen|Content-Type: application/json|Content-Length: ";
var lg_pre: [u8; 64] = "{\"jsonrpc\":\"2.0\",\"id\":";
var lg_mid: [u8; 64] = ",\"method\":\"eth_sendRawTransaction\",\"params\":[\"";
var lg_cl: [u8; 24] = "content-length:";
var lg_k: [u8; 96] = "sent\0ok\0err\0batches\0ms\0offered\0acked\0wait_ms\0wait_max\0short\0";

// write-accounting: begin
// Final T additions only: positive socket write(2) returns, NOT physical
// wire packets/bytes, delivered requests, unique hashes or server admissions.
// wr_bytes includes HTTP headers/body and repeated prefixes; wr_calls counts
// positive syscall returns, not requests. wr_reqs/wr_txs count a request/calls
// only after its complete write. An error/zero return resets the current
// attempt: wr_retry0 when k==0, wr_retryp/wr_pbytes for its incomplete prefix.
// wr_rreqs/wr_rtxs are completed requests/calls with ANY retry;
// wr_preqs/wr_ptxs are the subset fully resent after a partial-prefix retry.
// A zero-byte failed attempt adds no bytes, completed request or resend.
// New sums saturate at u64 max; wr_sat=1 makes their exactness unusable.
const LG_WCN = 11;
var lg_wc: [u64; 11];
var lg_wsat: u64;
// Scratch flags: lg_write is synchronous/non-reentrant in this single thread.
// Globals avoid adding live locals to the legacy driver's write loop.
var lg_wretry: u64;
var lg_wpartial: u64;
var lg_wkeys: [u8; 128] = "wr_bytes\0wr_calls\0wr_reqs\0wr_txs\0wr_retry0\0wr_retryp\0wr_pbytes\0wr_rreqs\0wr_rtxs\0wr_preqs\0wr_ptxs\0wr_sat\0";

@total fn lg_wadd(i: u64, n: u64) -> u64 {
    if i >= LG_WCN {
        lg_wsat = 1;
        return 0;
    }
    let v = lg_wc[i];
    if n > 0xffffffffffffffff - v {
        lg_wc[i] = 0xffffffffffffffff;
        lg_wsat = 1;
    } else {
        lg_wc[i] = v + n;
    }
    return 0;
}

// write-accounting: end
@total fn lg_bad(r: u64) -> u64 {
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

@total fn lg_clear() -> u64 {
    let k = 0;
    while k < 1024 fuel 1024 {
        lg_arg[k] = 0;
        k = k + 1;
    }
    return 0;
}

fn lg_num(i: u64) -> u64 {
    lg_clear();
    argv(i, lg_arg, 0, 1023);
    let v = 0;
    let k = 0;
    while k < 24 && lg_arg[k] >= '0' && lg_arg[k] <= '9' fuel 24 {
        v = v * 10 + lg_arg[k] - '0';
        k = k + 1;
    }
    return v;
}

// "a.b.c.d:port[,a.b.c.d:port..]" into lg_sa, their count into lg_nt.
fn lg_addr() -> u64 {
    lg_clear();
    argv(1, lg_arg, 0, 1023);
    let k = 0;
    let part = 0;
    let v = 0;
    lg_nt = 0;
    while k < 1024 && lg_nt < LG_MAXT fuel 1024 {
        let c = lg_arg[k];
        let a = lg_nt * 16;
        if c >= '0' && c <= '9' {
            v = v * 10 + c - '0';
        } else {
            if part < 4 {
                lg_sa[a + 4 + part] = v & 255;
            } else {
                lg_sa[a + 2] = (v >> 8) & 255;
                lg_sa[a + 3] = v & 255;
            }
            part = part + 1;
            v = 0;
            if c == ',' || c == 0 {
                if part != 5 {
                    exit(1);
                }
                lg_sa[a] = 2;
                lg_nt = lg_nt + 1;
                part = 0;
            }
            if c == 0 {
                break;
            }
        }
        k = k + 1;
    }
    if lg_nt == 0 {
        exit(1);
    }
    return 0;
}

fn lg_connect(c: u64) -> u64 {
    let fd = syscall6(41, 2, 1, 0, 0, 0, 0);
    if lg_bad(fd) {
        exit(2);
    }
    store64(bufaddr(lg_ts), 1);
    syscall6(54, fd, 6, 1, bufaddr(lg_ts), 4, 0);
    if lg_bad(syscall6(42, fd, bufaddr(lg_sa) + (c % lg_nt) * 16, 16, 0, 0, 0)) {
        exit(2);
    }
    return fd;
}

// The file named by argv 2, mapped read-only; its size goes to lg_rk
// (scratch until the batches exist).
fn lg_map() -> u64 {
    lg_clear();
    argv(2, lg_arg, 0, 1023);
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

fn lg_close(o: u64, body: u64, slot: u64) -> u64 {
    store8(lg_req + o, ']');
    o = o + 1;
    let bn = o - body;
    let d = 0;
    while d < 10 fuel 10 {
        store8(lg_req + slot + 9 - d, '0' + bn % 10);
        bn = bn / 10;
        d = d + 1;
    }
    return o;
}

// Index counts, not HTTP bytes. The legacy line selection is repeated
// below on demand; input must remain immutable. Request scratch is bounded
// by one batch's longest word plus conservative JSON/header/ID padding.
fn lg_render(f: u64, size: u64, batch: u64) -> u64 {
    lg_input = f;
    lg_size = size;
    lg_cursor = 0;
    lg_id = 0;
    let count = 0;
    let longest = 0;
    let i = 0;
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
            count = count + 1;
            if w - s > longest {
                longest = w - s;
            }
        }
        i = e + 1;
    }
    if count == 0 {
        return 0;
    }
    lg_nb = (count - 1) / batch + 1;
    if lg_nb > 0xffffffffffffffff / 8 {
        exit(1);
    }
    lg_rk = mmap(lg_nb * 8);
    let b = 0;
    let left = count;
    while b < lg_nb fuel 1073741824 {
        let n = batch;
        if left < n {
            n = left;
        }
        store64(lg_rk + b * 8, n);
        left = left - n;
        b = b + 1;
    }
    let per = batch;
    if count < per {
        per = count;
    }
    // Each call adds <128 bytes besides its word (including a 20-digit
    // u64 ID and comma); header/brackets and store64's tail fit in 128.
    // Check the arithmetic before allocating the single reusable buffer.
    if longest > 0xffffffffffffffff - 128 {
        exit(1);
    }
    if per > (0xffffffffffffffff - 128) / (longest + 128) {
        exit(1);
    }
    lg_req = mmap(128 + per * (longest + 128));
    return lg_nb;
}

// Called once per new batch, never on retry. Blocking sendto copies the
// whole request before another batch can reuse its bytes; the FIFO keeps
// only batch numbers/counts, not pointers into this scratch buffer.
fn lg_next(batch: u64) -> u64 {
    let f = lg_input;
    let size = lg_size;
    let o = 0;
    let i = lg_cursor;
    let inb = 0;
    let body = 0;
    let slot = 0;
    let id = lg_id;
    while i < size && inb < batch fuel 1073741824 {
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
            while k + 8 <= w fuel 1048576 {
                store64(lg_req + o, load64(f + k));
                o = o + 8;
                k = k + 8;
            }
            while k < w fuel 8 {
                store8(lg_req + o, load8(f + k));
                o = o + 1;
                k = k + 1;
            }
            store8(lg_req + o, '"');
            store8(lg_req + o + 1, ']');
            store8(lg_req + o + 2, '}');
            o = o + 3;
            inb = inb + 1;
        }
        i = e + 1;
    }
    if inb != batch {
        exit(1);
    }
    o = lg_close(o, body, slot);
    lg_cursor = i;
    lg_id = id;
    return o;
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

// Close only intervals strictly before this observation. Capture the event
// time ONCE: lg_line/flush may block, but cannot move an already observed event
// to a later bin. No other counted event can occur during synchronous output.
// The next event/idle tick accounts for that output gap, without padding counts.
fn lg_tick() -> u64 {
    let now = lg_now();
    let sec = (now - lg_bt0) / 1000000000;
    while lg_bsec < sec fuel 1073741824 {
        lg_line(lg_bu0 + lg_bsec, 0);
        lg_bsec = lg_bsec + 1;
    }
    // Do not silently merge events if the finite catch-up bound is exhausted.
    if lg_bsec != sec {
        exit(3);
    }
    return now;
}

// One fully framed/parsed answer is one indivisible accounting event. Preserve
// the legacy wait sample (taken on discovering the whole response), all result/
// error rules, and request-weighted wait means. No output between mutations.
fn lg_answer(ok: u64, er: u64, w: u64) -> u64 {
    lg_tick();
    lg_wsum = lg_wsum + w;
    lg_wn = lg_wn + 1;
    lg_swsum = lg_swsum + w;
    lg_swn = lg_swn + 1;
    if w > lg_wmax {
        lg_wmax = w;
    }
    lg_sok = lg_sok + ok;
    lg_ok = lg_ok + ok;
    lg_serr = lg_serr + er;
    lg_err = lg_err + er;
    return 0;
}

fn lg_fail(b: u64, n: u64, txs: u64) -> u64 {
    lg_tick();
    lg_serr = lg_serr + txs;
    lg_err = lg_err + txs;
    lg_show(b, n);
    return 1;
}

fn lg_pop(c: u64) -> u64 {
    let b = lg_fifo[c * LG_QD + lg_qh[c]];
    lg_qh[c] = (lg_qh[c] + 1) % LG_QD;
    lg_q[c] = lg_q[c] - 1;
    return b;
}

// Connection c is lost: every request in flight on it failed; closed, its
// buffer emptied. Returns the requests it had in flight.
fn lg_lose(c: u64) -> u64 {
    let m = lg_q[c];
    while lg_q[c] > 0 fuel LG_QD {
        lg_fail(lg_buf[c] + lg_off[c], lg_n[c] - lg_off[c], load64(lg_rk + lg_pop(c) * 8));
    }
    if lg_fd[c] != 0 {
        syscall6(3, lg_fd[c] - 1, 0, 0, 0, 0, 0);
    }
    lg_fd[c] = 0;
    lg_n[c] = 0;
    lg_off[c] = 0;
    lg_qh[c] = 0;
    return m;
}

// Writes batch b's request on connection c (opened if closed). A write
// that fails loses the connection (and what was in flight on it) and goes
// once more on a new one. Returns the requests lost.
fn lg_write(c: u64, b: u64) -> u64 {
    let lost = 0;
    // write-accounting: begin
    lg_wretry = 0;
    lg_wpartial = 0;
    // write-accounting: end
    if lg_fd[c] == 0 {
        lg_fd[c] = lg_connect(c) + 1;
    }
    let p = lg_req;
    let n = lg_next(load64(lg_rk + b * 8));
    let k = 0;
    while k < n fuel 1073741824 {
        // sendto(MSG_NOSIGNAL): a closed peer must reach lg_lose, not SIGPIPE.
        let r = syscall6(44, lg_fd[c] - 1, p + k, n - k, 16384, 0, 0);
        if lg_bad(r) || r == 0 {
            // write-accounting: begin
            lg_wretry = 1;
            if k == 0 {
                lg_wadd(4, 1);
            } else {
                lg_wadd(5, 1);
                lg_wadd(6, k);
                lg_wpartial = 1;
            }
            // write-accounting: end
            lost = lost + lg_lose(c);
            lg_fd[c] = lg_connect(c) + 1;
            k = 0;
        } else {
            // write-accounting: begin
            // Linux socket send returned r>0; only this branch accepts bytes.
            lg_wadd(0, r);
            lg_wadd(1, 1);
            // write-accounting: end
            k = k + r;
        }
    }
    // write-accounting: begin
    // Do not assume loop exit proves completion (including its fuel bound).
    if n > 0 && k == n {
        lg_wadd(2, 1);
        lg_wadd(3, load64(lg_rk + b * 8));
        if lg_wretry != 0 {
            lg_wadd(7, 1);
            lg_wadd(8, load64(lg_rk + b * 8));
        }
        if lg_wpartial != 0 {
            lg_wadd(9, 1);
            lg_wadd(10, load64(lg_rk + b * 8));
        }
    }
    // write-accounting: end
    lg_fifo[c * LG_QD + (lg_qh[c] + lg_q[c]) % LG_QD] = b;
    lg_ft[c * LG_QD + (lg_qh[c] + lg_q[c]) % LG_QD] = lg_now();
    lg_q[c] = lg_q[c] + 1;
    lg_tick();
    lg_ssent = lg_ssent + load64(lg_rk + b * 8);
    return lost;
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

// 1 for "result": at p, 2 for "error":, else 0 (p .. e readable).
fn lg_key(p: u64, e: u64) -> u64 {
    if p + 9 <= e && load8(p + 1) == 'r' && load8(p + 2) == 'e' && load8(p + 3) == 's' && load8(p + 7) == '"' && load8(p + 8) == ':' {
        return 1;
    }
    if p + 8 <= e && load8(p + 1) == 'e' && load8(p + 2) == 'r' && load8(p + 3) == 'r' && load8(p + 6) == '"' && load8(p + 7) == ':' {
        return 2;
    }
    return 0;
}

// The "result": keys in b..b+n; the "error": keys into lg_cer. Eight
// bytes a step: only words holding a '"' are looked at byte by byte.
fn lg_count(b: u64, n: u64) -> u64 {
    let ok = 0;
    let er = 0;
    let e = b + n;
    let i = 0;
    while i + 8 <= n fuel 1073741824 {
        let v = load64(b + i) ^ 0x2222222222222222;
        if (wsub(v, 0x0101010101010101) & (v ^ 0xffffffffffffffff) & 0x8080808080808080) != 0 {
            let j = 0;
            while j < 8 fuel 8 {
                if load8(b + i + j) == '"' {
                    let x = lg_key(b + i + j, e);
                    if x == 1 {
                        ok = ok + 1;
                    } else if x == 2 {
                        er = er + 1;
                    }
                }
                j = j + 1;
            }
        }
        i = i + 8;
    }
    while i < n fuel 8 {
        if load8(b + i) == '"' {
            let x = lg_key(b + i, e);
            if x == 1 {
                ok = ok + 1;
            } else if x == 2 {
                er = er + 1;
            }
        }
        i = i + 1;
    }
    lg_cer = er;
    return ok;
}

// The next response on connection c, when it is whole: counted against
// the oldest request in flight, which it ends; returns 1. 0: not whole
// yet.
fn lg_take(c: u64) -> u64 {
    let b = lg_buf[c] + lg_off[c];
    let n = lg_n[c] - lg_off[c];
    let he = 0;
    let i = 3;
    while i < n fuel LG_RCAP {
        if load8(b + i) == 10 && load8(b + i - 1) == 13 && load8(b + i - 2) == 10 && load8(b + i - 3) == 13 {
            he = i + 1;
            break;
        }
        i = i + 1;
    }
    if he == 0 {
        return 0;
    }
    let cl = 0xffffffffffffffff;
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
    if cl == 0xffffffffffffffff || n < he + cl {
        return 0;
    }
    let w = lg_now() - lg_ft[c * LG_QD + lg_qh[c]];
    let txs = load64(lg_rk + lg_pop(c) * 8);
    lg_off[c] = lg_off[c] + he + cl;
    if load8(b + 9) != '2' || load8(b + 10) != '0' || load8(b + 11) != '0' {
        lg_answer(0, txs, w);
        lg_show(b, he + cl);
        return 1;
    }
    let ok = lg_count(b + he, cl);
    let er = lg_cer;
    if ok + er < txs {
        er = txs - ok;
    }
    lg_answer(ok, er, w);
    if er > 0 {
        // from the first error's object
        let x = he;
        while x + 8 <= he + cl && lg_key(b + x, b + he + cl) != 2 fuel LG_RCAP {
            x = x + 1;
        }
        lg_show(b + x, he + cl - x);
    }
    return 1;
}

// Reads what connection c has; returns the requests it ended (answered or
// lost).
fn lg_read(c: u64) -> u64 {
    if lg_off[c] > 0 && lg_n[c] + 1048576 > LG_RCAP {
        let m = lg_n[c] - lg_off[c];
        let s = lg_buf[c] + lg_off[c];
        let i = 0;
        while i < m fuel LG_RCAP {
            store64(lg_buf[c] + i, load64(s + i));
            i = i + 8;
        }
        lg_n[c] = m;
        lg_off[c] = 0;
    }
    let k = syscall6(0, lg_fd[c] - 1, lg_buf[c] + lg_n[c], LG_RCAP - lg_n[c], 0, 0, 0);
    if lg_bad(k) || k == 0 || lg_n[c] == LG_RCAP {
        return lg_lose(c);
    }
    lg_n[c] = lg_n[c] + k;
    let ended = 0;
    while lg_q[c] > 0 && lg_take(c) == 1 fuel LG_QD {
        ended = ended + 1;
    }
    if lg_off[c] == lg_n[c] {
        lg_off[c] = 0;
        lg_n[c] = 0;
    }
    return ended;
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

// write-accounting: begin
fn lg_wreport() -> u64 {
    let k = bufaddr(lg_wkeys);
    lg_kv(k + 0, lg_wc[0]);
    lg_kv(k + 9, lg_wc[1]);
    lg_kv(k + 18, lg_wc[2]);
    lg_kv(k + 26, lg_wc[3]);
    lg_kv(k + 33, lg_wc[4]);
    lg_kv(k + 43, lg_wc[5]);
    lg_kv(k + 53, lg_wc[6]);
    lg_kv(k + 63, lg_wc[7]);
    lg_kv(k + 72, lg_wc[8]);
    lg_kv(k + 80, lg_wc[9]);
    lg_kv(k + 89, lg_wc[10]);
    lg_kv(k + 97, lg_wsat);
    return 0;
}

// write-accounting: end
fn lg_line(t: u64, partial: u64) -> u64 {
    let kk = bufaddr(lg_k);
    put('B');
    put(' ');
    put_num(t);
    lg_kv(kk, lg_ssent);
    lg_kv(kk + 5, lg_sok);
    lg_kv(kk + 8, lg_serr);
    if lg_swn > 0 {
        lg_kv(kk + 37, lg_swsum / lg_swn / 1000000);
    } else {
        lg_kv(kk + 37, 0);
    }
    if partial != 0 {
        lg_kv(bufaddr(lg_bkey), 1);
    }
    put(10);
    flush();
    lg_swsum = 0;
    lg_swn = 0;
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
    let depth = 1;
    if argc() > 7 {
        depth = lg_num(7);
    }
    if conns == 0 || conns > LG_MAXC || batch == 0 || depth == 0 || depth > LG_QD {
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
        lg_buf[c] = mmap(LG_RCAP + 8);
        lg_fd[c] = lg_connect(c) + 1;
        c = c + 1;
    }
    let t0 = lg_now();
    let u0 = lg_unix();
    let tw = t0;          // the last write's
    let next = 0;         // the next batch
    let sent = 0;         // transactions written
    let live = 0;         // requests in flight
    lg_bt0 = t0;
    lg_bu0 = u0;
    lg_bsec = 0;
    let stop = 0;
    while (next < nb && stop == 0) || live > 0 fuel 1073741824 {
        let now = lg_now();
        if secs > 0 && now - t0 >= secs * 1000000000 {
            stop = 1;
        }
        // start what the rate allows on connections with room
        let wait = 0;
        let wrote = next;
        c = 0;
        while c < conns && next < nb && stop == 0 && wait == 0 fuel LG_MAXC {
            // lg_write can empty the queue on loss: bound attempts, not occupancy.
            let issued = 0;
            while issued < LG_QD && lg_q[c] < depth && next < nb fuel LG_QD {
                issued = issued + 1;
                if rate > 0 && (sent + load64(lg_rk + next * 8)) * 1000 > rate * ((now - t0) / 1000000 + 1) {
                    wait = 1;
                    break;
                }
                sent = sent + load64(lg_rk + next * 8);
                live = live + 1 - lg_write(c, next);
                next = next + 1;
            }
            c = c + 1;
        }
        if next > wrote {
            tw = lg_now();
        }
        c = 0;
        while c < conns fuel LG_MAXC {
            if lg_q[c] > 0 {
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
            if ((load64(lg_pfd + c * 8) >> 48) & 65535) != 0 && lg_q[c] > 0 {
                live = live - lg_read(c);
            }
            c = c + 1;
        }
        lg_tick();
    }
    lg_tick();
    lg_line(lg_bu0 + lg_bsec, 1);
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
    if lg_wn > 0 {
        lg_kv(kk + 37, lg_wsum / lg_wn / 1000000);
    } else {
        lg_kv(kk + 37, 0);
    }
    lg_kv(kk + 45, lg_wmax / 1000000);
    // what the rate asked over the writes and was not written: the
    // connections' requests in flight (depth) were all waiting on answers
    let want = rate * wms / 1000;
    if want > sent + batch {
        lg_kv(kk + 54, want - sent);
    } else {
        lg_kv(kk + 54, 0);
    }
    // write-accounting: begin
    lg_wreport();
    // write-accounting: end
    put(10);
    flush();
    return 0;
}

@legacy;
