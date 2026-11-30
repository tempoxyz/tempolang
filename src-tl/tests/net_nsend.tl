// net/peers.tl's sender (TL_NSEND, np_nq_start): one process clones the
// sender and three members dial it over loopback (their side written here
// step by step, each decrypting its own records with its own state). Each
// member checks every message it gets: its sequence number, channel,
// epoch (muxed channels) and bytes, and that its sequence numbers only go
// up (the sender keeps each member's order).
//   handover the members connect and get 3,000 messages sent inline (no
//            sender yet), then np_nq_start hands their connections over
//            mid-stream (TAKE with each state's current counter);
//   frame    nq_build frames a message exactly as np_build does (the wire's
//            plaintext is the same), on every channel and epoch size;
//   order    20,000 messages interleaved over channels 0, 1, 2, 3, 5 and 6,
//            broadcast, to one member and to all but one, 2-300,000 bytes
//            (the ring wraps): every member gets every message meant for
//            it, in order;
//   ring     the sender stopped (SIGSTOP) while 300 frames of 256 KiB go
//            out: the full ring refuses some (counted, a drop per member)
//            and every frame it took arrives, in order, once the sender
//            runs again;
//   reader   a member that stops reading: the sender drops what its
//            outbound buffer cannot take (counted), the others get all, it
//            stays connected, and what it gets later is still in order;
//   cut      a member closes its socket mid-stream: it is dropped, the
//            others get every message, in order;
//   redial   it dials again with a fresh handshake: the new connection's
//            state reaches the sender (TAKE) and it gets every message
//            from then on, decrypted from counter 0.
// A 240 s alarm (the parent's wait) turns a blocked loop into a failure.

var tq_ns: [u8; 8] = "tl-nsend";
var tq_buf: [u8; 512];
var tq_port: u64;
const TQ_MAX = 1000000;
@capacity(TQ_MAX, drop) var tq_fail: u64;
const TQ_MSGN = 1048576;
const TQ_RB = 16842752;
const TQ_K = 4;

// per member k (1..3): its connection state, socket, record buffer and
// bytes in it, and its checks
var tq_c: [u64; TQ_K];
var tq_fd: [u64; TQ_K];
var tq_rb: [u64; TQ_K];
var tq_rn: [u64; TQ_K];
var tq_last: [u64; TQ_K];     // the last sequence number + 1 (0: none yet)
var tq_got: [u64; TQ_K];      // messages that checked out
var tq_bad: [u64; TQ_K];      // records or messages that did not
var tq_pt: u64;               // plaintext buffer

@trusted("test driver: loopback members and raw buffers")
fn tq_key(dst: u64, seed: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(dst + i, (seed * 41 + i * 3 + 1) & 255);
        i = i + 1;
    }
    return 0;
}

@span(s, 8) fn tq_word(s: u64) -> u64 {
    let i = 0;
    while i < 8 && load8(s + i) != 0 fuel 8 {
        put(load8(s + i));
        i = i + 1;
    }
    return 0;
}

var tq_m_ok: [u8; 8] = " ok";
var tq_m_fail: [u8; 8] = " FAIL";

@span(name, 8) fn tq_report(name: u64, ok: u64) -> u64 {
    tq_word(name);
    if ok == 1 {
        tq_word(bufaddr(tq_m_ok));
    } else {
        tq_word(bufaddr(tq_m_fail));
        if tq_fail < TQ_MAX {
            tq_fail = tq_fail + 1;
        }
    }
    put(10);
    flush();
    return 0;
}

