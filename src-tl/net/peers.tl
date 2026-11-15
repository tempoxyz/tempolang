// A commonware-p2p authenticated::lookup peer set over net/stream.tl: one
// listening socket on our registered address, one connection per committee
// member (the members dial us), polled together. Build after net/conn.tl,
// net/p2p.tl and net/args.tl. Names np_.
//
//   np_init(sk, ns, nsn, keys, n, me)  our ed25519 secret, the stream
//                            namespace, the committee's ed25519 keys (n x 32
//                            bytes, participant order, n <= NP_MAX) and our
//                            index
//   np_grow(n)               the committee grew to n keys (appended to
//                            keys: a reshare's new players)
//   np_listen(port)          1 listening, 0 not
//   np_dial(i, ip, port)     dial member i at ip:port (the connect and
//                            each handshake read wait up to NP_CONN_MS: the
//                            loop blocks meanwhile): 1 connected. A lookup
//                            peer dials the players of its tracked sets, so
//                            the validator dials the members it would
//                            otherwise never hear from: the other
//                            tempolang validators, which only listen too.
//   np_poll(ms)              1 when a message arrived (within ms): np_from
//                            (the sender's participant index), np_ch and
//                            np_msg/np_len (the payload; for the per-epoch
//                            channels 0, 1, 2 and 5 the muxer's epoch is in
//                            np_epoch and np_msg follows it); 0 otherwise.
//                            Accepts and authenticates new connections
//                            (only committee keys; a newer connection from a
//                            member replaces its older one) and answers
//                            nothing but sends a ping to every peer each
//                            NP_PING ms.
//   np_send(i, ch, epoch, msg, n)   to member i (the epoch prefix on the
//                            muxed channels); 1 queued
//   np_bcast(ch, epoch, msg, n)     to every connected member; the count
//
// Nothing here blocks on a peer: every socket is read and written with
// MSG_DONTWAIT, so one slow, silent or dead peer (or anyone who connects)
// costs the loop no more than the bytes it actually moves.
//   Handshakes: an accepted connection waits in one of NP_PEND pending
//   slots while its SAKE frames arrive (the listener side of net/conn.tl's
//   nc_listen, as a state machine), for at most NP_HS_MS in all; a new
//   connection with every slot taken evicts the oldest.
//   Records: each member's CUPS V0 record (the listener always picks V0) is
//   reassembled in its own buffer across polls.
//   Sends: sealed records go to the member's outbound buffer and are written
//   as its socket takes them; a message that does not fit is dropped before
//   it is sealed (the stream stays whole), and a member whose buffer made no
//   progress for NP_STUCK_MS is dropped.
// Memory is fixed per member index and pending slot (allocated when first
// used), never per connection or per message.

const NP_MAX = 16;
const NP_PEND = 8;
const NP_PING = 5000;
const NP_CAP = 16777216;
const NP_HS_MS = 10000;
const NP_STUCK_MS = 30000;
// a record: varint (5) + body + tag (16)
const NP_RCAP = 16777280;
// a member's outbound buffer: one largest record and more
const NP_OCAP = 16842752;
const NP_EAGAIN = 18446744073709551605;
const NP_EINTR = 18446744073709551612;
// MSG_DONTWAIT, MSG_DONTWAIT | MSG_NOSIGNAL
const NP_DW = 64;
const NP_DWNS = 16448;

var np_fd: [u64; NP_MAX];
var np_c: [u64; NP_MAX];
var np_rb: [u64; NP_MAX];
var np_rn: [u64; NP_MAX];
var np_ob: [u64; NP_MAX];
var np_oh: [u64; NP_MAX];
var np_ot: [u64; NP_MAX];
var np_oprog: [u64; NP_MAX];
var np_keys: u64;
var np_n: u64;
var np_me: u64;
var np_sk: u64;
var np_ns: u64;
var np_nsn: u64;
var np_lfd: u64;
// poll entries: the listener, the members, the pending handshakes
var np_pfd: [u8; 200];
var np_pidx: [u64; 25];
var np_buf: u64;
var np_out: u64;
var np_lping: u64;
var np_rr: u64;

// Pending handshakes (listener side): fd (U64_ALL: free), stage (0 the
// dialer's key, 1 Syn, 2 Ack), bytes of the current frame buffered, the
// deadline; the handshake states (NS_BYTES each) and frame buffers.
var np_hfd: [u64; NP_PEND];
var np_hst: [u64; NP_PEND];
var np_hn: [u64; NP_PEND];
var np_hdl: [u64; NP_PEND];
var np_hc: u64;
var np_hb: u64;
var np_hsa: [u8; 320];

