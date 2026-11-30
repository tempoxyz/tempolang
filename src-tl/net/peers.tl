// A commonware-p2p authenticated::lookup peer set over net/stream.tl: one
// listening socket on our registered address, one connection per committee
// member (the members dial us), polled together. Build after net/conn.tl,
// net/p2p.tl and net/args.tl. Names np_.
//
//   npv_init(sk, ns, nsn, keys, n, me)  our ed25519 secret, the stream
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
// NP_MAX member keys of 32 bytes: npv_init's keys span
const NP_KEYB = 512;
const NP_PEND = 8;
const NP_PING = 5000;
const NP_CAP = 16777216;
const NP_HS_MS = 10000;
const NP_STUCK_MS = 30000;
// a record: varint (5) + body + tag (16)
const NP_RCAP = 16777280;
// a member's outbound buffer: one largest record and more
const NP_OCAP = 16842752;
// NP_OCAP - 20: the last offset a record's 20-byte header fits at
const NP_OSEAL = 16842732;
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
// The world seam of the peer sockets (tl0c/det.tl).
world peers { net: np_connect, np_nodelay, np_nonblock, np_peername, np_pollfds, np_recv, np_sendto, np_xdrain; }

@range(16) var np_n: u64;
var np_me: u64;
var np_sk: u64;
var np_ns: u64;
var np_nsn: u64;
var np_lfd: u64;
// poll entries: the listener, the members, the pending handshakes
var np_pfd: [u8; 200];
var np_pidx: [u64; 25];
var np_buf: u64;
var npv_out: u64;
var np_lping: u64;
@range(16) var np_rr: u64;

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
// Channel 3 (blocks) timing, for the validator's stat and rx3 lines: per
// member, bytes queued ahead of each block sent (np_b3_*), the bytes left to
// write until its last byte leaves (np_b3_rem) and when it was queued; and
// when the record being read began arriving (np_rfirst, us) and, for the
// last channel 3 message read, its first and last read (np_rx3_*).
var np_b3_n: u64;
var np_b3_ahead: u64;
var np_b3_amax: u64;
var np_b3_out: u64;
var np_b3_omax: u64;
var np_b3_done: u64;
var np_b3_rem: [u64; NP_MAX];
var np_b3_t0: [u64; NP_MAX];
var np_rfirst: [u64; NP_MAX];
var np_rx3_first: u64;
var np_rx3_done: u64;

// TL_NETPROF=1 (np_pf_on; node/val_glue.tl node_start reads it, other
// builds leave it 0): whole-run network timing on this thread, for the
// validator's stat line (drivers/sx_validator.tl vd_np_stats). Off, nothing
// here reads the clock and every path runs as before. On, each bucket sums
// the microseconds between two sk_now_us calls and counts its calls:
//   exclusive (disjoint; no bucket of these runs inside another):
//     NP_PF_SEAL   ns_seal of a record (np_seal_at_p)
//     NP_PF_OPEN   ns_open1 of a record read whole (np_read)
//     NP_PF_WR     np_flush: the sendto(2) loop over a member's queue, after
//                  a seal and on POLLOUT
//     NP_PF_RD     np_rd: a recvfrom(2) (np_read)
//     NP_PF_POLL   np_pollfds: poll(2), its wait included (up to the loop's
//                  20 ms when idle)
//     NP_PF_FRAME  np_build: a data message's framing and copy
//   inclusive (node/val_glue.tl and drivers/sx_validator.tl open and close
//   them; each holds the exclusive buckets that ran inside it, summed apart
//   in np_pf_il, so us - il is its own time; one opened while another is
//   open is folded into that one):
//     NP_PF_GSEND  channel 6 transaction batches out (vg_gb_flush)
//     NP_PF_GRECV  channel 6 transaction batches in (node_tx_in's VG_GB_TAG
//                  path up to the intake queue or the mempool process's ring)
//     NP_PF_BP     block parts sent and received (vg_bp_*; 0 with TL_BP off)
//     NP_PF_CH3S   node_propose's channel 3 broadcast
//     NP_PF_CH3R   a channel 3 message's handling up to the end of
//                  vt_node_block (node_block), or to sx_on_block when the
//                  block never reaches the node (np_pf_mark)
// np_pf_bi / np_pf_bo: message bytes in and out per channel (0-6, 7 any
// other): a data message's payload as np_build was given it and np_read
// decoded it, out once per member it was queued for (np_send0, the copy
// vg_gossip_send's named peers use, counts none).
const NP_PF_SEAL = 0;
const NP_PF_OPEN = 1;
const NP_PF_WR = 2;
const NP_PF_RD = 3;
const NP_PF_POLL = 4;
const NP_PF_FRAME = 5;
const NP_PF_GSEND = 6;
const NP_PF_GRECV = 7;
const NP_PF_BP = 8;
const NP_PF_CH3S = 9;
const NP_PF_CH3R = 10;
const NP_PF_NB = 11;
var np_pf_on: u64;
var np_pf_us: [u64; 11];
var np_pf_n: [u64; 11];
var np_pf_il: [u64; 11];
var np_pf_bi: [u64; 8];
var np_pf_bo: [u64; 8];
var np_pf_leaf: u64;           // the exclusive buckets' us, all together
var np_pf_in: u64;             // the open inclusive bucket + 1 (0: none)
var np_pf_it0: u64;            // when it opened (us)
var np_pf_il0: u64;            // np_pf_leaf then
var np_pf_mk: u64;             // np_pf_mark's time (0: none)
var np_pf_mkl: u64;            // np_pf_leaf then
var np_pf_t0: u64;             // when TL_NETPROF turned on (us)
var np_pf_cns: u64;            // one sk_now_us call, ns (np_pf_start's measure)
var np_pf_tip: u64;            // the node's tip height (node/val_glue.tl node_idle)

