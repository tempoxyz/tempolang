// A WebSocket JSON-RPC test client (tests/node/rpc_ws): connects to
// 127.0.0.1:<port> (argv 1), upgrades (checking Sec-WebSocket-Accept), and
// runs commands from its stdin, one per line, while it prints every text
// frame it receives as "M <payload>" (flushed at once):
//   S <text>       send <text> as one masked text frame
//   F <k> <text>   send <text> as k fragments (a text frame without FIN,
//                  continuation frames, the last with FIN), a ping "tl"
//                  after the first
//   X <hex>        send the bytes <hex> as they are (a hand-made frame)
//   W <n> <ms>     wait until n frames in all have arrived, or ms pass
//   Q              send a close frame and exit
// A pong prints as "P <payload>", a close frame as "C <status>" (then exit
// 3). Exits 2 when it cannot connect or upgrade within 20 s, 3 when the
// connection drops. Build: rt.tl crypto/sha1.tl node/rlp.tl node/ws.tl
// drivers/ws_client.tl. Names wc_.

const WC_CAP = 16777216;
var wc_arg: [u8; 16];
var wc_sa: [u8; 16];
var wc_pfd: [u8; 16];
var wc_ts: [u8; 16];
var wc_fd: u64;
var wc_in: u64;          // socket bytes
var wc_inn: u64;
var wc_cmd: u64;         // stdin bytes
var wc_cmdn: u64;
var wc_eof: u64;
var wc_got: u64;         // text frames received
var wc_fr: u64;          // outgoing frame
var wc_key: [u8; 32] = "dGhlIHNhbXBsZSBub25jZQ==";
var wc_acc: [u8; 32];
var wc_mk: [u8; 4];
var wc_req1: [u8; 64] = "GET / HTTP/1.1|Host: 127.0.0.1|Upgrade: websocket|";
var wc_req2: [u8; 96] = "Connection: Upgrade|Sec-WebSocket-Version: 13|Sec-WebSocket-Key: ";
var wc_hacc: [u8; 24] = "sec-websocket-accept:";

@total fn wc_bad(r: u64) -> u64 {
    return r >= 0xfffffffffffff000;
}

fn wc_now_ms() -> u64 {
    syscall6(228, 1, bufaddr(wc_ts), 0, 0, 0, 0);
    return load64(bufaddr(wc_ts)) * 1000 + load64(bufaddr(wc_ts) + 8) / 1000000;
}

fn wc_write(p: u64, n: u64) -> u64 {
    let k = 0;
    while k < n fuel 1073741824 {
        let r = syscall6(1, wc_fd, p + k, n - k, 0, 0, 0);
        if wc_bad(r) || r == 0 {
            exit(3);
        }
        k = k + r;
    }
    return 0;
}

// The literal s with '|' as CRLF into wc_fr at o; returns the new end.
fn wc_lit(o: u64, s: u64) -> u64 {
    let i = 0;
    while load8(s + i) != 0 fuel 4096 {
        if load8(s + i) == '|' {
            store8(wc_fr + o, 13);
            store8(wc_fr + o + 1, 10);
            o = o + 2;
        } else {
            store8(wc_fr + o, load8(s + i));
            o = o + 1;
        }
        i = i + 1;
    }
    return o;
}

fn wc_connect(port: u64) -> u64 {
    let t0 = wc_now_ms();
    while 1 fuel 100000 {
        let fd = syscall6(41, 2, 1, 0, 0, 0, 0);
        if wc_bad(fd) {
            exit(2);
        }
        let i = 0;
        while i < 16 fuel 16 {
            wc_sa[i] = 0;
            i = i + 1;
        }
        wc_sa[0] = 2;
        wc_sa[2] = (port >> 8) & 255;
        wc_sa[3] = port & 255;
        wc_sa[4] = 127;
        wc_sa[7] = 1;
        if wc_bad(syscall6(42, fd, bufaddr(wc_sa), 16, 0, 0, 0)) == 0 {
            wc_fd = fd;
            return 0;
        }
        syscall6(3, fd, 0, 0, 0, 0, 0);
        if wc_now_ms() - t0 > 20000 {
            exit(2);
        }
        // 50 ms
        store64(bufaddr(wc_ts), 0);
        store64(bufaddr(wc_ts) + 8, 50000000);
        syscall6(35, bufaddr(wc_ts), 0, 0, 0, 0, 0);
    }
    return 0;
}