var np_from: u64;
var np_ch: u64;
var np_epoch: u64;
var np_msg: u64;
var np_len: u64;

var np_accepts: u64;
var np_rejects: u64;
var np_evicts: u64;
var np_drops: u64;
var np_pings: u64;
var np_msgs: u64;
var np_bad: u64;
var np_sent: u64;
var np_qdrops: u64;

fn np_init(sk: u64, ns: u64, nsn: u64, keys: u64, n: u64, me: u64) -> u64 {
    np_sk = sk;
    np_ns = ns;
    np_nsn = nsn;
    np_keys = keys;
    np_n = n;
    if np_n > NP_MAX {
        np_n = NP_MAX;
    }
    np_me = me;
    np_lfd = U64_ALL;
    if np_tx == 0 {
        np_tx = arena_alloc(NP_CAP + 64);
    }
    let i = 0;
    while i < NP_MAX fuel NP_MAX {
        np_fd[i] = U64_ALL;
        if np_c[i] == 0 {
            np_c[i] = arena_alloc(NS_BYTES);
        }
        np_rn[i] = 0;
        np_oh[i] = 0;
        np_ot[i] = 0;
        i = i + 1;
    }
    i = 0;
    while i < NP_PEND fuel NP_PEND {
        np_hfd[i] = U64_ALL;
        i = i + 1;
    }
    if np_hc == 0 {
        np_hc = arena_alloc(NP_PEND * NS_BYTES);
        np_hb = arena_alloc(NP_PEND * 160);
        np_buf = arena_alloc(NP_CAP + 64);
        np_out = arena_alloc(NP_CAP + 64);
    }
    return 0;
}

// The peer set grew to n keys (the caller appended them to keys).
@total fn np_grow(n: u64) -> u64 {
    if n > np_n && n <= NP_MAX {
        np_n = n;
    }
    return 0;
}

const NP_CONN_MS = 1000;
var np_tv: [u8; 16];
var np_dials: u64;
var np_dfails: u64;

fn np_dial(i: u64, ip: u64, port: u64) -> u64 {
    if i >= np_n || i == np_me || np_fd[i] != U64_ALL {
        return 0;
    }
    let fd = syscall6(SK_SOCKET, 2, 1, 0, 0, 0, 0);
    if sk_bad(fd) {
        return 0;
    }
    // SO_SNDTIMEO bounds the connect (sends are MSG_DONTWAIT)
    store64(bufaddr(np_tv), NP_CONN_MS / 1000);
    store64(bufaddr(np_tv) + 8, 0);
    syscall6(54, fd, 1, 21, bufaddr(np_tv), 16, 0);
    if sk_bad(syscall6(SK_CONNECT, fd, sk_sockaddr(ip, port), 16, 0, 0, 0)) {
        sys_close(fd);
        np_dfails = np_dfails + 1;
        return 0;
    }
    let c = np_hc;
    // a peer that accepted but is stopped (SIGSTOP) never answers: the
    // handshake reads give up after NP_CONN_MS rather than conn.tl's 10 s
    nc_hs_ms = NP_CONN_MS;
    let hr = nc_dial(c, fd, 0, 0, np_sk, np_ns, np_nsn, np_keys + 32 * i);
    nc_hs_ms = 0;
    if hr != 0 {
        sys_close(fd);
        np_dfails = np_dfails + 1;
        return 0;
    }
    np_drop(i);
    ns_copy(np_c[i], c, NS_BYTES);
    np_fd[i] = fd;
    np_oprog[i] = sk_now_ms();
    if np_rb[i] == 0 {
        np_rb[i] = arena_alloc(NP_RCAP);
        np_ob[i] = arena_alloc(NP_OCAP);
    }
    np_dials = np_dials + 1;
    return 1;
}

fn np_listen(port: u64) -> u64 {
    np_lfd = sk_listen(0, port);
    return np_lfd != U64_ALL;
}

fn np_index(pk: u64) -> u64 {
    let i = 0;
    while i < np_n fuel NP_MAX {
        if ns_eq(np_keys + 32 * i, pk, 32) == 1 {
            return i;
        }
        i = i + 1;
    }
    return U64_ALL;
}

