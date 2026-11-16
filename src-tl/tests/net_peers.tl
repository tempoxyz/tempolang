// net/peers.tl must never block its loop on a peer (regressions, loopback
// TCP in one process: the dialers' side is written here step by step, so a
// listener that waits for a peer waits for this process and the check
// fails on time or the alarm):
//   silent   9 connections that send one byte and stop (every pending slot
//            and one more) never hold up a poll (the bounds are loose for a
//            loaded machine: a blocking read waits 10 s), and a member then
//            completes its handshake;
//   trickle  half a record, then nothing: np_poll does not wait, and the
//            rest of the record later makes the whole message;
//   growth   records of growing size (64 KiB steps up to 1 MiB) leave the
//            arena where it was (each member's buffers are fixed);
//   reader   a member that never reads: 48 sends of 1 MiB all return
//            without waiting on it (the outbound buffer takes what fits and
//            drops the rest) and the member stays connected;
//   frame    a record header past NP_CAP drops the member at once;
//   flood    40 connections at once from one address: most are turned away
//            before any handshake work (per-address rate), and a member
//            there connects again once the bucket refilled.
// A 120 s alarm turns a blocked loop into a failure.

var tp_ns: [u8; 8] = "tl-peers";
var tp_sa: [u8; 16];
var tp_len: [u8; 8];
var tp_buf: [u8; 512];
var tp_port: u64;
var tp_fail: u64;
var tp_c: u64;
var tp_fd: u64;
var tp_rec: u64;
var tp_msg: u64;

fn tp_key(dst: u64, seed: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(dst + i, (seed * 41 + i * 3 + 1) & 255);
        i = i + 1;
    }
    return 0;
}

fn tp_word(s: u64) -> u64 {
    let i = 0;
    while load8(s + i) != 0 fuel 64 {
        put(load8(s + i));
        i = i + 1;
    }
    return 0;
}

var tp_m_ok: [u8; 8] = " ok";
var tp_m_fail: [u8; 8] = " FAIL";

fn tp_report(name: u64, ok: u64) -> u64 {
    tp_word(name);
    if ok == 1 {
        tp_word(bufaddr(tp_m_ok));
    } else {
        tp_word(bufaddr(tp_m_fail));
        tp_fail = tp_fail + 1;
    }
    put(10);
    flush();
    return 0;
}

// Poll for up to ms; the longest single np_poll in tp_worst.
var tp_worst: u64;
var tp_got: u64;
fn tp_pump(ms: u64) -> u64 {
    let t0 = sk_now_ms();
    while sk_now_ms() < t0 + ms fuel 100000 {
        let a = sk_now_ms();
        if np_poll(5) == 1 {
            tp_got = tp_got + 1;
        }
        let d = sk_now_ms() - a;
        if d > tp_worst {
            tp_worst = d;
        }
    }
    return 0;
}

// Dial the listener as the member whose secret is sk; 1 connected.
fn tp_dial(sk: u64, lpk: u64) -> u64 {
    let n0 = np_accepts;
    tp_fd = sk_connect(2130706433, tp_port);
    if tp_fd == U64_ALL {
        return 0;
    }
    nc_init(tp_c, 0, 0, sk);
    let b = bufaddr(tp_buf);
    let k = ns_frame_s(b, 512, tp_c + NS_PK, 32);
    sk_write_all(tp_fd, b, k);
    ns_dial_start(tp_c, bufaddr(tp_ns), 8, lpk, b + 256);
    k = ns_frame_s(b, 512, b + 256, NS_SYN);
    sk_write_all(tp_fd, b, k);
    let t = 0;
    while sk_wait(tp_fd, 0) == 0 && t < 400 fuel 400 {
        tp_pump(5);
        t = t + 1;
    }
    if sk_read_exact(tp_fd, b, NS_SYNACK + 2, 1000) != 0 {
        return 0;
    }
    if ns_unframe(b, NS_SYNACK + 2, NS_SYNACK) != 2 {
        return 0;
    }
    if ns_dial_end(tp_c, b + 2, b + 256) != 0 {
        return 0;
    }
    k = ns_frame_s(b, 512, b + 256, NS_ACK);
    sk_write_all(tp_fd, b, k);
    t = 0;
    while np_accepts == n0 && t < 400 fuel 400 {
        tp_pump(5);
        t = t + 1;
    }
    return np_accepts > n0;
}

// A channel-3 message of n bytes (byte i = (i * 7 + tag) & 255) sealed by
// the dialer into tp_rec: the record's length.
fn tp_seal(n: u64, tag: u64) -> u64 {
    let i = 0;
    while i < n fuel 16777216 {
        store8(tp_msg + 8 + i, (i * 7 + tag) & 255);
        i = i + 1;
    }
    let k = pp_data_s(tp_msg + n + 64, 8388608 - n - 64, 3, tp_msg + 8, n);
    return ns_seal(tp_c, tp_msg + n + 64, k, tp_rec);
}