// A diagnostic line on stderr: a label and values.
var tq_dbuf: [u8; 256];
var tq_dn: u64;
@trusted("test driver: loopback members and raw buffers")
fn tq_dput(c: u64) -> u64 {
    if tq_dn < 256 {
        tq_dbuf[tq_dn] = c & 255;
        tq_dn = tq_dn + 1;
    }
    return 0;
}
@trusted("test driver: loopback members and raw buffers")
fn tq_dnum(v: u64) -> u64 {
    let d = 1;
    while d <= v / 10 && d < 1000000000000000000 fuel 20 {
        d = d * 10;
    }
    while d > 0 fuel 20 {
        tq_dput(48 + (v / d) % 10);
        d = d / 10;
    }
    tq_dput(32);
    return 0;
}
@trusted("test driver: loopback members and raw buffers")
fn tq_dend() -> u64 {
    tq_dput(10);
    syscall6(1, 2, bufaddr(tq_dbuf), tq_dn, 0, 0, 0);
    tq_dn = 0;
    return 0;
}

// The test message for sequence number s on channel ch: n bytes (n >= 9):
// s, ch, then (s * 13 + i) & 255.
@trusted("test driver: loopback members and raw buffers")
fn tq_fill(m: u64, s: u64, ch: u64, n: u64) -> u64 {
    store64(m, s);
    store8(m + 8, ch);
    let i = 9;
    while i < n && i < TQ_MSGN fuel 1048576 {
        store8(m + i, (s * 13 + i) & 255);
        i = i + 1;
    }
    return 0;
}

// Member k's message at m (n bytes, channel ch, epoch ep): 1 when it is a
// test message whose sequence number is past the last one.
@trusted("test driver: loopback members and raw buffers")
fn tq_check(k: u64, m: u64, n: u64, ch: u64, ep: u64) -> u64 {
    if n < 9 || n > TQ_MSGN {
        return 0;
    }
    let s = load64(m);
    if load8(m + 8) != ch {
        return 0;
    }
    if (ch <= 2 || ch == 5) && ep != s * 977 {
        return 0;
    }
    if s + 1 <= tq_last[k] {
        return 0;
    }
    let i = 9;
    while i < n fuel 1048576 {
        if load8(m + i) != ((s * 13 + i) & 255) {
            return 0;
        }
        i = i + 1;
    }
    tq_last[k] = s + 1;
    return 1;
}

// Member k reads what its socket has: each whole record opened with its
// state and its message checked. 1 when its socket closed or failed.
@trusted("test driver: loopback members and raw buffers")
fn tq_drain(k: u64) -> u64 {
    if k >= TQ_K || tq_fd[k] == U64_ALL {
        return 0;
    }
    let b = tq_rb[k];
    let it = 0;
    while it < 100000 fuel 100000 {
        it = it + 1;
        let rn = tq_rn[k];
        let want = 5;
        let fl = NS_FAIL;
        if rn >= 5 {
            fl = ns_v0_len(b, rn);
            if fl == NS_FAIL || fl > TQ_RB - 5 {
                tq_bad[k] = tq_bad[k] + 1;
                return 1;
            }
            want = ns_vlen + fl;
        }
        if rn < want {
            let r = np_rd(tq_fd[k], b + rn, want - rn);
            if r == U64_ALL {
                return 1;
            }
            if r == 0 {
                return 0;
            }
            tq_rn[k] = rn + r;
            continue;
        }
        tq_rn[k] = 0;
        let n = ns_open1(tq_c[k], b + ns_vlen, fl, tq_pt);
        if n == NS_FAIL || pp_decode(tq_pt, n, NP_CAP) == 0 {
            tq_bad[k] = tq_bad[k] + 1;
            return 1;
        }
        if pp_kind == 1 {
            continue;
        }
        let ch = pp_ch;
        let m = tq_pt + pp_off;
        let ln = pp_len;
        let ep = 0;
        if ch <= 2 || ch == 5 {
            if pp_mux(m, ln) == 0 {
                tq_bad[k] = tq_bad[k] + 1;
                continue;
            }
            ep = pp_sub;
            m = m + pp_off;
            ln = pp_len;
        }
        if tq_check(k, m, ln, ch, ep) == 1 {
            tq_got[k] = tq_got[k] + 1;
        } else {
            tq_bad[k] = tq_bad[k] + 1;
        }
    }
    return 0;
}