fn np_drop(i: u64) -> u64 {
    if np_fd[i] != U64_ALL {
        sys_close(np_fd[i]);
        np_fd[i] = U64_ALL;
        np_drops = np_drops + 1;
    }
    np_rn[i] = 0;
    np_oh[i] = 0;
    np_ot[i] = 0;
    return 0;
}

// recv / send without blocking: the bytes moved, 0 when the socket has
// none / takes none now, U64_ALL when the peer closed or failed.
fn np_rd(fd: u64, buf: u64, n: u64) -> u64 {
    let r = syscall6(45, fd, buf, n, NP_DW, 0, 0);
    if r == NP_EAGAIN || r == NP_EINTR {
        return 0;
    }
    if sk_bad(r) || r == 0 {
        return U64_ALL;
    }
    return r;
}

fn np_wr(fd: u64, buf: u64, n: u64) -> u64 {
    let r = syscall6(44, fd, buf, n, NP_DWNS, 0, 0);
    if r == NP_EAGAIN || r == NP_EINTR {
        return 0;
    }
    if sk_bad(r) || r == 0 {
        return U64_ALL;
    }
    return r;
}

// --- pending handshakes -----------------------------------------------------

fn np_hfree(p: u64) -> u64 {
    if np_hfd[p] != U64_ALL {
        sys_close(np_hfd[p]);
        np_hfd[p] = U64_ALL;
    }
    return 0;
}

fn np_hreject(p: u64) -> u64 {
    np_hfree(p);
    np_rejects = np_rejects + 1;
    return 0;
}

// Handshakes per source address: a token bucket of NP_IPBURST, refilled at
// NP_IPRATE a second, per IPv4 address (NP_IPN buckets by hash; a
// collision shares one), as commonware rate-limits handshakes per IP. Each
// handshake costs signature checks, so without it one host connecting in a
// loop would spend the loop's time in handshakes and evict members' pending
// ones.
const NP_IPN = 64;
const NP_IPBURST = 16;
const NP_IPRATE = 4;
var np_ipkey: [u64; NP_IPN];
var np_iptok: [u64; NP_IPN];
var np_ipt: [u64; NP_IPN];
var np_sa: [u8; 16];
var np_salen: [u8; 8];
var np_ratelim: u64;

// 1 when a handshake from fd's peer address may start now.
fn np_ip_ok(fd: u64, now: u64) -> u64 {
    store64(bufaddr(np_salen), 16);
    if sk_bad(syscall6(52, fd, bufaddr(np_sa), bufaddr(np_salen), 0, 0, 0)) {
        return 1;
    }
    let ip = (np_sa[4] << 24) | (np_sa[5] << 16) | (np_sa[6] << 8) | np_sa[7];
    let e = (ip ^ (ip >> 11) ^ (ip >> 23)) % NP_IPN;
    // tokens in thousandths
    if np_ipkey[e] != ip + 1 {
        np_ipkey[e] = ip + 1;
        np_iptok[e] = NP_IPBURST * 1000;
        np_ipt[e] = now;
    }
    if now > np_ipt[e] {
        let add = (now - np_ipt[e]) * NP_IPRATE;
        np_iptok[e] = np_iptok[e] + add;
        if np_iptok[e] > NP_IPBURST * 1000 {
            np_iptok[e] = NP_IPBURST * 1000;
        }
        np_ipt[e] = now;
    }
    if np_iptok[e] < 1000 {
        return 0;
    }
    np_iptok[e] = np_iptok[e] - 1000;
    return 1;
}

// Accept one connection into a pending slot (evicting the oldest pending
// one when all are taken); 1 when one was accepted.
fn np_accept() -> u64 {
    // O_NONBLOCK on the listener: a connection gone between poll and
    // accept must not leave accept waiting for the next one
    syscall6(72, np_lfd, 4, 2048, 0, 0, 0);
    let fd = sk_accept(np_lfd);
    if fd == U64_ALL {
        return 0;
    }
    let now = sk_now_ms();
    if np_ip_ok(fd, now) == 0 {
        sys_close(fd);
        np_ratelim = np_ratelim + 1;
        np_rejects = np_rejects + 1;
        return 0;
    }
    let p = U64_ALL;
    let q = 0;
    while q < NP_PEND && p == U64_ALL fuel NP_PEND {
        if np_hfd[q] == U64_ALL {
            p = q;
        }
        q = q + 1;
    }
    if p == U64_ALL {
        p = 0;
        q = 1;
        while q < NP_PEND fuel NP_PEND {
            if np_hdl[q] < np_hdl[p] {
                p = q;
            }
            q = q + 1;
        }
        np_hreject(p);
        np_evicts = np_evicts + 1;
    }
    np_hfd[p] = fd;
    np_hst[p] = 0;
    np_hn[p] = 0;
    np_hdl[p] = now + NP_HS_MS;
    return 1;
}

