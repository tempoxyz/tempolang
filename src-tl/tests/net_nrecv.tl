// net/peers.tl's receivers (TL_NRECV, np_nr_start): one process runs the
// senders and the receivers and three members dial it over loopback
// (their side written here: each seals its own records with its own
// state). Every message np_poll returns is checked: the member it came
// from, its channel, epoch (muxed channels) and bytes, and that each
// member's sequence numbers only go up. It runs twice, each in a process
// of its own: with one receiver, then with two (member 2 on receiver 0,
// members 1 and 3 on receiver 1); each run prints "receivers N" first.
//   order   the members send 6,000 messages over channels 0, 1, 2, 3, 5
//           and 6, 9 bytes to 300,000 (the rings wrap): every one arrives
//           once, in order, from its member;
//   full    np_poll stops while member 1 (a forked writer with its state)
//           sends 64 MiB in 256 KiB messages: its receiver's ring fills
//           (the receivers count the records that waited) and TCP holds
//           the rest; once np_poll runs again every message arrives, in
//           order;
//   cut     member 1 closes its socket: its receiver gives it up and
//           np_poll drops it;
//   drop    member 2 dials again while its connection is up: np_take drops
//           the old one (its receiver acks before the socket closes, the
//           member reads EOF) and the new one's messages arrive;
//   redial  members 1 and 2 send over new connections: every message
//           arrives;
//   gone    a receiver is killed: np_poll's ping round finds it, stops the
//           receivers and drops every member; they dial again and this
//           process reads them itself: every message arrives.
// A 240 s alarm (the parent's wait) turns a blocked loop into a failure.

var tr_ns: [u8; 8] = "tl-nrecv";
var tr_buf: [u8; 512];
var tr_port: u64;
const TR_MAX = 1000000;
@capacity(TR_MAX, drop) var tr_fail: u64;
const TR_MSGN = 1048576;
const TR_OB = 1114112;
const TR_K = 4;

var tr_c: [u64; TR_K];
var tr_fd: [u64; TR_K];
var tr_seq: [u64; TR_K];      // member k's next sequence number
var tr_sent: [u64; TR_K];     // messages member k sent
var tr_last: [u64; TR_K];     // np_poll's side: the last sequence number + 1 from k
var tr_got: [u64; TR_K];      // messages that checked out
var tr_bad: u64;              // messages that did not
var tr_m: u64;                // a message
var tr_ob: u64;               // a sealed record
var tr_sks: u64;
var tr_keys: u64;

@trusted("test driver: loopback members and raw buffers")
fn tr_key(dst: u64, seed: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(dst + i, (seed * 41 + i * 3 + 1) & 255);
        i = i + 1;
    }
    return 0;
}

@span(s, 8) fn tr_word(s: u64) -> u64 {
    let i = 0;
    while i < 8 && load8(s + i) != 0 fuel 8 {
        put(load8(s + i));
        i = i + 1;
    }
    return 0;
}

var tr_m_ok: [u8; 8] = " ok";
var tr_m_fail: [u8; 8] = " FAIL";

@span(name, 8) fn tr_report(name: u64, ok: u64) -> u64 {
    tr_word(name);
    if ok == 1 {
        tr_word(bufaddr(tr_m_ok));
    } else {
        tr_word(bufaddr(tr_m_fail));
        if tr_fail < TR_MAX {
            tr_fail = tr_fail + 1;
        }
    }
    put(10);
    flush();
    return 0;
}

// The test message for sequence number s on channel ch: n bytes (n >= 9):
// s, ch, then (s * 13 + i) & 255.
@trusted("test driver: loopback members and raw buffers")
fn tr_fill(m: u64, s: u64, ch: u64, n: u64) -> u64 {
    store64(m, s);
    store8(m + 8, ch);
    let i = 9;
    while i < n && i < TR_MSGN fuel 1048576 {
        store8(m + i, (s * 13 + i) & 255);
        i = i + 1;
    }
    return 0;
}

// The channels the messages cycle through.
@trusted("test driver: loopback members and raw buffers")
fn tr_ch(s: u64) -> u64 {
    let j = s % 6;
    if j == 4 {
        return 5;
    }
    if j == 5 {
        return 6;
    }
    return j;
}

// The message size for sequence number s.
@trusted("test driver: loopback members and raw buffers")
fn tr_size(s: u64) -> u64 {
    if s % 64 == 63 {
        return 200000 + (s * 7919) % 100000;
    }
    return 9 + (s * 7919) % 2000;
}