// Every member in mask (bit k) drains; np_poll runs between.
fn tq_drains(mask: u64) -> u64 {
    let k = 1;
    while k < TQ_K fuel TQ_K {
        if ((mask >> k) & 1) == 1 {
            tq_drain(k);
        }
        k = k + 1;
    }
    np_poll(0);
    return 0;
}

// Drains the members in mask until each has want[k] more messages than at
// start (base) or ms pass.
@trusted("test driver: loopback members and raw buffers")
fn tq_settle(mask: u64, w1: u64, w2: u64, w3: u64, ms: u64) -> u64 {
    let t0 = sk_now_ms();
    let it = 0;
    while it < 10000000 fuel 10000000 {
        it = it + 1;
        tq_drains(mask);
        let ok = 1;
        if ((mask >> 1) & 1) == 1 && tq_got[1] < w1 {
            ok = 0;
        }
        if ((mask >> 2) & 1) == 1 && tq_got[2] < w2 {
            ok = 0;
        }
        if ((mask >> 3) & 1) == 1 && tq_got[3] < w3 {
            ok = 0;
        }
        if ok == 1 {
            return 1;
        }
        if sk_now_ms() > t0 + ms {
            return 0;
        }
        sk_sleep_ms(0);
    }
    return 0;
}

// Member k dials the listener as the member whose secret is sk; 1 when
// the listener took it.
@trusted("test driver: loopback members and raw buffers")
fn tq_dial(k: u64, sk: u64, lpk: u64) -> u64 {
    let c = tq_c[k];
    let n0 = np_accepts;
    let fd = sk_connect(2130706433, tq_port);
    if fd == U64_ALL {
        return 0;
    }
    tq_fd[k] = fd;
    tq_rn[k] = 0;
    tq_last[k] = 0;
    nc_init(c, 0, 0, sk);
    let b = bufaddr(tq_buf);
    let n = ns_frame_s(b, 512, c + NS_PK, 32);
    sk_write_all(fd, b, n);
    ns_dial_start(c, bufaddr(tq_ns), 8, lpk, b + 256);
    n = ns_frame_s(b, 512, b + 256, NS_SYN);
    sk_write_all(fd, b, n);
    let t = 0;
    while sk_wait(fd, 0) == 0 && t < 400 fuel 400 {
        np_poll(5);
        t = t + 1;
    }
    if sk_read_exact(fd, b, NS_SYNACK + 2, 1000) != 0 {
        return 0;
    }
    if ns_unframe(b, NS_SYNACK + 2, NS_SYNACK) != 2 {
        return 0;
    }
    if ns_dial_end(c, b + 2, b + 256) != NsErr.None {
        return 0;
    }
    n = ns_frame_s(b, 512, b + 256, NS_ACK);
    sk_write_all(fd, b, n);
    t = 0;
    while np_accepts == n0 && t < 400 fuel 400 {
        np_poll(5);
        t = t + 1;
    }
    return np_accepts > n0;
}

var tq_m_handover: [u8; 8] = "handover";
var tq_m_frame: [u8; 8] = "frame";
var tq_m_order: [u8; 8] = "order";
var tq_m_ring: [u8; 8] = "ring";
var tq_m_reader: [u8; 8] = "reader";
var tq_m_cut: [u8; 8] = "cut";
var tq_m_redial: [u8; 8] = "redial";

var tq_lport: u64;
fn tq_listen() -> u64 {
    let base = syscall6(39, 0, 0, 0, 0, 0, 0) % 22000;
    let k = 0;
    while k < 512 fuel 512 {
        let port = 10000 + (base + k * 43) % 22000;
        let fd = sk_listen(2130706433, port);
        if fd != U64_ALL {
            tq_lport = port;
            return fd;
        }
        k = k + 1;
    }
    return U64_ALL;
}