// The frame size of stage st (each < 128: a one-byte varint).
@total fn np_hwant(st: u64) -> u64 {
    if st == 1 {
        return NS_SYN;
    }
    return 32;
}

// Bytes for pending slot p: the next handshake step once its frame is
// complete; 1 when the connection became a member's.
fn np_hstep(p: u64) -> u64 {
    let fd = np_hfd[p];
    let want = np_hwant(np_hst[p]);
    let b = np_hb + 160 * p;
    let r = np_rd(fd, b + np_hn[p], want + 1 - np_hn[p]);
    if r == U64_ALL {
        return np_hreject(p);
    }
    np_hn[p] = np_hn[p] + r;
    if np_hn[p] < want + 1 {
        return 0;
    }
    np_hn[p] = 0;
    if ns_unframe(b, want + 1, want) != 1 {
        return np_hreject(p);
    }
    let c = np_hc + NS_BYTES * p;
    if np_hst[p] == 0 {
        // the bouncer: only committee members other than us go further
        let i = np_index(b + 1);
        if i == U64_ALL || i == np_me {
            return np_hreject(p);
        }
        ns_copy(c + NS_PEER, b + 1, 32);
        np_hst[p] = 1;
        return 0;
    }
    if np_hst[p] == 1 {
        // nc_init reads the clock after the Syn arrived, as commonware does
        // (it rewrites NS_PEER only in ns_listen_start, from the copy)
        let peer = np_hb + 160 * p + 128;
        ns_copy(peer, c + NS_PEER, 32);
        nc_init(c, 0, 0, np_sk);
        let sa = bufaddr(np_hsa);
        if ns_listen_start(c, np_ns, np_nsn, peer, b + 1, sa) != 0 {
            return np_hreject(p);
        }
        let k = ns_frame(sa + NS_SYNACK, sa, NS_SYNACK);
        // a fresh socket's buffer takes the 138 bytes at once
        if np_wr(fd, sa + NS_SYNACK, k) != k {
            return np_hreject(p);
        }
        np_hst[p] = 2;
        return 0;
    }
    if ns_listen_end(c, b + 1) != 0 {
        return np_hreject(p);
    }
    let i = np_index(c + NS_PEER);
    if i == U64_ALL || i == np_me {
        return np_hreject(p);
    }
    np_drop(i);
    ns_copy(np_c[i], c, NS_BYTES);
    np_fd[i] = fd;
    np_hfd[p] = U64_ALL;
    np_oprog[i] = sk_now_ms();
    if np_rb[i] == 0 {
        np_rb[i] = arena_alloc(NP_RCAP);
        np_ob[i] = arena_alloc(NP_OCAP);
    }
    np_accepts = np_accepts + 1;
    return 1;
}

fn np_hexpire(now: u64) -> u64 {
    let p = 0;
    while p < NP_PEND fuel NP_PEND {
        if np_hfd[p] != U64_ALL && now >= np_hdl[p] {
            np_hreject(p);
        }
        p = p + 1;
    }
    return 0;
}

// --- outbound ---------------------------------------------------------------

// Write what member i's socket takes now.
fn np_flush(i: u64, now: u64) -> u64 {
    if np_fd[i] == U64_ALL {
        return 0;
    }
    while np_oh[i] < np_ot[i] fuel 64 {
        let r = np_wr(np_fd[i], np_ob[i] + np_oh[i], np_ot[i] - np_oh[i]);
        if r == U64_ALL {
            np_drop(i);
            return 0;
        }
        if r == 0 {
            return 0;
        }
        np_oh[i] = np_oh[i] + r;
        np_oprog[i] = now;
    }
    if np_oh[i] == np_ot[i] {
        np_oh[i] = 0;
        np_ot[i] = 0;
    }
    return 0;
}