// The message np_poll returned (np_from, np_ch, np_epoch, np_msg, np_len)
// checked: from a member, a test message past that member's last one.
@trusted("test driver: loopback members and raw buffers")
fn tr_check() -> u64 {
    let k = np_from;
    let n = np_len;
    let m = np_msg;
    let ch = np_ch;
    if k == 0 || k >= TR_K || n < 9 || n > TR_MSGN {
        return 0;
    }
    let s = load64(m);
    if load8(m + 8) != ch || tr_ch(s) != ch {
        return 0;
    }
    if (ch <= 2 || ch == 5) && np_epoch != s * 977 {
        return 0;
    }
    if s + 1 <= tr_last[k] {
        return 0;
    }
    let i = 9;
    while i < n fuel 1048576 {
        if load8(m + i) != ((s * 13 + i) & 255) {
            return 0;
        }
        i = i + 1;
    }
    tr_last[k] = s + 1;
    return 1;
}

// np_poll until it has no message (at most 100,000), each one checked.
@trusted("test driver: loopback members and raw buffers")
fn tr_drain() -> u64 {
    let it = 0;
    while it < 100000 fuel 100000 {
        if np_poll(0) != 1 {
            return 0;
        }
        if tr_check() == 1 {
            tr_got[np_from] = tr_got[np_from] + 1;
        } else {
            tr_bad = tr_bad + 1;
        }
        it = it + 1;
    }
    return 0;
}

// Drains until every member has every message it sent, or ms pass: 1 when
// they all did.
@trusted("test driver: loopback members and raw buffers")
fn tr_settle(ms: u64) -> u64 {
    let t0 = sk_now_ms();
    let it = 0;
    while it < 10000000 fuel 10000000 {
        it = it + 1;
        tr_drain();
        if tr_got[1] == tr_sent[1] && tr_got[2] == tr_sent[2] && tr_got[3] == tr_sent[3] {
            return 1;
        }
        if sk_now_ms() > t0 + ms {
            return 0;
        }
        if np_poll(1) == 1 {
            if tr_check() == 1 {
                tr_got[np_from] = tr_got[np_from] + 1;
            } else {
                tr_bad = tr_bad + 1;
            }
        }
    }
    return 0;
}

// Member k sends its next message of n bytes (blocking write).
@trusted("test driver: loopback members and raw buffers")
fn tr_send(k: u64, n: u64) -> u64 {
    if k == 0 || k >= TR_K || tr_fd[k] == U64_ALL {
        return 0;
    }
    let s = tr_seq[k];
    let ch = tr_ch(s);
    tr_fill(tr_m, s, ch, n);
    let mn = np_build(ch, s * 977, tr_m, n);
    if mn == 0 {
        return 0;
    }
    let ln = ns_seal(tr_c[k], np_txbuf(), mn, tr_ob);
    if sk_write_all(tr_fd[k], tr_ob, ln) != 0 {
        return 0;
    }
    tr_seq[k] = s + 1;
    tr_sent[k] = tr_sent[k] + 1;
    return 1;
}

// Member k dials the listener as the member whose secret is sk; 1 when
// the listener took it.
@trusted("test driver: loopback members and raw buffers")
fn tr_dial(k: u64) -> u64 {
    let c = tr_c[k];
    let n0 = np_accepts;
    let fd = sk_connect(2130706433, tr_port);
    if fd == U64_ALL {
        return 0;
    }
    tr_fd[k] = fd;
    nc_init(c, 0, 0, tr_sks + 32 * k);
    let b = bufaddr(tr_buf);
    let n = ns_frame_s(b, 512, c + NS_PK, 32);
    sk_write_all(fd, b, n);
    ns_dial_start(c, bufaddr(tr_ns), 8, tr_keys, b + 256);
    n = ns_frame_s(b, 512, b + 256, NS_SYN);
    sk_write_all(fd, b, n);
    let t = 0;
    while sk_wait(fd, 0) == 0 && t < 400 fuel 400 {
        tr_drain();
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
        tr_drain();
        np_poll(5);
        t = t + 1;
    }
    return np_accepts > n0;
}

// Member k's socket closed here.
@trusted("test driver: loopback members and raw buffers")
fn tr_close(k: u64) -> u64 {
    if k < TR_K && tr_fd[k] != U64_ALL {
        sys_close(tr_fd[k]);
        tr_fd[k] = U64_ALL;
    }
    return 0;
}