// The message np_poll last returned is tp_seal(n, tag)'s.
fn tp_same(n: u64, tag: u64) -> u64 {
    if np_ch != 3 || np_len != n {
        return 0;
    }
    let i = 0;
    while i < n fuel 16777216 {
        if load8(np_msg + i) != ((i * 7 + tag) & 255) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Write rec[0..k] from the dialer while the listener polls; the messages
// the listener got (each checked against (n, tag)).
fn tp_push(k: u64, n: u64, tag: u64) -> u64 {
    let w = 0;
    let got = 0;
    let t = 0;
    while (w < k || got == 0) && t < 20000 fuel 20000 {
        if w < k {
            let r = np_wr(tp_fd, tp_rec + w, k - w);
            if r != U64_ALL {
                w = w + r;
            }
        }
        if np_poll(1) == 1 {
            got = got + tp_same(n, tag);
        }
        t = t + 1;
    }
    return got;
}

var tp_m_silent: [u8; 8] = "silent";
var tp_m_trickle: [u8; 8] = "trickle";
var tp_m_growth: [u8; 8] = "growth";
var tp_m_reader: [u8; 8] = "reader";
var tp_m_frame: [u8; 8] = "frame";
var tp_m_flood: [u8; 8] = "flood";

fn main() -> u64 {
    // SIGALRM after 120 s: a blocked loop fails instead of hanging
    syscall6(37, 120, 0, 0, 0, 0, 0);
    let sks = arena_alloc(4 * 32);
    let keys = arena_alloc(32 * NP_MAX);
    let i = 0;
    while i < 4 fuel 4 {
        tp_key(sks + 32 * i, 10 + i);
        ed25519_pubkey(sks + 32 * i, keys + 32 * i);
        i = i + 1;
    }
    tp_c = arena_alloc(NS_BYTES);
    tp_rec = arena_alloc(4194304);
    tp_msg = arena_alloc(8388608);
    npv_init(sks, bufaddr(tp_ns), 8, keys, 4, 0);
    np_lfd = sk_listen(2130706433, 0);
    if np_lfd == U64_ALL {
        return 1;
    }
    store64(bufaddr(tp_len), 16);
    syscall6(51, np_lfd, bufaddr(tp_sa), bufaddr(tp_len), 0, 0, 0);
    tp_port = tp_sa[2] * 256 + tp_sa[3];

    // silent: 9 connections that send one byte of a frame and stop
    let s = 0;
    while s < 9 fuel 9 {
        let fd = sk_connect(2130706433, tp_port);
        tp_buf[0] = 32;
        sk_write_all(fd, bufaddr(tp_buf), 1);
        s = s + 1;
    }
    tp_pump(50);
    let ok = tp_dial(sks + 32, keys);
    tp_report(bufaddr(tp_m_silent), ok == 1 && tp_worst < 9000 && np_evicts >= 1);

    // trickle: half a record, then the rest
    let k = tp_seal(1000, 1);
    let w = np_wr(tp_fd, tp_rec, k / 2);
    tp_got = 0;
    tp_worst = 0;
    tp_pump(30);
    let half = tp_got == 0 && tp_worst < 9000 && w == k / 2;
    w = np_wr(tp_fd, tp_rec + k / 2, k - k / 2);
    let got = 0;
    let t = 0;
    while got == 0 && t < 200 fuel 200 {
        if np_poll(5) == 1 {
            got = tp_same(1000, 1);
        }
        t = t + 1;
    }
    tp_report(bufaddr(tp_m_trickle), half && got == 1);

    // growth: records of 64 KiB steps up to 1 MiB
    let a0 = arena_alloc(8);
    let g = 0;
    s = 1;
    while s <= 16 fuel 16 {
        let n = s * 65536 + 1;
        g = g + tp_push(tp_seal(n, s), n, s);
        s = s + 1;
    }
    let grew = arena_alloc(8) - a0;
    tp_report(bufaddr(tp_m_growth), g == 16 && grew < 65536);

    // reader: the member never reads; every send returns (a send that
    // waited on the peer would wait forever: the alarm)
    let m = arena_alloc(1048576);
    s = 0;
    while s < 48 fuel 48 {
        np_send(1, 3, 0, m, 1048576);
        np_poll(0);
        s = s + 1;
    }
    tp_report(bufaddr(tp_m_reader), np_qdrops > 0 && np_connected() == 1);

    // frame: a header claiming more than NP_CAP
    sys_close(tp_fd);
    tp_pump(20);
    ok = tp_dial(sks + 64, keys);
    let b0 = np_bad;
    tp_buf[0] = 255;
    tp_buf[1] = 255;
    tp_buf[2] = 255;
    tp_buf[3] = 255;
    tp_buf[4] = 15;
    sk_write_all(tp_fd, bufaddr(tp_buf), 5);
    t = 0;
    while np_fd[2] != U64_ALL && t < 600 fuel 600 {
        tp_pump(5);
        t = t + 1;
    }
    tp_report(bufaddr(tp_m_frame), ok == 1 && np_bad == b0 + 1 && np_fd[2] == U64_ALL);

    // flood: 40 connections at once from one address are mostly turned
    // away before any handshake work, and a member there connects again
    // once its bucket refilled
    s = 0;
    while s < 40 fuel 40 {
        let fd = sk_connect(2130706433, tp_port);
        tp_pump(1);
        sys_close(fd);
        s = s + 1;
    }
    tp_pump(50);
    let lim = np_ratelim;
    sk_sleep_ms(1000);
    ok = tp_dial(sks + 96, keys);
    tp_report(bufaddr(tp_m_flood), lim >= 20 && ok == 1 && np_fd[3] != U64_ALL);
    return tp_fail != 0;
}
@legacy;