// Seal plaintext m (mn bytes) to member i and start writing it; 1 queued.
fn np_send_framed(i: u64, m: u64, mn: u64) -> u64 {
    if i >= np_n || np_fd[i] == U64_ALL {
        return 0;
    }
    let now = sk_now_ms();
    let need = mn + 32;
    if np_ot[i] - np_oh[i] + need > NP_OCAP {
        np_qdrops = np_qdrops + 1;
        if now > np_oprog[i] + NP_STUCK_MS {
            np_drop(i);
        }
        return 0;
    }
    if np_oh[i] == np_ot[i] {
        np_oh[i] = 0;
        np_ot[i] = 0;
        np_oprog[i] = now;
    }
    if np_ot[i] + need > NP_OCAP {
        let k = np_ot[i] - np_oh[i];
        let j = 0;
        while j < k fuel NP_OCAP {
            store8(np_ob[i] + j, load8(np_ob[i] + np_oh[i] + j));
            j = j + 1;
        }
        np_oh[i] = 0;
        np_ot[i] = k;
    }
    np_ot[i] = np_ot[i] + ns_seal(np_c[i], m, mn, np_ob[i] + np_ot[i]);
    np_sent = np_sent + 1;
    np_flush(i, now);
    return 1;
}

fn np_ping_all(now: u64) -> u64 {
    if now < np_lping + NP_PING {
        return 0;
    }
    np_lping = now;
    let i = 0;
    while i < np_n fuel NP_MAX {
        if np_fd[i] != U64_ALL {
            np_send_framed(i, np_out, pp_ping(np_out));
        }
        i = i + 1;
    }
    return 0;
}

fn np_put_pfd(k: u64, fd: u64, ev: u64) -> u64 {
    let a = 8 * k;
    np_pfd[a] = fd & 255;
    np_pfd[a + 1] = (fd >> 8) & 255;
    np_pfd[a + 2] = (fd >> 16) & 255;
    np_pfd[a + 3] = (fd >> 24) & 255;
    np_pfd[a + 4] = ev;
    np_pfd[a + 5] = 0;
    np_pfd[a + 6] = 0;
    np_pfd[a + 7] = 0;
    return 0;
}

// --- inbound ----------------------------------------------------------------

// The frame length (body + tag) of member i's buffered record once its
// header is complete, NS_FAIL while incomplete; drops the member and
// returns 0 on a header no record can have.
fn np_rlen(i: u64) -> u64 {
    let fl = ns_v0_len(np_rb[i], np_rn[i]);
    if fl == NS_FAIL {
        if np_rn[i] < 5 {
            return NS_FAIL;
        }
        fl = 0;
    }
    if fl < 16 || fl > NP_CAP + 16 {
        np_bad = np_bad + 1;
        np_drop(i);
        return 0;
    }
    return fl;
}

// Bytes from member i: 1 when a whole record made a data message (np_*),
// 0 otherwise (more to come, a ping, or nothing usable).
fn np_read(i: u64) -> u64 {
    let b = np_rb[i];
    // the V0 header is a varint of at most 5 bytes and a record has at
    // least 17, so 5 bytes never reach into the next record
    let total = 5;
    let fl = np_rlen(i);
    if fl == 0 {
        return 0;
    }
    if fl != NS_FAIL {
        total = ns_vlen + fl;
    }
    let r = np_rd(np_fd[i], b + np_rn[i], total - np_rn[i]);
    if r == U64_ALL {
        np_drop(i);
        return 0;
    }
    np_rn[i] = np_rn[i] + r;
    if fl == NS_FAIL {
        fl = np_rlen(i);
        if fl == 0 || fl == NS_FAIL {
            return 0;
        }
        total = ns_vlen + fl;
    }
    if np_rn[i] < total {
        return 0;
    }
    np_rn[i] = 0;
    let n = ns_open1(np_c[i], b + ns_vlen, fl, np_buf);
    if n == NS_FAIL {
        np_bad = np_bad + 1;
        np_drop(i);
        return 0;
    }
    if pp_decode(np_buf, n, NP_CAP) == 0 {
        np_bad = np_bad + 1;
        return 0;
    }
    if pp_kind == 1 {
        np_pings = np_pings + 1;
        return 0;
    }
    np_from = i;
    np_ch = pp_ch;
    np_msg = np_buf + pp_off;
    np_len = pp_len;
    np_epoch = 0;
    if np_ch <= 2 || np_ch == 5 {
        if pp_mux(np_msg, np_len) == 0 {
            np_bad = np_bad + 1;
            return 0;
        }
        np_epoch = pp_sub;
        np_msg = np_msg + pp_off;
        np_len = pp_len;
    }
    np_msgs = np_msgs + 1;
    return 1;
}