// Polls (checking what arrives) until member i is no longer connected
// here, or ms pass: 1 when it was dropped.
@trusted("test driver: loopback members and raw buffers")
fn tr_until_drop(i: u64, ms: u64) -> u64 {
    let t0 = sk_now_ms();
    let it = 0;
    while it < 1000000 && i < NP_MAX fuel 1000000 {
        it = it + 1;
        tr_drain();
        if np_fd[i] == U64_ALL {
            return 1;
        }
        if sk_now_ms() > t0 + ms {
            return 0;
        }
        np_poll(1);
    }
    return 0;
}

// Reads fd until EOF (pings may come first) or ms pass: 1 at EOF.
@trusted("test driver: loopback members and raw buffers")
fn tr_eof(fd: u64, ms: u64) -> u64 {
    let t0 = sk_now_ms();
    let it = 0;
    while it < 1000000 fuel 1000000 {
        it = it + 1;
        if sk_wait(fd, 10) != 0 {
            let r = syscall6(0, fd, tr_ob, 65536, 0, 0, 0);
            if r == 0 || sk_bad(r) {
                return 1;
            }
        }
        tr_drain();
        if sk_now_ms() > t0 + ms {
            return 0;
        }
    }
    return 0;
}

var tr_m_rcv: [u8; 16] = "receivers";
var tr_m_order: [u8; 8] = "order";
var tr_m_full: [u8; 8] = "full";
var tr_m_cut: [u8; 8] = "cut";
var tr_m_drop: [u8; 8] = "drop";
var tr_m_redial: [u8; 8] = "redial";
var tr_m_gone: [u8; 8] = "gone";

var tr_lport: u64;
fn tr_listen() -> u64 {
    let base = syscall6(39, 0, 0, 0, 0, 0, 0) % 22000;
    let k = 0;
    while k < 512 fuel 512 {
        let port = 10000 + (base + k * 43) % 22000;
        let fd = sk_listen(2130706433, port);
        if fd != U64_ALL {
            tr_lport = port;
            return fd;
        }
        k = k + 1;
    }
    return U64_ALL;
}

var tr_st: [u8; 8];
var tr_ts: [u8; 16];
fn main() -> u64 {
    if tr_run(1) != 0 {
        return 1;
    }
    return tr_run(2);
}

// tr_main(nr) in a process of its own, 240 s at most: its status.
fn tr_run(nr: u64) -> u64 {
    flush();
    let pid = syscall6(SYS_FORK, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        exit(tr_main(nr));
    }
    store64(bufaddr(tr_ts), 0);
    store64(bufaddr(tr_ts) + 8, 100000000);
    let t = 0;
    while t < 2400 fuel 2400 {
        if syscall6(SYS_WAIT4, pid, bufaddr(tr_st), 1, 0, 0, 0) == pid {
            if tr_st[0] != 0 {
                return 1;
            }
            return tr_st[1];
        }
        syscall6(35, bufaddr(tr_ts), 0, 0, 0, 0, 0);
        t = t + 1;
    }
    syscall6(62, pid, 9, 0, 0, 0, 0);
    return 1;
}

// Every member sends c messages of the order sizes, round robin, np_poll
// draining between.
@trusted("test driver: loopback members and raw buffers")
fn tr_burst(c: u64) -> u64 {
    let s = 0;
    while s < c fuel 1000000 {
        let k = 1 + s % 3;
        tr_send(k, tr_size(tr_seq[k]));
        tr_drain();
        s = s + 1;
    }
    return 0;
}

// The forked writer of the full check: member 1 sends n messages of
// 256 KiB; its exit status.
@trusted("test driver: loopback members and raw buffers")
fn tr_writer(n: u64) -> u64 {
    let j = 0;
    while j < n fuel 1000 {
        if tr_send(1, 262144) != 1 {
            return 3;
        }
        j = j + 1;
    }
    return 0;
}