var tq_st: [u8; 8];
var tq_ts: [u8; 16];
fn main() -> u64 {
    flush();
    let pid = syscall6(SYS_FORK, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        return tq_main();
    }
    store64(bufaddr(tq_ts), 0);
    store64(bufaddr(tq_ts) + 8, 100000000);
    let t = 0;
    while t < 2400 fuel 2400 {
        if syscall6(SYS_WAIT4, pid, bufaddr(tq_st), 1, 0, 0, 0) == pid {
            if tq_st[0] != 0 {
                return 1;
            }
            return tq_st[1];
        }
        syscall6(35, bufaddr(tq_ts), 0, 0, 0, 0, 0);
        t = t + 1;
    }
    syscall6(62, pid, 9, 0, 0, 0, 0);
    return 1;
}

// The channels the order check cycles through.
fn tq_ch(s: u64) -> u64 {
    let j = s % 6;
    if j == 4 {
        return 5;
    }
    if j == 5 {
        return 6;
    }
    return j;
}

// The order check's message size for sequence number s.
fn tq_size(s: u64) -> u64 {
    if s % 64 == 63 {
        return 200000 + (s * 7919) % 100000;
    }
    return 9 + (s * 7919) % 2000;
}

// One message s (channel tq_ch(s)) by the pattern: broadcast, to one
// member, or to all but one; the members (bits) it went to. The send's
// counts in tq_sent[k].
var tq_sent: [u64; TQ_K];
@trusted("test driver: loopback members and raw buffers")
fn tq_one(m: u64, s: u64, n: u64, only: u64) -> u64 {
    let ch = tq_ch(s);
    tq_fill(m, s, ch, n);
    let ep = s * 977;
    let mode = (s / 7) % 3;
    let mask = 0;
    if only != 0 {
        if np_send(only, ch, ep, m, n) == 1 {
            mask = 1 << only;
        }
    } else if mode == 0 {
        if np_bcast(ch, ep, m, n) > 0 {
            mask = 14;
        }
    } else if mode == 1 {
        let k = 1 + s % 3;
        if np_send(k, ch, ep, m, n) == 1 {
            mask = 1 << k;
        }
    } else {
        let k = 1 + (s / 3) % 3;
        if np_bcast_skip(ch, ep, m, n, 1 << k) > 0 {
            mask = 14 ^ (1 << k);
        }
    }
    let k = 1;
    while k < TQ_K fuel TQ_K {
        if ((mask >> k) & 1) == 1 && np_fd[k] != U64_ALL {
            tq_sent[k] = tq_sent[k] + 1;
        }
        k = k + 1;
    }
    return mask;
}