fn np_poll(ms: u64) -> u64 {
    let now = sk_now_ms();
    np_ping_all(now);
    np_hexpire(now);
    let k = 0;
    if np_lfd != U64_ALL {
        np_put_pfd(0, np_lfd, 1);
        np_pidx[0] = U64_ALL;
        k = 1;
    }
    let j = 0;
    while j < np_n fuel NP_MAX {
        let i = (np_rr + j) % np_n;
        if np_fd[i] != U64_ALL {
            let ev = 1;
            if np_ot[i] > np_oh[i] {
                ev = 5;
            }
            np_put_pfd(k, np_fd[i], ev);
            np_pidx[k] = i;
            k = k + 1;
        }
        j = j + 1;
    }
    if np_n > 0 {
        np_rr = (np_rr + 1) % np_n;
    }
    // never sleep past a pending handshake's deadline
    let wait = ms;
    let p = 0;
    while p < NP_PEND fuel NP_PEND {
        if np_hfd[p] != U64_ALL {
            np_put_pfd(k, np_hfd[p], 1);
            np_pidx[k] = NP_MAX + p;
            k = k + 1;
            if np_hdl[p] <= now {
                wait = 0;
            } else if np_hdl[p] - now < wait {
                wait = np_hdl[p] - now;
            }
        }
        p = p + 1;
    }
    if k == 0 {
        sk_sleep_ms(ms);
        return 0;
    }
    let r = syscall6(SK_POLL, bufaddr(np_pfd), k, wait, 0, 0, 0);
    if sk_bad(r) || r == 0 {
        return 0;
    }
    now = sk_now_ms();
    let q = 0;
    while q < k fuel 25 {
        let rev = np_pfd[8 * q + 6];
        if rev != 0 {
            let x = np_pidx[q];
            if x == U64_ALL {
                np_accept();
            } else if x >= NP_MAX {
                if np_hfd[x - NP_MAX] != U64_ALL {
                    np_hstep(x - NP_MAX);
                }
            } else {
                if np_fd[x] != U64_ALL && (rev & 4) != 0 {
                    np_flush(x, now);
                }
                // POLLIN, POLLERR, POLLHUP: the read tells
                if np_fd[x] != U64_ALL && (rev & 25) != 0 && np_read(x) == 1 {
                    return 1;
                }
            }
        }
        q = q + 1;
    }
    return 0;
}

var np_tx: u64;

// Allocated by np_init, so the send paths a @run handler reaches never
// allocate.
@total fn np_txbuf() -> u64 {
    return np_tx;
}

// The lookup Data message for (ch, epoch, msg) into np_txbuf(): its length,
// 0 when it would not fit a record.
fn np_build(ch: u64, epoch: u64, msg: u64, n: u64) -> u64 {
    if n > NP_CAP - 32 {
        return 0;
    }
    let p = np_out;
    let k = 0;
    if ch <= 2 || ch == 5 {
        k = pp_put_varint(p, epoch);
    }
    let i = 0;
    while i < n fuel 4294967296 {
        store8(p + k + i, load8(msg + i));
        i = i + 1;
    }
    return pp_data(np_txbuf(), ch, p, k + n);
}

fn np_send(i: u64, ch: u64, epoch: u64, msg: u64, n: u64) -> u64 {
    let mn = np_build(ch, epoch, msg, n);
    if mn == 0 {
        return 0;
    }
    return np_send_framed(i, np_txbuf(), mn);
}

fn np_bcast(ch: u64, epoch: u64, msg: u64, n: u64) -> u64 {
    return np_bcast_skip(ch, epoch, msg, n, 0);
}

// np_bcast to every member whose bit (1 << index) is clear in skip.
fn np_bcast_skip(ch: u64, epoch: u64, msg: u64, n: u64, skip: u64) -> u64 {
    let mn = np_build(ch, epoch, msg, n);
    if mn == 0 {
        return 0;
    }
    let c = 0;
    let i = 0;
    while i < np_n fuel NP_MAX {
        if i != np_me && (i >= 64 || ((skip >> i) & 1) == 0) {
            c = c + np_send_framed(i, np_txbuf(), mn);
        }
        i = i + 1;
    }
    return c;
}

fn np_connected() -> u64 {
    let c = 0;
    let i = 0;
    while i < np_n fuel NP_MAX {
        if np_fd[i] != U64_ALL {
            c = c + 1;
        }
        i = i + 1;
    }
    return c;
}
@legacy;