@trusted("test driver: loopback members and raw buffers")
fn tr_main(nr: u64) -> u64 {
    tr_word(bufaddr(tr_m_rcv));
    put(32);
    put(48 + nr);
    put(10);
    flush();
    tr_sks = rt_alloc(4 * 32);
    tr_keys = rt_alloc(32 * NP_MAX);
    let i = 0;
    while i < 4 fuel 4 {
        tr_key(tr_sks + 32 * i, 20 + i);
        ed25519_pubkey(tr_sks + 32 * i, tr_keys + 32 * i);
        i = i + 1;
    }
    let k = 1;
    while k < TR_K fuel TR_K {
        tr_c[k] = rt_alloc(NS_BYTES);
        tr_fd[k] = U64_ALL;
        k = k + 1;
    }
    tr_m = rt_alloc(TR_MSGN);
    tr_ob = rt_alloc(TR_OB);
    npv_init(tr_sks, bufaddr(tr_ns), 8, tr_keys, 4, 0);
    if np_static(NP_OCAP) != 1 {
        return 1;
    }
    np_lfd = tr_listen();
    if np_lfd == U64_ALL {
        return 1;
    }
    tr_port = tr_lport;
    k = 1;
    let dok = 1;
    while k < TR_K fuel TR_K {
        if tr_dial(k) != 1 {
            dok = 0;
        }
        k = k + 1;
    }
    if dok == 0 || np_connected() != 3 || np_nq_start(1) != 1 || np_nr_start(nr) != nr || np_nr_stat(12) != nr || np_nr != 1 {
        return 1;
    }

    // order: 6,000 messages, every one from its member, in order
    tr_burst(6000);
    let ok = tr_settle(60000);
    tr_report(bufaddr(tr_m_order), ok == 1 && tr_bad == 0 && tr_sent[1] == 2000 && np_nr == 1);

    // full: np_poll stops while a writer sends 64 MiB as member 1
    flush();
    let f0 = np_nr_stat(7);
    let wp = syscall6(SYS_FORK, 0, 0, 0, 0, 0, 0);
    if wp == 0 {
        exit(tr_writer(256));
    }
    tr_seq[1] = tr_seq[1] + 256;
    tr_sent[1] = tr_sent[1] + 256;
    sk_sleep_ms(3000);
    let waited = np_nr_stat(7) - f0;
    ok = tr_settle(60000);
    let ws = syscall6(SYS_WAIT4, wp, bufaddr(tr_st), 0, 0, 0, 0);
    tr_report(bufaddr(tr_m_full), ok == 1 && tr_bad == 0 && waited > 0 && ws == wp && tr_st[1] == 0 && tr_st[0] == 0);

    // cut: member 1 (its state is the writer's now) closes its socket
    tr_close(1);
    tr_report(bufaddr(tr_m_cut), tr_until_drop(1, 5000) == 1 && np_nr == 1 && tr_bad == 0);

    // drop: member 2 dials again while its connection is up
    let old = tr_fd[2];
    let d2 = tr_dial(2);
    let eof = tr_eof(old, 5000);
    sys_close(old);
    tr_burst(300);
    ok = tr_settle(30000);
    tr_report(bufaddr(tr_m_drop), d2 == 1 && eof == 1 && ok == 1 && tr_bad == 0 && np_nr == 1 && np_fd[2] != U64_ALL);

    // redial: member 1 over a new connection, with the others
    let d1 = tr_dial(1);
    tr_burst(600);
    ok = tr_settle(30000);
    tr_report(bufaddr(tr_m_redial), d1 == 1 && ok == 1 && tr_bad == 0 && np_nr == 1 && np_connected() == 3);

    // gone: receiver 0 killed; the ping round stops the receivers and
    // drops every member; they dial again and are read here
    syscall6(62, np_rpids[0], 9, 0, 0, 0, 0);
    let t0 = sk_now_ms();
    let it = 0;
    while np_nr == 1 && sk_now_ms() < t0 + 15000 && it < 10000000 fuel 10000000 {
        it = it + 1;
        tr_drain();
        np_poll(5);
    }
    let off = np_nr == 0 && np_rgone == 1;
    tr_until_drop(1, 3000);
    tr_until_drop(2, 3000);
    tr_until_drop(3, 3000);
    let nc = np_connected();
    k = 1;
    let rok = 1;
    while k < TR_K fuel TR_K {
        tr_close(k);
        if tr_dial(k) != 1 {
            rok = 0;
        }
        k = k + 1;
    }
    tr_burst(600);
    ok = tr_settle(30000);
    tr_report(bufaddr(tr_m_gone), off && nc == 0 && rok == 1 && ok == 1 && tr_bad == 0 && np_nr == 0 && np_connected() == 3);
    if tr_fail != 0 {
        return 1;
    }
    return 0;
}