@trusted("test driver: loopback members and raw buffers")
fn tq_main() -> u64 {
    let sks = rt_alloc(4 * 32);
    let keys = rt_alloc(32 * NP_MAX);
    let i = 0;
    while i < 4 fuel 4 {
        tq_key(sks + 32 * i, 20 + i);
        ed25519_pubkey(sks + 32 * i, keys + 32 * i);
        i = i + 1;
    }
    let k = 1;
    while k < TQ_K fuel TQ_K {
        tq_c[k] = rt_alloc(NS_BYTES);
        tq_rb[k] = rt_alloc(TQ_RB);
        tq_fd[k] = U64_ALL;
        k = k + 1;
    }
    tq_pt = rt_alloc(TQ_RB);
    let m = rt_alloc(TQ_MSGN);
    npv_init(sks, bufaddr(tq_ns), 8, keys, 4, 0);
    np_lfd = tq_listen();
    if np_lfd == U64_ALL {
        return 1;
    }
    tq_port = tq_lport;
    k = 1;
    let dok = 1;
    while k < TQ_K fuel TQ_K {
        if tq_dial(k, sks + 32 * k, keys) != 1 {
            dok = 0;
        }
        k = k + 1;
    }
    if dok == 0 || np_connected() != 3 {
        return 1;
    }

    // handover: inline sends, then the sender takes the connections over
    let s = 0;
    let us0 = 0;
    while s < 3000 fuel 3000 {
        let n = tq_size(s);
        tq_fill(m, s, tq_ch(s), n);
        let t0 = sk_now_us();
        tq_one(m, s, n, 0);
        us0 = us0 + sk_now_us() - t0;
        tq_drains(14);
        s = s + 1;
    }
    if np_nq_start() != 1 {
        return 1;
    }
    let ok = tq_settle(14, tq_sent[1], tq_sent[2], tq_sent[3], 60000);
    let hok = ok == 1 && np_nq == 1 && tq_got[1] == tq_sent[1] && tq_got[2] == tq_sent[2] && tq_got[3] == tq_sent[3];

    // frame: nq_build's entry bytes against np_build's frame
    let fok = 1;
    let chs = 0;
    while chs < 8 fuel 8 {
        let ep = 0;
        if chs % 2 == 1 {
            ep = 18446744073709551615 - chs;
        }
        let n = 9 + chs * 300;
        tq_fill(m, chs, chs, n);
        let mn = np_build(chs, ep, m, n);
        let o = np_qhead % NQ_RING;
        if o > NQ_RING - 4096 || mn == 0 || nq_build(1, chs, ep, m, n) != 1 {
            fok = 0;
        } else {
            let e = np_qsh() + NQ_HDR + o;
            if load64(e + 8) != mn || mem_eq(e + NQ_EH, np_txbuf(), mn) != 1 {
                fok = 0;
            }
        }
        chs = chs + 1;
    }
    tq_report(bufaddr(tq_m_frame), fok);

    // order (the first 3,000 after the hand-over also finish its check)
    let us1 = 0;
    let k0 = np_nq_stat(12);
    while s < 23000 fuel 20000 {
        let n = tq_size(s);
        tq_fill(m, s, tq_ch(s), n);
        let t0 = sk_now_us();
        tq_one(m, s, n, 0);
        if s < 6000 {
            us1 = us1 + sk_now_us() - t0;
        }
        tq_drains(14);
        s = s + 1;
    }
    let k1 = np_nq_stat(12) - k0;
    ok = tq_settle(14, tq_sent[1], tq_sent[2], tq_sent[3], 60000);
    tq_report(bufaddr(tq_m_handover), hok && ok == 1 && tq_bad[1] == 0 && tq_bad[2] == 0 && tq_bad[3] == 0);
    tq_report(bufaddr(tq_m_order), ok == 1 && tq_bad[1] == 0 && tq_bad[2] == 0 && tq_bad[3] == 0 && tq_got[1] == tq_sent[1] && tq_got[2] == tq_sent[2] && tq_got[3] == tq_sent[3] && np_nq_stat(4) == 0 && np_nq_stat(10) == 0);
    // the send calls' own time (indicative), 3,000 each: inline, then
    // with the sender (and its wake-ups sent)
    tq_dnum(us0);
    tq_dnum(us1);
    tq_dnum(k1);
    tq_dnum(tq_sent[1]);
    tq_dnum(tq_sent[2]);
    tq_dnum(tq_sent[3]);
    tq_dnum(np_nq_stat(7));
    tq_dnum(np_nq_stat(8));
    tq_dnum(np_nq_stat(9));
    tq_dend();

    // ring: the sender stopped, the ring fills
    syscall6(62, np_qpid, 19, 0, 0, 0, 0);
    let f0 = np_nq_stat(10);
    let took = 0;
    while s < 23300 fuel 300 {
        tq_fill(m, s, 6, 262144);
        if np_bcast(6, 0, m, 262144) == 3 {
            took = took + 1;
            tq_sent[1] = tq_sent[1] + 1;
            tq_sent[2] = tq_sent[2] + 1;
            tq_sent[3] = tq_sent[3] + 1;
        }
        s = s + 1;
    }
    let refused = np_nq_stat(10) - f0;
    syscall6(62, np_qpid, 18, 0, 0, 0, 0);
    ok = tq_settle(14, tq_sent[1], tq_sent[2], tq_sent[3], 60000);
    tq_report(bufaddr(tq_m_ring), ok == 1 && took > 100 && refused > 0 && refused + took == 300 && tq_bad[1] == 0 && tq_bad[2] == 0 && tq_bad[3] == 0 && np_nq_stat(11) >= 3 * refused);
    tq_dnum(took);
    tq_dnum(refused);
    tq_dend();

    // reader: member 3 stops reading
    let d0 = np_nq_stat(4);
    let s3 = tq_got[3];
    ok = 1;
    while s < 23400 fuel 100 {
        tq_one(m, s, 1048000, 0);
        if tq_settle(6, tq_sent[1], tq_sent[2], 0, 10000) == 0 {
            ok = 0;
        }
        s = s + 1;
    }
    let qd = np_nq_stat(4) - d0;
    let conn3 = np_fd[3] != U64_ALL;
    // what member 3 reads now is still in order (tq_check: only up)
    tq_settle(8, 0, 0, U64_ALL, 2000);
    tq_report(bufaddr(tq_m_reader), ok == 1 && qd > 0 && conn3 && tq_bad[3] == 0 && tq_got[3] > s3 && tq_got[1] == tq_sent[1] && tq_got[2] == tq_sent[2]);
    tq_dnum(qd);
    tq_dnum(tq_got[3] - s3);
    tq_dend();
    tq_sent[3] = tq_got[3];

    // cut: member 2 closes its socket mid-stream
    let g1 = tq_got[1];
    let g3 = tq_got[3];
    let w1 = 0;
    let w3 = 0;
    while s < 25400 fuel 2000 {
        if s == 24000 {
            sys_close(tq_fd[2]);
            tq_fd[2] = U64_ALL;
        }
        let mk = tq_one(m, s, tq_size(s), 0);
        if ((mk >> 1) & 1) == 1 {
            w1 = w1 + 1;
        }
        if ((mk >> 3) & 1) == 1 {
            w3 = w3 + 1;
        }
        tq_drains(10);
        s = s + 1;
    }
    ok = tq_settle(10, g1 + w1, 0, g3 + w3, 60000);
    let t = 0;
    while np_fd[2] != U64_ALL && t < 1000 fuel 1000 {
        np_poll(5);
        t = t + 1;
    }
    tq_report(bufaddr(tq_m_cut), ok == 1 && np_fd[2] == U64_ALL && tq_bad[1] == 0 && tq_bad[3] == 0 && tq_got[1] == g1 + w1 && tq_got[3] == g3 + w3);

    // redial: member 2 again, a fresh handshake
    ok = tq_dial(2, sks + 64, keys);
    let g2 = tq_got[2];
    g1 = tq_got[1];
    g3 = tq_got[3];
    let w2 = 0;
    w1 = 0;
    w3 = 0;
    while s < 27400 fuel 2000 {
        let mk = tq_one(m, s, tq_size(s), 0);
        if ((mk >> 1) & 1) == 1 {
            w1 = w1 + 1;
        }
        if ((mk >> 2) & 1) == 1 {
            w2 = w2 + 1;
        }
        if ((mk >> 3) & 1) == 1 {
            w3 = w3 + 1;
        }
        tq_drains(14);
        s = s + 1;
    }
    let ok2 = tq_settle(14, g1 + w1, g2 + w2, g3 + w3, 60000);
    tq_report(bufaddr(tq_m_redial), ok == 1 && ok2 == 1 && np_connected() == 3 && w2 > 1000 && tq_got[2] == g2 + w2 && tq_bad[2] == 0 && tq_got[1] == g1 + w1 && tq_got[3] == g3 + w3);
    tq_dnum(np_nq_stat(4));
    tq_dnum(np_nq_stat(6));
    tq_dnum(np_nq_stat(7));
    tq_dnum(np_nq_stat(8));
    tq_dnum(np_nq_stat(9));
    tq_dend();
    return tq_fail != 0;
}