fn wc_ieq(p: u64, s: u64) -> u64 {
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

// Sends the upgrade request and reads the 101 head; frames after it stay
// in wc_in.
fn wc_upgrade() -> u64 {
    let o = wc_lit(0, bufaddr(wc_req1));
    o = wc_lit(o, bufaddr(wc_req2));
    let i = 0;
    while i < 24 fuel 24 {
        store8(wc_fr + o + i, wc_key[i]);
        i = i + 1;
    }
    o = o + 24;
    store8(wc_fr + o, 13);
    store8(wc_fr + o + 1, 10);
    store8(wc_fr + o + 2, 13);
    store8(wc_fr + o + 3, 10);
    wc_write(wc_fr, o + 4);
    let end = 0;
    while end == 0 fuel 65536 {
        let r = syscall6(0, wc_fd, wc_in + wc_inn, WC_CAP - wc_inn, 0, 0, 0);
        if wc_bad(r) || r == 0 {
            exit(2);
        }
        wc_inn = wc_inn + r;
        let j = 3;
        while j < wc_inn fuel WC_CAP {
            if load8(wc_in + j) == 10 && load8(wc_in + j - 1) == 13 && load8(wc_in + j - 2) == 10 && load8(wc_in + j - 3) == 13 {
                end = j + 1;
                break;
            }
            j = j + 1;
        }
    }
    // "HTTP/1.1 101" and the accept value
    if load8(wc_in + 9) != '1' || load8(wc_in + 10) != '0' || load8(wc_in + 11) != '1' {
        exit(2);
    }
    let an = rws_accept(bufaddr(wc_key), 24, bufaddr(wc_acc));
    let ok = 0;
    let p = 0;
    while p + 21 < end fuel 65536 {
        if load8(wc_in + p) == 10 && wc_ieq(wc_in + p + 1, bufaddr(wc_hacc)) == 1 {
            let q = p + 22;
            while load8(wc_in + q) == ' ' fuel 64 {
                q = q + 1;
            }
            if mem_eq(wc_in + q, bufaddr(wc_acc), an) == 1 {
                ok = 1;
            }
        }
        p = p + 1;
    }
    if ok == 0 {
        exit(2);
    }
    let k = 0;
    while k < wc_inn - end fuel WC_CAP {
        store8(wc_in + k, load8(wc_in + end + k));
        k = k + 1;
    }
    wc_inn = wc_inn - end;
    return 0;
}

// Prints the whole frames in wc_in.
fn wc_frames() -> u64 {
    while 1 fuel 1048576 {
        let t = wsf_parse(wc_in, wc_inn);
        if t == 0 {
            return 0;
        }
        wsf_unmask(wc_in, wc_inn);
        if wsf_op == 1 || wsf_op == 2 {
            put('M'); put(' ');
            let i = 0;
            while i < wsf_len fuel 268435456 {
                put(load8(wc_in + wsf_off + i));
                i = i + 1;
            }
            put(10);
            flush();
            wc_got = wc_got + 1;
        } else if wsf_op == 10 {
            put('P'); put(' ');
            let i2 = 0;
            while i2 < wsf_len fuel 125 {
                put(load8(wc_in + wsf_off + i2));
                i2 = i2 + 1;
            }
            put(10);
            flush();
        } else if wsf_op == 8 {
            put('C'); put(' ');
            if wsf_len >= 2 {
                put_num((load8(wc_in + wsf_off) << 8) | load8(wc_in + wsf_off + 1));
            }
            put(10);
            flush();
            exit(3);
        }
        let k = 0;
        while k < wc_inn - t fuel WC_CAP {
            store8(wc_in + k, load8(wc_in + t + k));
            k = k + 1;
        }
        wc_inn = wc_inn - t;
    }
    return 0;
}

fn wc_recv() -> u64 {
    let r = syscall6(0, wc_fd, wc_in + wc_inn, WC_CAP - wc_inn, 0, 0, 0);
    if wc_bad(r) || r == 0 {
        exit(3);
    }
    wc_inn = wc_inn + r;
    return wc_frames();
}

// Poll the socket (and stdin when withcmd) for up to ms; returns the
// revents of stdin.
fn wc_poll(withcmd: u64, ms: u64) -> u64 {
    store64(bufaddr(wc_pfd), wc_fd | (1 << 32));
    let n = 1;
    if withcmd == 1 && wc_eof == 0 {
        store64(bufaddr(wc_pfd) + 8, 0 | (1 << 32));
        n = 2;
    }
    let r = syscall6(7, bufaddr(wc_pfd), n, ms, 0, 0, 0);
    if wc_bad(r) || r == 0 {
        return 0;
    }
    if ((load64(bufaddr(wc_pfd)) >> 48) & 65535) != 0 {
        wc_recv();
    }
    if n == 2 {
        return (load64(bufaddr(wc_pfd) + 8) >> 48) & 65535;
    }
    return 0;
}

fn wc_send_text(p: u64, n: u64) -> u64 {
    let h = wsf_head(wc_fr, 1, n, (wc_mk[0] << 24) | (wc_mk[1] << 16) | (wc_mk[2] << 8) | wc_mk[3]);
    let i = 0;
    while i < n fuel WC_CAP {
        store8(wc_fr + h + i, load8(p + i) ^ wc_mk[i % 4]);
        i = i + 1;
    }
    return wc_write(wc_fr, h + n);
}

// A frame of opcode op (fin 0 or 1) with the n bytes at p, masked.
fn wc_send_frame(op: u64, fin: u64, p: u64, n: u64) -> u64 {
    let h = wsf_head(wc_fr, op, n, (wc_mk[0] << 24) | (wc_mk[1] << 16) | (wc_mk[2] << 8) | wc_mk[3]);
    if fin == 0 {
        store8(wc_fr, op);
    }
    let i = 0;
    while i < n fuel WC_CAP {
        store8(wc_fr + h + i, load8(p + i) ^ wc_mk[i % 4]);
        i = i + 1;
    }
    return wc_write(wc_fr, h + n);
}

var wc_ping: [u8; 4] = "tl";

// <text> in k fragments with a ping after the first.
fn wc_send_frags(k: u64, p: u64, n: u64) -> u64 {
    if k < 1 {
        k = 1;
    }
    let sz = (n + k - 1) / k;
    let o = 0;
    let f = 0;
    while o < n || f == 0 fuel 1048576 {
        let m = n - o;
        if m > sz {
            m = sz;
        }
        let op = 0;
        if f == 0 {
            op = 1;
        }
        let fin = 0;
        if o + m >= n {
            fin = 1;
        }
        wc_send_frame(op, fin, p + o, m);
        if f == 0 {
            wc_send_frame(9, 1, bufaddr(wc_ping), 2);
        }
        o = o + m;
        f = f + 1;
    }
    return 0;
}

fn wc_hexv(c: u64) -> u64 {
    if c >= 'a' {
        return c - 'a' + 10;
    }
    if c >= 'A' {
        return c - 'A' + 10;
    }
    return c - '0';
}

fn wc_dec(p: u64, e: u64) -> u64 {
    let v = 0;
    while p < e && load8(p) >= '0' && load8(p) <= '9' fuel 20 {
        v = v * 10 + load8(p) - '0';
        p = p + 1;
    }
    wc_dp = p;
    return v;
}
var wc_dp: u64;

// Runs the command line p..e.
fn wc_run(p: u64, e: u64) -> u64 {
    if p >= e {
        return 0;
    }
    let c = load8(p);
    if c == 'S' && p + 2 <= e {
        return wc_send_text(p + 2, e - p - 2);
    }
    if c == 'F' {
        let k = wc_dec(p + 2, e);
        return wc_send_frags(k, wc_dp + 1, e - wc_dp - 1);
    }
    if c == 'X' {
        let q = p + 2;
        let o = 0;
        while q + 1 < e fuel WC_CAP {
            store8(wc_fr + o, (wc_hexv(load8(q)) << 4) | wc_hexv(load8(q + 1)));
            o = o + 1;
            q = q + 2;
        }
        return wc_write(wc_fr, o);
    }
    if c == 'W' {
        let n = wc_dec(p + 2, e);
        let ms = wc_dec(wc_dp + 1, e);
        let t0 = wc_now_ms();
        while wc_got < n fuel 1000000000 {
            let el = wc_now_ms() - t0;
            if el >= ms {
                break;
            }
            wc_poll(0, ms - el);
        }
        return 0;
    }
    if c == 'Q' {
        let h = wsf_head(wc_fr, 8, 0, (wc_mk[0] << 24) | (wc_mk[1] << 16) | (wc_mk[2] << 8) | wc_mk[3]);
        syscall6(1, wc_fd, wc_fr, h, 0, 0, 0);
        flush();
        exit(0);
    }
    return 0;
}

fn main() -> u64 {
    argv(1, wc_arg, 0, 16);
    let port = 0;
    let i = 0;
    while i < 16 && wc_arg[i] >= '0' && wc_arg[i] <= '9' fuel 16 {
        port = port * 10 + wc_arg[i] - '0';
        i = i + 1;
    }
    wc_in = mmap(WC_CAP);
    wc_cmd = mmap(WC_CAP);
    wc_fr = mmap(WC_CAP + 16);
    wc_mk[0] = 0x37;
    wc_mk[1] = 0xfa;
    wc_mk[2] = 0x21;
    wc_mk[3] = 0x3d;
    wc_connect(port);
    wc_upgrade();
    wc_frames();
    while 1 fuel 1000000000 {
        // run every whole command line buffered
        let s = 0;
        let j = 0;
        while j < wc_cmdn fuel WC_CAP {
            if load8(wc_cmd + j) == 10 {
                wc_run(wc_cmd + s, wc_cmd + j);
                s = j + 1;
            }
            j = j + 1;
        }
        let k = 0;
        while k < wc_cmdn - s fuel WC_CAP {
            store8(wc_cmd + k, load8(wc_cmd + s + k));
            k = k + 1;
        }
        wc_cmdn = wc_cmdn - s;
        if wc_eof == 1 {
            wc_run(wc_cmd, wc_cmd + wc_cmdn);
            flush();
            exit(0);
        }
        let ev = wc_poll(1, 4294967295);
        if ev != 0 {
            let r = syscall6(0, 0, wc_cmd + wc_cmdn, WC_CAP - wc_cmdn, 0, 0, 0);
            if wc_bad(r) || r == 0 {
                wc_eof = 1;
            } else {
                wc_cmdn = wc_cmdn + r;
            }
        }
    }
    return 0;
}
@legacy;