// keys maps NP_KEYB bytes (NP_MAX member keys; the caller may append keys
// past n later, np_grow).
@span(sk, 32, keys, NP_KEYB) fn npv_init(sk: u64, ns: u64, nsn: u64, keys: u64, n: u64, me: u64) -> u64 {
    np_sk = sk;
    np_ns = ns;
    np_nsn = nsn;
    np_keys = keys;
    if n > NP_MAX {
        np_n = NP_MAX;
    } else {
        np_n = n;
    }
    np_me = me;
    np_lfd = U64_ALL;
    if np_tx == 0 {
        np_tx = mem_alloc8(NP_CAP + 64);
    }
    let i = 0;
    while i < NP_MAX fuel NP_MAX {
        np_fd[i] = U64_ALL;
        if np_c[i] == 0 {
            np_c[i] = mem_alloc8(NS_BYTES);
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
        np_hc = mem_alloc8(NP_PEND * NS_BYTES);
        np_hb = mem_alloc8(NP_PEND * 160);
        np_buf = mem_alloc8(NP_CAP + 64);
        npv_out = mem_alloc8(NP_CAP + 64);
    }
    return 0;
}

// Getters for the mappings npv_init and np_take make (each global's only
// assignment is that mapping; 0 before it, which halts).
const NP_HCB = 36864;
const NP_HBB = 1280;
@trusted("np_c[i] is 0 or the NS_BYTES-byte mem_alloc8 block npv_init made (its only assignment); halts on 0") @span(return, NS_BYTES) @pre(i < NP_MAX) fn np_g_c(i: u64) -> u64 {
    let c = np_c[i];
    if c == 0 {
        rt_fatal(70);
        return 0;
    }
    return c;
}

@trusted("np_rb[i] is 0 or the NP_RCAP-byte mem_alloc8 block np_take made (its only assignment); halts on 0") @span(return, NP_RCAP) @pre(i < NP_MAX) fn np_g_rb(i: u64) -> u64 {
    let b = np_rb[i];
    if b == 0 {
        rt_fatal(70);
        return 0;
    }
    return b;
}

@trusted("np_ob[i] is 0 or the NP_OCAP-byte mem_alloc8 block np_take made (its only assignment); halts on 0") @span(return, NP_OCAP) @pre(i < NP_MAX) fn np_g_ob(i: u64) -> u64 {
    let b = np_ob[i];
    if b == 0 {
        rt_fatal(70);
        return 0;
    }
    return b;
}

@trusted("np_hc is 0 or the NP_PEND * NS_BYTES-byte mem_alloc8 block npv_init made (its only assignment); halts on 0") @span(return, NP_HCB) fn np_g_hc() -> u64 {
    if np_hc == 0 {
        rt_fatal(70);
        return 0;
    }
    return np_hc;
}

@trusted("np_hb is 0 or the NP_PEND * 160-byte mem_alloc8 block npv_init made (its only assignment); halts on 0") @span(return, NP_HBB) fn np_g_hb() -> u64 {
    if np_hb == 0 {
        rt_fatal(70);
        return 0;
    }
    return np_hb;
}

@trusted("np_buf is 0 or the NP_CAP + 64-byte mem_alloc8 block npv_init made (its only assignment); halts on 0") @span(return, NP_RCAP) fn np_g_buf() -> u64 {
    if np_buf == 0 {
        rt_fatal(70);
        return 0;
    }
    return np_buf;
}

@trusted("npv_out is 0 or the NP_CAP + 64-byte mem_alloc8 block npv_init made (its only assignment); halts on 0") @span(return, NP_RCAP) fn np_g_out() -> u64 {
    if npv_out == 0 {
        rt_fatal(70);
        return 0;
    }
    return npv_out;
}

@trusted("np_sk is 0 or npv_init's sk, which npv_init's @span(sk, 32) proves maps 32 bytes (its only assignment); halts on 0") @span(return, 32) fn np_g_sk() -> u64 {
    if np_sk == 0 {
        rt_fatal(70);
        return 0;
    }
    return np_sk;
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

// socket(2), SO_SNDTIMEO (it bounds the connect; sends are MSG_DONTWAIT)
// and connect(2): the fd, U64_ALL when socket failed, NP_NOCONN when the
// connect failed (the socket closed).
const NP_NOCONN = 18446744073709551614;
@total fn np_connect(ip: u64, port: u64) -> u64 {
    let fd = syscall6(SK_SOCKET, 2, 1, 0, 0, 0, 0);
    if sk_bad(fd) {
        return U64_ALL;
    }
    store64(bufaddr(np_tv), NP_CONN_MS / 1000);
    store64(bufaddr(np_tv) + 8, 0);
    syscall6(54, fd, 1, 21, bufaddr(np_tv), 16, 0);
    if sk_bad(syscall6(SK_CONNECT, fd, sk_sockaddr(ip, port), 16, 0, 0, 0)) {
        sys_close(fd);
        return NP_NOCONN;
    }
    np_nodelay(fd);
    return fd;
}

// TCP_NODELAY (IPPROTO_TCP 6, option 1) on a member's connection: a
// message written while the connection's earlier bytes are not acked yet
// (the leader's notarize vote right after its block, a block's last
// segment) goes out now instead of waiting for that ack, which the peer's
// delayed ack held ~40 ms (Nagle): 38% of AWS's empty blocks reached
// their verdict 40-49 ms after their bytes arrived.
var np_one: [u8; 8];
@total fn np_nodelay(fd: u64) -> u64 {
    np_one[0] = 1;
    return syscall6(54, fd, 6, 1, bufaddr(np_one), 4, 0);
}

// Member i's ed25519 key (keys holds at least np_n of them).
@trusted("np_keys is 0 or npv_init's keys, which npv_init's @span(keys, NP_KEYB) proves maps NP_KEYB bytes (its only assignment); i < np_n <= NP_MAX is checked, so its 32 bytes at 32 * i lie inside; halts otherwise") @span(return, 32) @pre(i < NP_MAX) fn np_key(i: u64) -> u64 {
    if np_keys == 0 || i >= np_n || i >= NP_MAX {
        rt_fatal(70);
        return 0;
    }
    return mem_at(np_keys, NP_KEYB, 32 * i);
}

// Member i now speaks over connection state c on fd.
@span(c, NS_BYTES) @pre(i < NP_MAX) fn np_take(i: u64, c: u64, fd: u64) -> u64 {
    np_drop(i);
    ns_copy(np_g_c(i), c, NS_BYTES);
    np_fd[i] = fd;
    np_oprog[i] = sk_now_ms();
    if np_rb[i] == 0 {
        np_rb[i] = mem_alloc8(NP_RCAP);
        np_ob[i] = mem_alloc8(NP_OCAP);
    }
    return 0;
}

fn np_dial(i: u64, ip: u64, port: u64) -> u64 {
    if i >= np_n || i == np_me || np_fd[i] != U64_ALL {
        return 0;
    }
    let fd = np_connect(ip, port);
    if fd == U64_ALL {
        return 0;
    }
    if fd == NP_NOCONN {
        np_dfails = mem_inc(np_dfails);
        return 0;
    }
    let c = np_g_hc();
    // a peer that accepted but is stopped (SIGSTOP) never answers: the
    // handshake reads give up after NP_CONN_MS rather than conn.tl's 10 s
    nc_hs_ms = NP_CONN_MS;
    let hr = nc_dial(c, fd, 0, 0, np_g_sk(), np_ns, np_nsn, np_key(i));
    nc_hs_ms = 0;
    if hr != 0 {
        sys_close(fd);
        np_dfails = mem_inc(np_dfails);
        return 0;
    }
    np_take(i, c, fd);
    np_dials = mem_inc(np_dials);
    return 1;
}

fn np_listen(port: u64) -> u64 {
    np_lfd = sk_listen(0, port);
    return np_lfd != U64_ALL;
}

@span(pk, 32) fn np_index(pk: u64) -> u64 {
    let i = 0;
    while i < np_n fuel NP_MAX {
        if ns_eq(np_key(i), pk, 32) == 1 {
            return i;
        }
        i = i + 1;
    }
    return U64_ALL;
}

@pre(i < NP_MAX) fn np_drop(i: u64) -> u64 {
    if np_fd[i] != U64_ALL {
        sys_close(np_fd[i]);
        np_fd[i] = U64_ALL;
        np_drops = mem_inc(np_drops);
    }
    np_rn[i] = 0;
    np_oh[i] = 0;
    np_ot[i] = 0;
    return 0;
}

// recv / send without blocking: the bytes moved, 0 when the socket has
// none / takes none now, U64_ALL when the peer closed or failed.
@trusted("recvfrom(2) MSG_DONTWAIT into the caller's buffer buf..buf+n") fn np_recv(fd: u64, buf: u64, n: u64) -> u64 {
    return syscall6(45, fd, buf, n, NP_DW, 0, 0);
}

@trusted("sendto(2) MSG_DONTWAIT | MSG_NOSIGNAL from the caller's buffer buf..buf+n") fn np_sendto(fd: u64, buf: u64, n: u64) -> u64 {
    return syscall6(44, fd, buf, n, NP_DWNS, 0, 0);
}

fn np_rd(fd: u64, buf: u64, n: u64) -> u64 {
    let r = np_recv(fd, buf, n);
    if r == NP_EAGAIN || r == NP_EINTR {
        return 0;
    }
    if sk_bad(r) || r == 0 {
        return U64_ALL;
    }
    return r;
}

fn np_wr(fd: u64, buf: u64, n: u64) -> u64 {
    let r = np_sendto(fd, buf, n);
    if r == NP_EAGAIN || r == NP_EINTR {
        return 0;
    }
    if sk_bad(r) || r == 0 {
        return U64_ALL;
    }
    return r;
}

// --- pending handshakes -----------------------------------------------------

@pre(p < NP_PEND) fn np_hfree(p: u64) -> u64 {
    if np_hfd[p] != U64_ALL {
        sys_close(np_hfd[p]);
        np_hfd[p] = U64_ALL;
    }
    return 0;
}

@pre(p < NP_PEND) fn np_hreject(p: u64) -> u64 {
    np_hfree(p);
    np_rejects = mem_inc(np_rejects);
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
@range(16000) var np_iptok: [u64; NP_IPN];
var np_ipt: [u64; NP_IPN];
var np_sa: [u8; 16];
var np_salen: [u8; 8];
var np_ratelim: u64;

@trusted("getpeername(2) into np_sa (16 bytes, length in np_salen)") fn np_peername(fd: u64) -> u64 {
    store64(bufaddr(np_salen), 16);
    return syscall6(52, fd, bufaddr(np_sa), bufaddr(np_salen), 0, 0, 0);
}

// 1 when a handshake from fd's peer address may start now.
fn np_ip_ok(fd: u64, now: u64) -> u64 {
    if sk_bad(np_peername(fd)) {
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
    let t0 = np_ipt[e];
    if now > t0 {
        let d = now - t0;
        let tok = np_iptok[e];
        if d > (U64_ALL - tok) / NP_IPRATE {
            // the old tok + d * NP_IPRATE overflowed (trapped)
            rt_fatal(70);
            return 0;
        }
        // tok + d * NP_IPRATE, at most NP_IPBURST * 1000
        if d >= NP_IPBURST * 1000 / NP_IPRATE {
            np_iptok[e] = NP_IPBURST * 1000;
        } else {
            let s = tok + d * NP_IPRATE;
            if s > NP_IPBURST * 1000 {
                np_iptok[e] = NP_IPBURST * 1000;
            } else {
                np_iptok[e] = s;
            }
        }
        np_ipt[e] = now;
    }
    let tk = np_iptok[e];
    if tk < 1000 {
        return 0;
    }
    np_iptok[e] = tk - 1000;
    return 1;
}

// Accept one connection into a pending slot (evicting the oldest pending
// one when all are taken); 1 when one was accepted.
@total fn np_nonblock(fd: u64) -> u64 {
    return syscall6(72, fd, 4, 2048, 0, 0, 0);
}

fn np_accept() -> u64 {
    // O_NONBLOCK on the listener: a connection gone between poll and
    // accept must not leave accept waiting for the next one
    np_nonblock(np_lfd);
    let fd = sk_accept(np_lfd);
    if fd == U64_ALL {
        return 0;
    }
    np_nodelay(fd);
    let now = sk_now_ms();
    if np_ip_ok(fd, now) == 0 {
        sys_close(fd);
        np_ratelim = mem_inc(np_ratelim);
        np_rejects = mem_inc(np_rejects);
        return 0;
    }
    // NP_PEND: no free slot
    let p = NP_PEND;
    let q = 0;
    while q < NP_PEND && p == NP_PEND fuel NP_PEND {
        if np_hfd[q] == U64_ALL {
            p = q;
        }
        q = q + 1;
    }
    if p == NP_PEND {
        p = 0;
        q = 1;
        while q < NP_PEND fuel NP_PEND {
            if p < NP_PEND && np_hdl[q] < np_hdl[p] {
                p = q;
            }
            q = q + 1;
        }
        if p >= NP_PEND {
            // never: p is a slot index here
            rt_fatal(70);
            return 0;
        }
        np_hreject(p);
        np_evicts = mem_inc(np_evicts);
    }
    if p >= NP_PEND {
        // never: p is a slot index here
        rt_fatal(70);
        return 0;
    }
    np_hfd[p] = fd;
    np_hst[p] = 0;
    np_hn[p] = 0;
    np_hdl[p] = mem_add(now, NP_HS_MS);
    return 1;
}

// The frame size of stage st (each < 128: a one-byte varint).
@total fn np_hwant(st: u64) -> u64 {
    if st == 1 {
        return NS_SYN;
    }
    return 32;
}

// Byte off of pending slot p's frame buffer.
@pre(p < NP_PEND && off <= 160) fn np_hbuf(p: u64, off: u64) -> u64 {
    return mem_at(np_hb, NP_PEND * 160, 160 * p + off);
}

// Pending slot p's 160-byte frame buffer.
@span(return, 160) @pre(p < NP_PEND) fn np_hslot(p: u64) -> u64 {
    return np_g_hb() + 160 * p;
}

// The SynAck frame of the 136 bytes at sa, written after them in sa's 320.
@span(sa, 320) fn np_hframe(sa: u64) -> u64 {
    return ns_frame_s(sa + NS_SYNACK, 320 - NS_SYNACK, sa, NS_SYNACK);
}

// Bytes for pending slot p: the next handshake step once its frame is
// complete; 1 when the connection became a member's.
@pre(p < NP_PEND) fn np_hstep(p: u64) -> u64 {
    let fd = np_hfd[p];
    let want = np_hwant(np_hst[p]);
    let w1 = want + 1;
    let h = np_hn[p];
    if h > w1 {
        // the old want + 1 - np_hn[p] underflowed (trapped)
        rt_fatal(70);
        return 0;
    }
    let r = np_rd(fd, np_hbuf(p, h), w1 - h);
    if r == U64_ALL {
        return np_hreject(p);
    }
    if r > w1 - h {
        // recv never returns more than it was asked for
        rt_fatal(70);
        return 0;
    }
    np_hn[p] = h + r;
    if h + r < w1 {
        return 0;
    }
    np_hn[p] = 0;
    let hs = np_hslot(p);
    if ns_unframe(hs, want + 1, want) != 1 {
        return np_hreject(p);
    }
    let c = np_g_hc() + NS_BYTES * p;
    if np_hst[p] == 0 {
        // the bouncer: only committee members other than us go further
        let i = np_index(hs + 1);
        // np_index gives a member index (< np_n <= NP_MAX) or U64_ALL
        if i >= NP_MAX || i == np_me {
            return np_hreject(p);
        }
        ns_copy(c + NS_PEER, hs + 1, 32);
        np_hst[p] = 1;
        return 0;
    }
    if np_hst[p] == 1 {
        // nc_init reads the clock after the Syn arrived, as commonware does
        // (it rewrites NS_PEER only in ns_listen_start, from the copy)
        let peer = hs + 128;
        ns_copy(peer, c + NS_PEER, 32);
        nc_init(c, 0, 0, np_g_sk());
        let sa = bufaddr(np_hsa);
        if ns_listen_start(c, np_ns, np_nsn, peer, hs + 1, np_hsa) != 0 {
            return np_hreject(p);
        }
        let sb = mem_at(sa, 320, NS_SYNACK);
        let k = np_hframe(np_hsa);
        // a fresh socket's buffer takes the 138 bytes at once
        if np_wr(fd, sb, k) != k {
            return np_hreject(p);
        }
        np_hst[p] = 2;
        return 0;
    }
    if ns_listen_end(c, hs + 1) != 0 {
        return np_hreject(p);
    }
    let i = np_index(c + NS_PEER);
    if i >= NP_MAX || i == np_me {
        return np_hreject(p);
    }
    np_take(i, c, fd);
    np_hfd[p] = U64_ALL;
    np_accepts = mem_inc(np_accepts);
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
// r more bytes of member i's queue written: a block whose last byte left
// counts its time from queued to written.
@pre(i < NP_MAX) fn np_b3_sent(i: u64, r: u64) -> u64 {
    let rem = np_b3_rem[i];
    if rem == 0 {
        return 0;
    }
    if r < rem {
        np_b3_rem[i] = rem - r;
        return 0;
    }
    np_b3_rem[i] = 0;
    let d = wsub(sk_now_us(), np_b3_t0[i]);
    np_b3_out = wadd(np_b3_out, d);
    np_b3_done = wadd(np_b3_done, 1);
    if d > np_b3_omax {
        np_b3_omax = d;
    }
    return 0;
}

// A block queued to member i behind ahead bytes, its own record now in the
// queue's last need bytes.
@pre(i < NP_MAX) fn np_b3_queued(i: u64, ahead: u64) -> u64 {
    np_b3_n = wadd(np_b3_n, 1);
    np_b3_ahead = wadd(np_b3_ahead, ahead);
    if ahead > np_b3_amax {
        np_b3_amax = ahead;
    }
    let t = np_ot[i];
    let h = np_oh[i];
    if h <= t {
        np_b3_rem[i] = t - h;
    }
    np_b3_t0[i] = sk_now_us();
    return 0;
}

@pre(i < NP_MAX) fn np_flush(i: u64, now: u64) -> u64 {
    if np_fd[i] == U64_ALL {
        return 0;
    }
    let s = 0;
    while s < 64 fuel 64 {
        // np_oh[i] <= np_ot[i] <= NP_OCAP always
        let t = np_ot[i];
        let h = np_oh[i];
        if t > NP_OCAP {
            rt_fatal(70);
            return 0;
        }
        if h >= t {
            break;
        }
        let r = np_wr(np_fd[i], mem_at(np_ob[i], NP_OCAP, h), t - h);
        if r == U64_ALL {
            np_drop(i);
            return 0;
        }
        if r == 0 {
            return 0;
        }
        if r > t - h {
            // send never takes more than it was given
            rt_fatal(70);
            return 0;
        }
        np_oh[i] = h + r;
        np_oprog[i] = now;
        np_b3_sent(i, r);
        s = s + 1;
    }
    if s == 64 && np_oh[i] < np_ot[i] {
        // the old loop's fuel ran out
        rt_fatal(70);
        return 0;
    }
    if np_oh[i] == np_ot[i] {
        np_oh[i] = 0;
        np_ot[i] = 0;
    }
    return 0;
}

// TL_NETPROF on: the clock's cost (n calls), and the start of wall_us.
fn np_pf_start() -> u64 {
    np_pf_on = 1;
    let a = sk_now_us();
    let k = 0;
    while k < 4096 fuel 4096 {
        sk_now_us();
        k = k + 1;
    }
    let b = sk_now_us();
    np_pf_cns = wmul(wsub(b, a), 1000) / 4096;
    np_pf_t0 = b;
    return np_pf_cns;
}

// Adds the time since t0 to exclusive bucket b; the time now.
fn np_pf_add(b: u64, t0: u64) -> u64 {
    let t1 = sk_now_us();
    if b >= NP_PF_NB {
        return t1;
    }
    let d = wsub(t1, t0);
    np_pf_us[b] = wadd(np_pf_us[b], d);
    np_pf_n[b] = wadd(np_pf_n[b], 1);
    np_pf_leaf = wadd(np_pf_leaf, d);
    return t1;
}

// Opens inclusive bucket b: 1 opened (pass it to np_pf_ie), 0 when off or
// another one is open. One marked (np_pf_mark) closes at its mark first.
fn np_pf_ib(b: u64) -> u64 {
    if np_pf_on == 0 || b >= NP_PF_NB {
        return 0;
    }
    if np_pf_in != 0 {
        if np_pf_mk == 0 {
            return 0;
        }
        np_pf_iend(np_pf_in - 1, np_pf_mk, np_pf_mkl);
    }
    np_pf_in = b + 1;
    np_pf_mk = 0;
    np_pf_il0 = np_pf_leaf;
    np_pf_it0 = sk_now_us();
    return 1;
}

// Closes the open bucket b at time t1, np_pf_leaf l1 then.
fn np_pf_iend(b: u64, t1: u64, l1: u64) -> u64 {
    np_pf_in = 0;
    np_pf_mk = 0;
    if b >= NP_PF_NB {
        return 0;
    }
    np_pf_us[b] = wadd(np_pf_us[b], wsub(t1, np_pf_it0));
    np_pf_n[b] = wadd(np_pf_n[b], 1);
    np_pf_il[b] = wadd(np_pf_il[b], wsub(l1, np_pf_il0));
    return 0;
}

// Closes b if np_pf_ib(b) returned k = 1.
fn np_pf_ie(k: u64, b: u64) -> u64 {
    if k == 0 || np_pf_in != wadd(b, 1) {
        return 0;
    }
    return np_pf_iend(b, sk_now_us(), np_pf_leaf);
}

// Closes b if it is open, whoever opened it (NP_PF_CH3R: drivers/sx_validator.tl
// opens it, node/val_glue.tl node_block closes it).
fn np_pf_iclose(b: u64) -> u64 {
    if np_pf_in == 0 || np_pf_in != wadd(b, 1) {
        return 0;
    }
    return np_pf_iend(b, sk_now_us(), np_pf_leaf);
}

// Where the open bucket ends if nobody closes it before np_pf_iclose_mk
// (drivers/sx_validator.tl vd_on_block, before sx_on_block), or before
// another opens (np_pf_ib).
fn np_pf_mark() -> u64 {
    if np_pf_in != 0 {
        np_pf_mk = sk_now_us();
        np_pf_mkl = np_pf_leaf;
    }
    return 0;
}

fn np_pf_iclose_mk(b: u64) -> u64 {
    if np_pf_in == 0 || np_pf_in != wadd(b, 1) {
        return 0;
    }
    if np_pf_mk != 0 {
        return np_pf_iend(b, np_pf_mk, np_pf_mkl);
    }
    return np_pf_iend(b, sk_now_us(), np_pf_leaf);
}

// n message bytes out on channel ch to c members.
fn np_pf_bout(ch: u64, n: u64, c: u64) -> u64 {
    let j = ch;
    if j > 7 {
        j = 7;
    }
    np_pf_bo[j] = wadd(np_pf_bo[j], wmul(n, c));
    return 0;
}

// Seal plaintext m (mn bytes) to member i and start writing it; 1 queued.
// Budget: today's static bound, ratchets down (np_seal_at and the queue's compaction).
@insns(8032446184)
fn np_send_framed(i: u64, m: u64, mn: u64) -> u64 {
    if i >= np_n || np_fd[i] == U64_ALL {
        return 0;
    }
    let now = sk_now_ms();
    let need = mem_add(mn, 32);
    // np_oh[i] <= np_ot[i] <= NP_OCAP always
    let t = np_ot[i];
    let h = np_oh[i];
    if t > NP_OCAP || h > t {
        rt_fatal(70);
        return 0;
    }
    let used = t - h;
    // used + need > NP_OCAP (halting where that sum overflowed); mn >
    // NP_OCAP is the same case (need = mn + 32), for np_enqueue's @pre
    mem_add(used, need);
    if mn > NP_OCAP || need > NP_OCAP - used {
        np_qdrops = mem_inc(np_qdrops);
        if now > mem_add(np_oprog[i], NP_STUCK_MS) {
            np_drop(i);
        }
        return 0;
    }
    if h == t {
        np_oh[i] = 0;
        np_ot[i] = 0;
        np_oprog[i] = now;
        return np_enqueue(i, m, mn, need, 0, 0, now);
    }
    return np_enqueue(i, m, mn, need, h, t, now);
}

// np_send_framed with member i's queued bytes at h..t: moves them to the
// buffer's start when need bytes do not fit after them, then seals.
@pre(i < NP_MAX && h <= t && t <= NP_OCAP && mn <= NP_OCAP) fn np_enqueue(i: u64, m: u64, mn: u64, need: u64, h: u64, t: u64, now: u64) -> u64 {
    if need > NP_OCAP - t {
        let ob = np_g_ob(i);
        let k = t - h;
        let j = 0;
        while j < k fuel NP_OCAP {
            let s = h + j;
            if s >= NP_OCAP {
                rt_fatal(70);
                return 0;
            }
            mem_st8(ob, NP_OCAP, j, mem_ld8(ob, NP_OCAP, s) & 255);
            j = j + 1;
        }
        np_oh[i] = 0;
        np_ot[i] = k;
        return np_seal_at(i, m, mn, k, now);
    }
    return np_seal_at_x(i, m, mn, t, now);
}

// np_enqueue where nothing moved: TL_NETPROF's timed copy when on. The
// compaction's loop outweighs its few more instructions, so np_send_framed's
// @insns bound is the same (a seal after a compaction is not timed: np_sent
// less NP_PF_SEAL's calls counts those).
@pre(i < NP_MAX && t <= NP_OCAP && mn <= NP_OCAP) fn np_seal_at_x(i: u64, m: u64, mn: u64, t: u64, now: u64) -> u64 {
    if np_pf_on == 1 {
        return np_seal_at_p(i, m, mn, t, now);
    }
    return np_seal_at(i, m, mn, t, now);
}

// Budget: today's static bound, ratchets down (ns_seal and one flush).
@insns(7560848927)
@pre(i < NP_MAX && t <= NP_OCAP && mn <= NP_OCAP) fn np_seal_at(i: u64, m: u64, mn: u64, t: u64, now: u64) -> u64 {
    if t > NP_OSEAL {
        // never: need (mn + 32) bytes were free after t
        rt_fatal(70);
        return 0;
    }
    let z = ns_seal(np_g_c(i), m, mn, np_g_ob(i) + t);
    if z > NP_OCAP - t {
        // never: need (mn + 32) bytes were free
        rt_fatal(70);
        return 0;
    }
    np_ot[i] = t + z;
    np_sent = mem_inc(np_sent);
    np_flush(i, now);
    return 1;
}

// np_seal_at with its seal (NP_PF_SEAL) and its writes (NP_PF_WR) timed:
// TL_NETPROF's copy (np_enqueue).
@pre(i < NP_MAX && t <= NP_OCAP && mn <= NP_OCAP) fn np_seal_at_p(i: u64, m: u64, mn: u64, t: u64, now: u64) -> u64 {
    if t > NP_OSEAL {
        // never: need (mn + 32) bytes were free after t
        rt_fatal(70);
        return 0;
    }
    let t0 = sk_now_us();
    let z = ns_seal(np_g_c(i), m, mn, np_g_ob(i) + t);
    let t1 = np_pf_add(NP_PF_SEAL, t0);
    if z > NP_OCAP - t {
        // never: need (mn + 32) bytes were free
        rt_fatal(70);
        return 0;
    }
    np_ot[i] = t + z;
    np_sent = mem_inc(np_sent);
    np_flush(i, now);
    np_pf_add(NP_PF_WR, t1);
    return 1;
}

fn np_ping_all(now: u64) -> u64 {
    if now < mem_add(np_lping, NP_PING) {
        return 0;
    }
    np_lping = now;
    let i = 0;
    while i < np_n fuel NP_MAX {
        if np_fd[i] != U64_ALL {
            np_send_framed(i, npv_out, pp_ping(np_g_out()));
        }
        i = i + 1;
    }
    return 0;
}

@pre(k < 25 && ev < 256) fn np_put_pfd(k: u64, fd: u64, ev: u64) -> u64 {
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
@pre(i < NP_MAX) fn np_rlen(i: u64) -> u64 {
    let rn = np_rn[i];
    if rn > NP_RCAP {
        // np_rn[i] <= NP_RCAP always
        rt_fatal(70);
        return 0;
    }
    let fl = ns_v0_len(np_g_rb(i), rn);
    if fl == NS_FAIL {
        if np_rn[i] < 5 {
            return NS_FAIL;
        }
        fl = 0;
    }
    if fl < 16 || fl > NP_CAP + 16 {
        np_bad = mem_inc(np_bad);
        np_drop(i);
        return 0;
    }
    return fl;
}

// The bytes of a record whose frame is fl (np_rlen's, 16..NP_CAP + 16).
fn np_total(fl: u64) -> u64 {
    if fl > NP_CAP + 16 {
        // never: np_rlen dropped such a header
        rt_fatal(70);
        return 0;
    }
    return ns_vlen + fl;
}

// pp_mux over the first mlen bytes of the span (mb, mbn).
@span(mb, mbn) fn np_mux_at(mb: u64, mbn: u64, mlen: u64) -> u64 {
    if mlen > mbn {
        rt_fatal(70);
        return 0;
    }
    return pp_mux(mb, mlen);
}

// pp_mux over the len bytes at b + off (np_msg) inside b's span of bn.
@span(mb, mbn) fn np_mux(mb: u64, mbn: u64, moff: u64, mlen: u64) -> u64 {
    if moff > mbn {
        rt_fatal(70);
        return 0;
    }
    return np_mux_at(mb + moff, mbn - moff, mlen);
}

// Bytes from member i: 1 when a whole record made a data message (np_*),
// 0 otherwise (more to come, a ping, or nothing usable).
@pre(i < NP_MAX) fn np_read(i: u64) -> u64 {
    let b = np_rb[i];
    // the V0 header is a varint of at most 5 bytes and a record has at
    // least 17, so 5 bytes never reach into the next record
    let total = 5;
    let fl = np_rlen(i);
    if fl == 0 {
        return 0;
    }
    if fl != NS_FAIL {
        total = np_total(fl);
    }
    let rn = np_rn[i];
    if rn > total || total > NP_RCAP || rn > NP_RCAP {
        // the old total - np_rn[i] underflowed (trapped); total is at
        // most 5 + NP_CAP + 16 < NP_RCAP
        rt_fatal(70);
        return 0;
    }
    let tr = 0;
    if np_pf_on == 1 {
        tr = sk_now_us();
    }
    let r = np_rd(np_fd[i], mem_at(b, NP_RCAP, rn), total - rn);
    if np_pf_on == 1 {
        np_pf_add(NP_PF_RD, tr);
    }
    if r == U64_ALL {
        np_drop(i);
        return 0;
    }
    if r > total - rn {
        // recv never returns more than it was asked for
        rt_fatal(70);
        return 0;
    }
    if rn == 0 && r > 0 {
        np_rfirst[i] = sk_now_us();
    }
    np_rn[i] = rn + r;
    if fl == NS_FAIL {
        fl = np_rlen(i);
        if fl == 0 || fl == NS_FAIL {
            return 0;
        }
        total = np_total(fl);
    }
    if np_rn[i] < total {
        return 0;
    }
    np_rn[i] = 0;
    if fl > NP_CAP + 16 {
        // never: np_rlen dropped such a header (ns_open1's @pre)
        rt_fatal(70);
        return 0;
    }
    let to = 0;
    if np_pf_on == 1 {
        to = sk_now_us();
    }
    let n = ns_open1(np_g_c(i), mem_at(b, NP_RCAP, ns_vlen), fl, np_buf);
    if np_pf_on == 1 {
        np_pf_add(NP_PF_OPEN, to);
    }
    if n == NS_FAIL {
        np_bad = mem_inc(np_bad);
        np_drop(i);
        return 0;
    }
    if n > NP_RCAP {
        // never: a record's plaintext is at most NP_CAP bytes
        rt_fatal(70);
        return 0;
    }
    if pp_decode(np_g_buf(), n, NP_CAP) == 0 {
        np_bad = mem_inc(np_bad);
        return 0;
    }
    if pp_kind == 1 {
        np_pings = mem_inc(np_pings);
        return 0;
    }
    np_from = i;
    np_ch = pp_ch;
    if pp_ch == 3 {
        np_rx3_first = np_rfirst[i];
        np_rx3_done = sk_now_us();
    }
    np_msg = mem_add(np_buf, pp_off);
    np_len = pp_len;
    np_epoch = 0;
    if np_ch <= 2 || np_ch == 5 {
        if np_mux(np_g_buf(), NP_RCAP, pp_off, np_len) == 0 {
            np_bad = mem_inc(np_bad);
            return 0;
        }
        np_epoch = pp_sub;
        np_msg = mem_add(np_msg, pp_off);
        np_len = pp_len;
    }
    np_msgs = mem_inc(np_msgs);
    if np_pf_on == 1 {
        let j = np_ch;
        if j > 7 {
            j = 7;
        }
        np_pf_bi[j] = wadd(np_pf_bi[j], np_len);
    }
    return 1;
}

@blocks(wait) @trusted("poll(2) on np_pfd's first k entries") fn np_pollfds(k: u64, wait: u64) -> u64 {
    return syscall6(SK_POLL, bufaddr(np_pfd), k, wait, 0, 0, 0);
}

@blocks(ms) fn np_poll(ms: u64) -> u64 {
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
            if k >= 25 {
                // the old np_pidx[k] was out of bounds (trapped)
                rt_fatal(70);
                return 0;
            }
            // POLLIN, and POLLOUT while bytes wait to go out
            if np_ot[i] > np_oh[i] {
                np_put_pfd(k, np_fd[i], 5);
            } else {
                np_put_pfd(k, np_fd[i], 1);
            }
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
            if k >= 25 {
                // the old np_pidx[k] was out of bounds (trapped)
                rt_fatal(70);
                return 0;
            }
            np_put_pfd(k, np_hfd[p], 1);
            np_pidx[k] = NP_MAX + p;
            k = k + 1;
            let dl = np_hdl[p];
            if dl <= now {
                wait = 0;
            } else if dl - now < wait {
                wait = dl - now;
            }
        }
        p = p + 1;
    }
    // xe's intake (node/rpc_fw.tl fw_map): the front workers' eventfd,
    // written when they publish records, so admission's drain runs at once
    if np_xfd != 0 && k < 25 {
        np_put_pfd(k, wsub(np_xfd, 1), 1);
        np_pidx[k] = U64_ALL - 1;
        k = k + 1;
    }
    if k == 0 {
        sk_sleep_ms(ms);
        return 0;
    }
    let tp = 0;
    if np_pf_on == 1 {
        tp = sk_now_us();
    }
    let r = np_pollfds(k, wait);
    if np_pf_on == 1 {
        np_pf_add(NP_PF_POLL, tp);
    }
    if sk_bad(r) || r == 0 {
        return 0;
    }
    now = sk_now_ms();
    if k > 25 {
        // never: every entry was checked against np_pidx's 25
        rt_fatal(70);
        return 0;
    }
    let q = 0;
    while q < k fuel 25 {
        let rev = np_pfd[8 * q + 6];
        if rev != 0 {
            let x = np_pidx[q];
            if x == U64_ALL - 1 {
                np_xdrain();
            } else if x == U64_ALL {
                np_accept();
            } else if x >= NP_MAX {
                let hp = x - NP_MAX;
                if hp >= NP_PEND {
                    // never: np_pidx holds members and pending slots
                    rt_fatal(70);
                    return 0;
                }
                if np_hfd[hp] != U64_ALL {
                    np_hstep(hp);
                }
            } else {
                if np_fd[x] != U64_ALL && (rev & 4) != 0 {
                    if np_pf_on == 1 {
                        let tw = sk_now_us();
                        np_flush(x, now);
                        np_pf_add(NP_PF_WR, tw);
                    } else {
                        np_flush(x, now);
                    }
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
var np_xfd: u64;              // an eventfd + 1 np_poll also waits on (0: none)
var np_xbuf: [u8; 8];

// Drains np_xfd's count (read(2) of its 8 bytes into np_xbuf): a net seam.
fn np_xdrain() -> u64 {
    syscall6(0, wsub(np_xfd, 1), bufaddr(np_xbuf), 8, 0, 0, 0);
    return 0;
}

// Allocated by npv_init, so the send paths a @run handler reaches never
// allocate.
@trusted("np_tx is 0 or the NP_CAP + 64-byte mem_alloc8 block npv_init made (its only assignment); halts on 0") @span(return, NP_RCAP) fn np_txbuf() -> u64 {
    if np_tx == 0 {
        rt_fatal(70);
        return 0;
    }
    return np_tx;
}

// The lookup Data message for (ch, epoch, msg) into np_txbuf(): its length,
// 0 when it would not fit a record.
@span(msg, n) fn np_build(ch: u64, epoch: u64, msg: u64, n: u64) -> u64 {
    if n > NP_CAP - 32 {
        return 0;
    }
    let p = np_g_out();
    let k = 0;
    if ch <= 2 || ch == 5 {
        k = pp_put_varint(p, epoch);
    }
    if k > 10 {
        // never: a u64 varint is at most 10 bytes
        rt_fatal(70);
        return 0;
    }
    pp_cpy(mem_sl(p, NP_RCAP, k, n), n, msg, n);
    return pp_data_s(np_txbuf(), NP_RCAP, ch, p, k + n);
}

// np_send without TL_NETPROF's timing and bytes: node/val_glue.tl
// vg_gossip_send's loop over its named peers, whose @insns budget has no
// room for them.
@span(msg, n) fn np_send0(i: u64, ch: u64, epoch: u64, msg: u64, n: u64) -> u64 {
    let mn = np_build(ch, epoch, msg, n);
    if mn == 0 {
        return 0;
    }
    return np_send_framed(i, np_txbuf(), mn);
}

@span(msg, n) fn np_send(i: u64, ch: u64, epoch: u64, msg: u64, n: u64) -> u64 {
    if np_pf_on == 0 {
        return np_send0(i, ch, epoch, msg, n);
    }
    let tf = sk_now_us();
    let mn = np_build(ch, epoch, msg, n);
    np_pf_add(NP_PF_FRAME, tf);
    if mn == 0 {
        return 0;
    }
    let s = np_send_framed(i, np_txbuf(), mn);
    np_pf_bout(ch, n, s);
    return s;
}

@span(msg, n) fn np_bcast(ch: u64, epoch: u64, msg: u64, n: u64) -> u64 {
    return np_bcast_skip(ch, epoch, msg, n, 0);
}

// np_bcast to every member whose bit (1 << index) is clear in skip.
@span(msg, n) fn np_bcast_skip(ch: u64, epoch: u64, msg: u64, n: u64, skip: u64) -> u64 {
    let tf = 0;
    if np_pf_on == 1 {
        tf = sk_now_us();
    }
    let mn = np_build(ch, epoch, msg, n);
    if np_pf_on == 1 {
        np_pf_add(NP_PF_FRAME, tf);
    }
    if mn == 0 {
        return 0;
    }
    let c = 0;
    let i = 0;
    while i < np_n fuel NP_MAX {
        if i != np_me && (i >= 64 || ((skip >> i) & 1) == 0) {
            let ahead = 0;
            if ch == 3 && i < NP_MAX {
                let qt = np_ot[i];
                let qh = np_oh[i];
                if qt >= qh {
                    ahead = qt - qh;
                }
            }
            let sent = np_send_framed(i, np_txbuf(), mn);
            if ch == 3 && sent == 1 && i < NP_MAX {
                np_b3_queued(i, ahead);
            }
            c = mem_add(c, sent);
        }
        i = i + 1;
    }
    if np_pf_on == 1 {
        np_pf_bout(ch, n, c);
    }
    return c;
}

fn np_connected() -> u64 {
    let c = 0;
    let i = 0;
    while i < np_n fuel NP_MAX {
        if np_fd[i] != U64_ALL {
            c = mem_inc(c);
        }
        i = i + 1;
    }
    return c;
}


@deterministic;
