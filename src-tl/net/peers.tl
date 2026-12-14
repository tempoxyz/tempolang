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
// Memory is fixed: npv_init maps every member's receive and outbound
// buffer once, NP_MAX of each, in one shared mapping (os_shm, with the
// senders' ring and this process's scratch slot: np_buf, npv_out, np_tx),
// and np_static (and node/val_glue.tl vg_nsend, the slot) faults them in at
// start, so nothing is allocated or first faulted per connection, message
// or block, and a fork of this process after start-up (a speculative build,
// the mempool process) leaves none of their pages copy-on-write: a private
// page written after a fork takes a fault, a shared one does not.
//   Outbound buffers are circular: a record that does not fit after the
//   queued bytes goes to the buffer's start when it fits below them
//   (np_ow marks the wrap), so queued bytes never move.
//   TL_NSEND (np_nq_start, "the sender" below): cloned processes seal and
//   write every member's records; this loop only frames each message once
//   into a shared ring and reads.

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
// a record's bytes past its plaintext, at most: V1's 20-byte sealed
// header and the tag (V0: a varint of at most 5 bytes and the tag)
const NP_RECX = 36;
// the least outbound capacity a member may have (np_ocap_for): a largest
// record (NP_CAP + NP_RECX), a page up
const NP_OFLOOR = 16781312;
// the shared map (os_shm): the senders' header and ring (NQ_SHB bytes),
// then NP_MAX outbound buffers of NP_OCAP (NP_OALL) at NP_OOFF, then NP_MAX
// receive buffers of NP_RCAP (NP_RALL) at NP_ROFF, then, at the next page
// (NP_XOFF), the consensus process's scratch slot (NP_XALL): np_buf,
// npv_out and np_tx, NP_RCAP each, a page apart (NP_XSTEP: NP_RCAP a page
// up). Only that process writes the slot: the senders seal from the ring
// into their members' outbound buffers and never frame, open or build.
const NP_OALL = 269484032;
const NP_RALL = 268436480;
const NP_OOFF = 67117056;
const NP_ROFF = 336601088;
const NP_XOFF = 605040640;
const NP_XSTEP = 16781312;
const NP_XALL = 50343936;
// then, at NR_OFF (the old end), the receivers' control slots and rings
// (TL_NRECV, "the receiver" below): NR_BOFF - NR_OFF + NR_MAX * NR_STEP
const NP_SHALL = 856875008;
const NP_EAGAIN = 18446744073709551605;
const NP_EINTR = 18446744073709551612;
// MSG_DONTWAIT, MSG_DONTWAIT | MSG_NOSIGNAL
const NP_DW = 64;
const NP_DWNS = 16448;

var np_fd: [u64; NP_MAX];
var np_c: [u64; NP_MAX];
var np_rn: [u64; NP_MAX];
// member i's queued bytes in its outbound buffer: [np_oh, np_ot), or,
// wrapped (np_ow != 0), [np_oh, np_ow) then [0, np_ot)
var np_oh: [u64; NP_MAX];
var np_ot: [u64; NP_MAX];
var np_ow: [u64; NP_MAX];
var np_ocap: u64;             // each outbound buffer's capacity in use (np_static; NP_OCAP by default)
var np_owraps: u64;           // records sealed at a buffer's start, bytes still queued at its end
var np_oprog: [u64; NP_MAX];
var np_keys: u64;
// The world seam of the peer sockets (tl0c/det.tl).
world peers { net: np_connect, np_nodelay, np_nonblock, np_peername, np_pollfds, np_recv, np_sendto, np_xdrain, nq_kick, nq_drain, nr_kick, nr_drain; spawn: np_qsys; }

@range(16) var np_n: u64;
var np_me: u64;
@span(32) var np_sk: u64;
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
// A pending slot's handshake stage: Key (the dialer's key), Syn, Ack; a
// slot taken for a new connection starts at Key (np_hadd).
machine NpHs {
    Key, Syn = 1, Ack = 2;
    Key -> Syn;
    Syn -> Ack;
    * -> Key;
}
var np_hst: [NpHs; NP_PEND];
var np_hn: [u64; NP_PEND];
var np_hdl: [u64; NP_PEND];
var np_hc: u64;
var np_hb: u64;
var np_hsa: [u8; 320];

var np_from: u64;
var np_ch: u64;
// The driver's turn (drivers/sx_validator.tl): 1 when it handled a message
// and fewer than VD_BURST in a row, so node_idle's streamed verify
// (node/val_glue.tl vg_sv_idle) yields to the next one; else 0.
enum NpHot {
    Off,
    On,
}
var np_hot: NpHot;
var np_epoch: Epoch;
var np_msg: u64;
var np_len: Len;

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
//     NP_PF_ENQ    TL_NSEND: nq_build, a data message framed straight into
//                  the sender's ring (its one copy, for every member it
//                  goes to); the sender's own seal and wr buckets are its
//                  copies' NP_PF_SEAL and NP_PF_WR (np_nq_stat)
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
const NP_PF_ENQ = 11;
const NP_PF_NB = 12;
var np_pf_on: u64;
var np_pf_us: [u64; 12];
var np_pf_n: [u64; 12];
var np_pf_il: [u64; 12];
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
var np_pf_frd: u64;            // minor faults over np_poll's np_read calls (this process)
var np_pf_fsl: u64;            // a sender's minor faults over its batches (nq_one's seals; np_nq_stat 16 sums them)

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
    // every member's buffers, the senders' ring and this process's scratch
    // slot: mapped once, faulted in by np_static (and each sender,
    // np_nq_start; the slot, node/val_glue.tl vg_nsend)
    if np_sh == 0 {
        np_sh = os_shm(NP_SHALL, 0, 70);
    }
    if np_tx == 0 {
        np_buf = np_xsl(0);
        npv_out = np_xsl(1);
        np_tx = np_xsl(2);
    }
    if np_ocap == 0 {
        np_ocap = NP_OCAP;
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
        np_ow[i] = 0;
        i = i + 1;
    }
    i = 0;
    while i < NP_PEND fuel NP_PEND {
        np_hfd[i] = U64_ALL;
        i = i + 1;
    }
    if np_hc == 0 {
        np_hc = mem_alloc8(NP_HCB);
        np_hb = mem_alloc8(NP_HBB);
    }
    return 0;
}

// Buffer k of the scratch slot (0 np_buf, 1 npv_out, 2 np_tx: npv_init's
// only assignments of them).
@span(return, NP_RCAP) @pre(k < 3) fn np_xsl(k: u64) -> u64 {
    return mem_sl(np_qsh(), NP_SHALL, NP_XOFF + k * NP_XSTEP, NP_RCAP);
}

// The whole scratch slot, for its pre-fault at start (node/val_glue.tl
// vg_nsend: node/hex.tl nd_prefault, in this process, before any fork).
@span(return, NP_XALL) fn np_xslot() -> u64 {
    return mem_sl(np_qsh(), NP_SHALL, NP_XOFF, NP_XALL);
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

// Member i's receive and outbound buffers: slices of the shared map
// (npv_init's os_shm).
@span(return, NP_RCAP) @pre(i < NP_MAX) fn np_g_rb(i: u64) -> u64 {
    return mem_sl(np_qsh(), NP_SHALL, NP_ROFF + i * NP_RCAP, NP_RCAP);
}

@span(return, NP_OCAP) @pre(i < NP_MAX) fn np_g_ob(i: u64) -> u64 {
    return mem_sl(np_qsh(), NP_SHALL, NP_OOFF + i * NP_OCAP, NP_OCAP);
}

// The pages of the n bytes at off in the shared map made present in this
// process (a fork or clone copies no page tables of a shared mapping):
// each page written (w = 1, a 0 byte: only before anything uses them) or
// read (w = 0). The bytes read, xored.
fn np_touch(off: Off, n: u64, w: u64) -> u64 {
    let b = mem_sl(np_qsh(), NP_SHALL, off, n);
    let x = 0;
    let p = 0;
    while p < n fuel 147715 {
        if w == 1 {
            mem_st8(b, n, p, 0);
        } else {
            x = x ^ mem_ld8(b, n, p);
        }
        p = p + 4096;
    }
    return x;
}

// The outbound capacity per member under a memory limit of mx bytes (0:
// none; node/val_glue.tl passes lib/layout.tl's memory): NP_OCAP while the
// network's prefaulted buffers (the ring, NP_MAX receive and NP_MAX
// outbound buffers) take at most half of mx, else the most that keeps
// them there, in whole pages and at least NP_OFLOOR; 0 when even that
// does not fit.
fn np_ocap_for(mx: u64) -> u64 {
    if mx == 0 {
        return NP_OCAP;
    }
    let q = mx / 2;
    let fixed = NQ_SHB + NP_RALL;
    if q <= fixed {
        return 0;
    }
    let per = (q - fixed) / NP_MAX / 4096 * 4096;
    if per >= NP_OCAP {
        return NP_OCAP;
    }
    if per < NP_OFLOOR {
        return 0;
    }
    return per;
}

// Start-up (node/val_glue.tl node_start, before np_nq_start): cap bytes
// of outbound buffer per member (np_ocap_for's), and every member's
// receive buffer faulted in now, so no record read pays a first fault; 1,
// 0 when cap is outside NP_OFLOOR..NP_OCAP.
fn np_static(cap: u64) -> u64 {
    if cap < NP_OFLOOR || cap > NP_OCAP {
        return 0;
    }
    np_ocap = cap;
    np_touch(NP_ROFF, NP_RALL, 1);
    return 1;
}

// np_static without faulting anything in (a node with no other member):
// cap set, 1; 0 when cap is outside NP_OFLOOR..NP_OCAP.
fn np_cap_set(cap: u64) -> u64 {
    if cap < NP_OFLOOR || cap > NP_OCAP {
        return 0;
    }
    np_ocap = cap;
    return 1;
}

// Start-up without senders (this process seals): every member's outbound
// buffer faulted in now.
fn np_static_ob() -> u64 {
    let c = np_ocap;
    if c > NP_OCAP {
        // np_static and np_cap_set set no other: nothing faulted in
        return 0;
    }
    let i = 0;
    while i < NP_MAX fuel NP_MAX {
        np_touch(NP_OOFF + i * NP_OCAP, c, 1);
        i = i + 1;
    }
    return 0;
}

@span(return, NP_HCB) fn np_g_hc() -> u64 {
    if np_hc == 0 {
        exit(70);
    }
    return np_hc;
}

@span(return, NP_HBB) fn np_g_hb() -> u64 {
    if np_hb == 0 {
        exit(70);
    }
    return np_hb;
}

@span(return, NP_RCAP) fn np_g_buf() -> u64 {
    if np_buf == 0 {
        exit(70);
    }
    return np_buf;
}

// The message np_poll returned (np_msg), its first n bytes as a span: in
// the receive scratch (np_buf), or with TL_NRECV in its receiver's ring
// entry (halts when it is in neither).
@span(return, n) fn np_msg_sl(n: u64) -> u64 {
    if np_rcur != 0 {
        return mem_sl(np_qsh(), NP_SHALL, wsub(np_msg, np_qsh()), n);
    }
    return mem_sl(np_g_buf(), NP_RCAP, wsub(np_msg, np_buf), n);
}

@span(return, NP_RCAP) fn np_g_out() -> u64 {
    if npv_out == 0 {
        exit(70);
    }
    return npv_out;
}

@span(return, 32) fn np_g_sk() -> u64 {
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
    np_drop_rx(i);
    ns_copy(np_g_c(i), c, NS_BYTES);
    np_fd[i] = fd;
    np_oprog[i] = sk_now_ms();
    // TL_NSEND: the connection's send direction goes to the sender (this
    // process seals nothing on it again)
    if np_nq == 1 {
        nq_take_ent(i);
    }
    // TL_NRECV: and its receive direction to the receiver
    np_rn[i] = 0;
    if np_nr == 1 {
        nr_take(i);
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
    if hr != NsErr.None {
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
    if np_nq == 2 {
        return nq_cgone(i);
    }
    if np_fd[i] != U64_ALL {
        // TL_NSEND: the sender closes it, after the records queued before
        // (so no later socket reuses the number while it still writes)
        if np_nq == 0 || nq_drop_ent(i) == 0 {
            sys_close(np_fd[i]);
        }
        np_fd[i] = U64_ALL;
        np_drops = mem_inc(np_drops);
    }
    np_rn[i] = 0;
    np_oh[i] = 0;
    np_ot[i] = 0;
    np_ow[i] = 0;
    return 0;
}

// np_drop where TL_NRECV may run (np_take, nq_reap): member i's receiver
// stops reading the socket first (nr_drop waits for its ack; when it never
// comes the receivers are stopped and every member dropped).
@pre(i < NP_MAX) fn np_drop_rx(i: u64) -> u64 {
    if np_nr == 1 && np_fd[i] != U64_ALL {
        nr_drop(i);
    }
    return np_drop(i);
}

// recv / send without blocking: the bytes moved, 0 when the socket has
// none / takes none now, U64_ALL when the peer closed or failed.
// recvfrom(2) MSG_DONTWAIT into the caller's buffer buf..buf+n.
@span(buf, n) fn np_recv(fd: u64, buf: u64, n: u64) -> u64 {
    return syscall6(45, fd, buf, n, NP_DW, 0, 0);
}

// sendto(2) MSG_DONTWAIT | MSG_NOSIGNAL from the caller's buffer buf..buf+n.
@span(buf, n) fn np_sendto(fd: u64, buf: u64, n: u64) -> u64 {
    return syscall6(44, fd, buf, n, NP_DWNS, 0, 0);
}

@span(buf, n) fn np_rd(fd: u64, buf: u64, n: u64) -> u64 {
    let r = np_recv(fd, buf, n);
    if r == NP_EAGAIN || r == NP_EINTR {
        return 0;
    }
    if sk_bad(r) || r == 0 {
        return U64_ALL;
    }
    return r;
}

@span(buf, n) fn np_wr(fd: u64, buf: u64, n: u64) -> u64 {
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
var np_sa: [u8; 128];          // getpeername's address (the contract's 128 bytes; *np_salen asks for 16)
var np_salen: [u8; 8];
var np_ratelim: u64;

fn np_peername(fd: u64) -> u64 {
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
        // tok + d * NP_IPRATE, at most NP_IPBURST * 1000 (a gap so long
        // that it would overflow refills the bucket too)
        if d > (U64_ALL - tok) / NP_IPRATE || d >= NP_IPBURST * 1000 / NP_IPRATE {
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
            // never: p is a slot index here (refused: the connection closed)
            sys_close(fd);
            return 0;
        }
        np_hreject(p);
        np_evicts = mem_inc(np_evicts);
    }
    if p >= NP_PEND {
        // never: p is a slot index here (refused: the connection closed)
        sys_close(fd);
        return 0;
    }
    np_hfd[p] = fd;
    np_hst[p] = NpHs.Key;
    np_hn[p] = 0;
    np_hdl[p] = mem_add(now, NP_HS_MS);
    return 1;
}

// Byte off of pending slot p's frame buffer.
@pre(p < NP_PEND && off <= 160) fn np_hbuf(p: u64, off: Off) -> u64 {
    return mem_at(np_hb, NP_PEND * 160, 160 * p + off);
}

// Pending slot p's 160-byte frame buffer.
@span(return, 160) @pre(p < NP_PEND) fn np_hslot(p: u64) -> u64 {
    return np_g_hb() + 160 * p;
}

// The SynAck frame of the 136 bytes at sa, written after them in sa's 320.
@span(sa, 320) fn np_hframe(sa: u64) -> u64 {
    // ct-declassify: the SynAck (its confirmation included) goes on the wire
    return ns_frame_s(sa + NS_SYNACK, 320 - NS_SYNACK, sa, NS_SYNACK);
}

// Bytes for pending slot p: the next handshake step once its frame is
// complete; 1 when the connection became a member's.
@pre(p < NP_PEND) fn np_hstep(p: u64) -> u64 {
    let fd = np_hfd[p];
    // the frame size of the stage (each < 128: a one-byte varint)
    let want = 32;
    if np_hst[p] == NpHs.Syn {
        want = NS_SYN;
    }
    let w1 = want + 1;
    let h = np_hn[p];
    if h > w1 || w1 > 160 {
        // the old want + 1 - np_hn[p] underflowed (trapped); want + 1 fits
        // the slot's 160 bytes (refused: the handshake rejected)
        return np_hreject(p);
    }
    let hb = np_hslot(p);
    let r = np_rd(fd, hb + h, w1 - h);
    if r == U64_ALL {
        return np_hreject(p);
    }
    if r > w1 - h {
        // recv never returns more than it was asked for (refused: the
        // handshake rejected)
        return np_hreject(p);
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
    if np_hst[p] == NpHs.Key {
        // the bouncer: only committee members other than us go further
        let i = np_index(hs + 1);
        // np_index gives a member index (< np_n <= NP_MAX) or U64_ALL
        if i >= NP_MAX || i == np_me {
            return np_hreject(p);
        }
        ns_copy(c + NS_PEER, hs + 1, 32);
        np_hst[p] = NpHs.Syn;
        return 0;
    }
    if np_hst[p] == NpHs.Syn {
        // nc_init reads the clock after the Syn arrived, as commonware does
        // (it rewrites NS_PEER only in ns_listen_start, from the copy)
        let peer = hs + 128;
        ns_copy(peer, c + NS_PEER, 32);
        nc_init(c, 0, 0, np_g_sk());
        let sa = bufaddr(np_hsa);
        if ns_listen_start(c, np_ns, np_nsn, peer, hs + 1, np_hsa) != NsErr.None {
            return np_hreject(p);
        }
        let k = np_hframe(np_hsa);
        if k > 320 - NS_SYNACK {
            return np_hreject(p);
        }
        // a fresh socket's buffer takes the 138 bytes at once
        if np_wr(fd, sa + NS_SYNACK, k) != k {
            return np_hreject(p);
        }
        np_hst[p] = NpHs.Ack;
        return 0;
    }
    if ns_listen_end(c, hs + 1) != NsErr.None {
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
    np_b3_rem[i] = np_oused(i);
    np_b3_t0[i] = sk_now_us();
    return 0;
}

// Member i's queued bytes (np_oh, np_ot, np_ow), for the counters (np_b3_*)
// only: 0 for a queue np_send_framed and np_flush would refuse (they check
// the same order before they use one).
@pre(i < NP_MAX) fn np_oused(i: u64) -> u64 {
    let w = np_ow[i];
    let h = np_oh[i];
    let t = np_ot[i];
    if w == 0 {
        if h > t {
            return 0;
        }
        return t - h;
    }
    if h > w {
        return 0;
    }
    return mem_add(w - h, t);
}

// 1 when member i has bytes queued.
@pre(i < NP_MAX) fn np_oq(i: u64) -> u64 {
    return np_ow[i] != 0 || np_ot[i] > np_oh[i];
}

// Write what member i's socket takes now: the queued bytes up to the
// tail, or, wrapped, up to the wrap and then from the buffer's start.
@pre(i < NP_MAX) fn np_flush(i: u64, now: u64) -> u64 {
    if np_fd[i] == U64_ALL {
        return 0;
    }
    let s = 0;
    while s < 64 fuel 64 {
        let t = np_ot[i];
        let h = np_oh[i];
        let w = np_ow[i];
        let e = t;
        if w != 0 {
            e = w;
        }
        // np_oh[i] <= np_ot[i] (np_ow[i] when wrapped) <= NP_OCAP always
        // (refused otherwise: the member dropped)
        if e > NP_OCAP || t > NP_OCAP || h > e {
            np_drop(i);
            return 0;
        }
        if h == e {
            break;
        }
        let ob = np_g_ob(i);
        let r = np_wr(np_fd[i], ob + h, e - h);
        if r == U64_ALL {
            np_drop(i);
            return 0;
        }
        if r == 0 {
            return 0;
        }
        if r > e - h {
            // send never takes more than it was given (refused: the
            // member dropped)
            np_drop(i);
            return 0;
        }
        if w != 0 && r == e - h {
            // the bytes before the wrap are out: the rest is [0, t)
            np_oh[i] = 0;
            np_ow[i] = 0;
        } else {
            np_oh[i] = h + r;
        }
        np_oprog[i] = now;
        np_b3_sent(i, r);
        s = s + 1;
    }
    // after 64 writes with bytes still queued (the socket took each in
    // part), the rest goes at the next flush: the poll asks for POLLOUT
    // while np_oq (and a sender's loop flushes while it does)
    if np_ow[i] == 0 && np_oh[i] == np_ot[i] {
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
// It goes after the queued bytes, or, when it does not fit there, at the
// buffer's start below them (the buffer wraps: nothing queued moves), or
// is dropped (np_qdrops) when neither has room for mn + NP_RECX bytes.
// Budget: today's static bound, ratchets down (np_seal_at).
@insns(7065147782)
fn np_send_framed(i: u64, m: u64, mn: u64) -> u64 {
    if i >= np_n || np_fd[i] == U64_ALL {
        return 0;
    }
    let now = sk_now_ms();
    let need = mem_add(mn, NP_RECX);
    let cap = np_ocap;
    let t = np_ot[i];
    let h = np_oh[i];
    let w = np_ow[i];
    // h <= t unwrapped, t <= h <= w wrapped, all within the capacity
    // (refused otherwise: the member dropped, nothing queued)
    if cap > NP_OCAP || t > cap || w > cap || (w == 0 && h > t) || (w != 0 && (t > h || h > w)) {
        np_drop(i);
        return 0;
    }
    if w == 0 && h == t {
        np_oh[i] = 0;
        np_ot[i] = 0;
        np_oprog[i] = now;
        h = 0;
        t = 0;
    }
    // at: where the record goes (U64_ALL: nowhere); wrap: at the start
    let at = U64_ALL;
    let wrap = 0;
    if w == 0 {
        if mn <= cap && t <= cap && need <= cap - t {
            at = t;
        } else if need <= h {
            at = 0;
            wrap = 1;
        }
    } else {
        // wrapped: [h, w) then [0, t), so t <= h
        if t <= h && need <= h - t {
            at = t;
        }
    }
    if at > NP_OCAP || mn > NP_OCAP {
        np_qdrops = mem_inc(np_qdrops);
        if now > mem_add(np_oprog[i], NP_STUCK_MS) {
            np_qstuck = mem_inc(np_qstuck);
            np_drop(i);
        }
        return 0;
    }
    if wrap == 1 {
        np_ow[i] = t;
        np_ot[i] = 0;
        np_owraps = mem_inc(np_owraps);
    }
    return np_seal_at_x(i, m, mn, at, now);
}

// np_seal_at, or with TL_NETPROF its timed copy.
@pre(i < NP_MAX && t <= NP_OCAP && mn <= NP_OCAP) fn np_seal_at_x(i: u64, m: u64, mn: u64, t: u64, now: u64) -> u64 {
    if np_pf_on == 1 {
        return np_seal_at_p(i, m, mn, t, now);
    }
    return np_seal_at(i, m, mn, t, now);
}

// Budget: today's static bound, ratchets down (ns_seal and one flush).
@insns(7065147407)
@pre(i < NP_MAX && t <= NP_OCAP && mn <= NP_OCAP) fn np_seal_at(i: u64, m: u64, mn: u64, t: u64, now: u64) -> u64 {
    if t > NP_OSEAL {
        // never: need (mn + NP_RECX) bytes were free at t (refused:
        // nothing queued)
        return 0;
    }
    let z = ns_seal(np_g_c(i), m, mn, np_g_ob(i) + t);
    if z > NP_OCAP - t {
        // never: need (mn + NP_RECX) bytes were free (refused: the member
        // dropped, its sealing state already moved past this record)
        np_drop(i);
        return 0;
    }
    np_ot[i] = t + z;
    np_sent = mem_inc(np_sent);
    // the sender writes after its batch (nq_run), or a large record now
    if np_nq != 2 {
        np_flush(i, now);
    }
    return 1;
}

// np_seal_at with its seal (NP_PF_SEAL) and its writes (NP_PF_WR) timed:
// TL_NETPROF's copy (np_seal_at_x).
@pre(i < NP_MAX && t <= NP_OCAP && mn <= NP_OCAP) fn np_seal_at_p(i: u64, m: u64, mn: u64, t: u64, now: u64) -> u64 {
    if t > NP_OSEAL {
        // never: need (mn + NP_RECX) bytes were free at t (refused:
        // nothing queued)
        return 0;
    }
    let t0 = sk_now_us();
    let z = ns_seal(np_g_c(i), m, mn, np_g_ob(i) + t);
    let t1 = np_pf_add(NP_PF_SEAL, t0);
    if z > NP_OCAP - t {
        // never: need (mn + NP_RECX) bytes were free (refused: the member
        // dropped, its sealing state already moved past this record)
        np_drop(i);
        return 0;
    }
    np_ot[i] = t + z;
    np_sent = mem_inc(np_sent);
    if np_nq != 2 {
        np_flush(i, now);
        np_pf_add(NP_PF_WR, t1);
    }
    return 1;
}

fn np_ping_all(now: u64) -> u64 {
    if now < mem_add(np_lping, NP_PING) {
        return 0;
    }
    np_lping = now;
    if np_nr == 1 && nr_gone() == 1 {
        nr_fallback();
    }
    if np_nq == 1 {
        return nq_ping();
    }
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
        // np_rn[i] <= NP_RCAP always (refused otherwise: the member dropped)
        np_drop(i);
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

// The bytes of a record whose frame is fl (np_rlen's, 16..NP_CAP + 16);
// U64_ALL for a larger fl, which the callers' bound on total drops.
fn np_total(fl: u64) -> u64 {
    if fl > NP_CAP + 16 {
        // never: np_rlen dropped such a header
        return U64_ALL;
    }
    return ns_vlen + fl;
}

// pp_mux over the first mlen bytes of the span (mb, mbn).
@span(mb, mbn) fn np_mux_at(mb: u64, mbn: u64, mlen: u64) -> u64 {
    if mlen > mbn {
        // past the span: malformed, as pp_mux's 0
        return 0;
    }
    return pp_mux(mb, mlen);
}

// pp_mux over the len bytes at b + off (np_msg) inside b's span of bn.
@span(mb, mbn) fn np_mux(mb: u64, mbn: u64, moff: u64, mlen: u64) -> u64 {
    if moff > mbn {
        // past the span: malformed, as pp_mux's 0
        return 0;
    }
    return np_mux_at(mb + moff, mbn - moff, mlen);
}

// Bytes from member i: 1 when a whole record made a data message (np_*),
// 0 otherwise (more to come, a ping, or nothing usable).
@run(report) @input @pre(i < NP_MAX) fn np_read(i: u64) -> u64 {
    let b = np_g_rb(i);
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
        // most 5 + NP_CAP + 16 < NP_RCAP (refused: the member dropped)
        np_drop(i);
        return 0;
    }
    let tr = 0;
    if np_pf_on == 1 {
        tr = sk_now_us();
    }
    let r = np_rd(np_fd[i], b + rn, total - rn);
    if np_pf_on == 1 {
        np_pf_add(NP_PF_RD, tr);
    }
    if r == U64_ALL {
        np_drop(i);
        return 0;
    }
    if r > total - rn {
        // recv never returns more than it was asked for (refused: the
        // member dropped)
        np_drop(i);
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
        // never: np_rlen dropped such a header (ns_open1's @pre; refused:
        // the member dropped)
        np_drop(i);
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
        // never: a record's plaintext is at most NP_CAP bytes (refused:
        // the member dropped)
        np_bad = mem_inc(np_bad);
        np_drop(i);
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

// poll(2) on np_pfd's first k entries; -EINVAL for k above its 25 (its
// callers stop at 25).
@blocks(wait) @total fn np_pollfds(k: u64, wait: u64) -> u64 {
    if k > 25 {
        return wsub(0, 22);
    }
    return syscall6(SK_POLL, bufaddr(np_pfd), k, wait, 0, 0, 0);
}

@blocks(ms) fn np_poll(ms: Millis) -> u64 {
    let now = sk_now_ms();
    np_hxn = 0;
    if np_nq == 1 {
        nq_reap();
    }
    // TL_NRECV: the last message's entry given back, and the next message
    // straight from the receivers' rings
    // (NR_BURST in a row at most, then the sockets are polled once)
    if np_nr == 1 {
        nr_release();
        if np_nr == 1 && np_rburst < NR_BURST && nr_next() == 1 {
            np_rburst = mem_inc(np_rburst);
            return 1;
        }
        np_rburst = 0;
    }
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
                // the old np_pidx[k] was out of bounds (trapped); never:
                // 1 + NP_MAX + NP_PEND entries at most (refused: no message)
                return 0;
            }
            // POLLIN, and POLLOUT while bytes wait to go out (TL_NRECV:
            // POLLOUT only, or nothing; its receiver reads)
            if np_nr == 1 {
                if np_oq(i) == 1 {
                    np_put_pfd(k, np_fd[i], 4);
                    np_pidx[k] = i;
                    k = k + 1;
                }
            } else {
                if np_oq(i) == 1 {
                    np_put_pfd(k, np_fd[i], 5);
                } else {
                    np_put_pfd(k, np_fd[i], 1);
                }
                np_pidx[k] = i;
                k = k + 1;
            }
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
                // the old np_pidx[k] was out of bounds (trapped); never:
                // 1 + NP_MAX + NP_PEND entries at most (refused: no message)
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
    // TL_NRECV: the receivers' eventfd; no wait while an entry is there
    // (the sleep word stored, a fence, then the rings looked at: a publish
    // after that look kicks the eventfd)
    let rs = 0;
    if np_nr == 1 && k < 25 {
        np_put_pfd(k, wsub(np_rxfd, 1), 1);
        np_pidx[k] = U64_ALL - 2;
        k = k + 1;
        if wait > 0 {
            rs = 1;
            nr_csleep(1);
            mfence();
        }
        if nr_any() == 1 {
            wait = 0;
        }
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
    if rs == 1 {
        nr_csleep(0);
    }
    if sk_bad(r) || r == 0 {
        return nr_after();
    }
    now = sk_now_ms();
    if k > 25 {
        // never: every entry was checked against np_pidx's 25 (refused:
        // no message)
        return 0;
    }
    let q = 0;
    while q < k fuel 25 {
        let rev = np_pfd[8 * q + 6];
        if rev != 0 {
            let x = np_pidx[q];
            if x == U64_ALL - 1 {
                np_xdrain();
            } else if x == U64_ALL - 2 {
                nr_drain(np_rxfd);
            } else if x == U64_ALL {
                np_accept();
            } else if x >= NP_MAX {
                let hp = x - NP_MAX;
                if hp >= NP_PEND {
                    // never: np_pidx holds members and pending slots
                    // (refused: no message)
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
                // POLLIN, POLLERR, POLLHUP: the read tells (TL_NRECV: its
                // receiver's)
                if np_nr != 1 && np_fd[x] != U64_ALL && (rev & 25) != 0 {
                    let rd = 0;
                    if np_pf_on == 1 {
                        // TL_NETPROF: the read's minor faults (np_pf_frd)
                        let f0 = np_minflt();
                        rd = np_read(x);
                        np_pf_frd = wadd(np_pf_frd, wsub(np_minflt(), f0));
                    } else {
                        rd = np_read(x);
                    }
                    if rd == 1 {
                        return 1;
                    }
                }
            }
        }
        q = q + 1;
    }
    return nr_after();
}

// np_poll's end with TL_NRECV: a message from the receivers' rings, if one
// came while it polled (1), else 0.
fn nr_after() -> u64 {
    if np_nr == 1 && nr_next() == 1 {
        np_rburst = 1;
        return 1;
    }
    return 0;
}

// np_poll's sleep word in every receiver's header.
fn nr_csleep(v: u64) -> u64 {
    let r = 0;
    while r < np_rcn && r < NR_MAX fuel NR_MAX {
        nr_w(nr_hw(r, NR_CSLEEP), v);
        r = r + 1;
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
@span(return, NP_RCAP) fn np_txbuf() -> u64 {
    if np_tx == 0 {
        exit(70);
    }
    return np_tx;
}

// The lookup Data message for (ch, epoch, msg) into np_txbuf(): its length,
// 0 when it would not fit a record.
@span(msg, n) fn np_build(ch: u64, epoch: Epoch, msg: u64, n: u64) -> u64 {
    if n > NP_CAP - 32 {
        return 0;
    }
    let p = np_g_out();
    let k = 0;
    if ch <= 2 || ch == 5 {
        k = pp_put_varint(p, epoch);
    }
    if k > 10 {
        // never: a u64 varint is at most 10 bytes (refused: as one that
        // would not fit)
        return 0;
    }
    pp_cpy(mem_sl(p, NP_RCAP, k, n), n, msg, n);
    return pp_data_s(np_txbuf(), NP_RCAP, ch, p, k + n);
}

// np_send without TL_NETPROF's timing and bytes: node/val_glue.tl
// vg_gossip_send's loop over its named peers, whose @insns budget has no
// room for them.
@span(msg, n) fn np_send0(i: u64, ch: u64, epoch: u64, msg: u64, n: u64) -> u64 {
    if np_nq == 1 {
        return nq_send(i, ch, epoch, msg, n);
    }
    let mn = np_build(ch, epoch, msg, n);
    if mn == 0 {
        return 0;
    }
    return np_send_framed(i, np_txbuf(), mn);
}

@span(msg, n) fn np_send(i: u64, ch: u64, epoch: Epoch, msg: u64, n: u64) -> u64 {
    if np_pf_on == 0 {
        return np_send0(i, ch, epoch, msg, n);
    }
    if np_nq == 1 {
        let te = sk_now_us();
        let q = nq_send(i, ch, epoch, msg, n);
        np_pf_add(NP_PF_ENQ, te);
        np_pf_bout(ch, n, q);
        return q;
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
@span(msg, n) fn np_bcast_skip(ch: u64, epoch: Epoch, msg: u64, n: u64, skip: u64) -> u64 {
    if np_nq == 1 {
        return nq_bcast(ch, epoch, msg, n, skip);
    }
    // no member to send to (a lone validator, or all skipped): no frame.
    // A lone leader's own 8 MiB block was framed (copied) for nobody, on
    // the leader's thread between its proposal and its votes.
    let any = 0;
    let j = 0;
    while j < np_n && any == 0 fuel NP_MAX {
        if j != np_me && (j >= 64 || ((skip >> j) & 1) == 0) {
            any = 1;
        }
        j = j + 1;
    }
    if any == 0 {
        return 0;
    }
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
                ahead = np_oused(i);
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

// --- the sender (TL_NSEND) ---------------------------------------------------
//
// np_nq_start(n) clones n sender processes (clone(2) CLONE_FILES | SIGCHLD:
// one file table, so the sockets accepted and dialed later are theirs too;
// memory copy-on-write but for the shared map) that seal and write every
// member's records, so this loop never runs a member's send cipher or
// write(2): it frames each message once, into a single-producer byte ring
// in shared memory (os_shm) that every sender reads with a cursor of its
// own, with the mask of the members it goes to, and goes on
// (docs/engine/sender.md; node/val_glue.tl sizes n from the machine).
//   Members: sender s owns the members i with i mod n == s (np_qown) for
//   the whole run, so one process seals and writes each member's records,
//   in the ring's order; a sender steps over entries for no member of its.
//   Order: entries consumed in the order sends were made, so each member's
//   records keep their order; a connection's hand-over (TAKE, after its
//   handshake here: its state's send key and counter) and its end (DROP)
//   are entries too, so frames before a DROP go to the old connection and
//   frames after a TAKE to the new one.
//   Ownership: past its TAKE this process never seals on the connection;
//   the owning sender closes a dropped connection's socket after the DROP
//   (the number stays taken until then, so no later socket reuses it while
//   the sender may still write to it). The receive direction stays here.
//   Backpressure: each member's sealed records wait in its outbound buffer
//   (np_ob's slice of the shared map; only its sender writes it), written
//   as its socket takes them (poll(2) POLLOUT), dropped when they do not
//   fit and the member given up after NP_STUCK_MS without progress, as
//   np_send_framed does here without senders. A member its sender gives up
//   (stuck or a failed write) is named in its dead word; np_poll drops it
//   here (nq_reap). Ring bytes are reused once every sender's cursor is
//   past them (nq_mintl): a frame the full ring refuses is a drop for every
//   member it was for (NQ_RESV of the ring is kept for TAKE and DROP), so
//   a stopped sender holds the ring for all while the others go on with
//   what they have.
//   Wake-ups: a sender keeps looking at the ring for NQ_SPIN_US after its
//   last entry before it sleeps in poll(2) on its own eventfd (and the
//   sockets with bytes waiting), and says so in its sleep word; a publish
//   writes the eventfd of each sleeping sender the entry has a member of
//   (np_qkicks), which costs this thread a syscall and the sender's
//   wake-up, so a burst of sends pays for one each at most. x86 keeps
//   stores in order (TSO), so a publish is the entry's stores then the
//   head's; the one reordering TSO allows (a load passing an earlier
//   store) can lose a wake-up, which the poll's NQ_NAP ms timeout bounds
//   and np_nq_stat counts (lost).
//   End: a sender exits when the process that cloned it is gone (getppid
//   at each wake-up); a sender found gone (np_ping_all's wait4) turns
//   TL_NSEND off here: the others are killed and reaped, and every member
//   dropped, whose send state went with them (they reconnect afresh).
//   Memory: nothing is allocated after start-up; each sender faults in the
//   ring and its members' outbound buffers before its first entry (a clone
//   copies no page tables of a shared mapping), and counts its minor page
//   faults after that (np_nq_stat 13: 0 in a steady state).
//
// Map: header words (byte offsets, each written by one side), then the
// ring at NQ_HDR, then the members' buffers (NP_OOFF, NP_ROFF). An entry
// is a 32-byte header (kind | member << 8 | members known << 16, length,
// mask or generation, fd) and its bytes, 32-byte aligned; a WRAP entry
// sends the reader to the ring's start.

const NQ_RING = 67108864;
const NQ_HDR = 8192;
// NQ_HDR + NQ_RING
const NQ_SHB = 67117056;
const NQ_EH = 32;
const NQ_RESV = 1048576;
const NQ_BIG = 65536;
const NQ_SPIN = 256;      // looks at the ring between clock reads
const NQ_SPIN_US = 50;    // a sender looks this long past its last entry before it sleeps
const NQ_NAP = 10;
const NQ_BATCH = 256;
const NQ_TRIES = 2048;    // nq_ctl_room's tries: NQ_YIELDS yields, then 1 ms naps (~1 s in all)
const NQ_YIELDS = 1024;
const NQ_FUEL = 4611686018427387904;
const NQ_SMAX = 16;       // senders at most
const NQ_FMS = 1000;      // a sender reads its minor faults this often (ms)
const NQ_UP_MS = 30000;   // np_nq_start waits this many ms (1 ms naps) at most for the senders' start-up
// header words
const NQ_HEAD = 0;      // producer: ring bytes published
const NQ_DEAD = 1024;   // a sender: + 64 i, the generation of member i's connection it gave up
const NQ_SB = 4096;     // sender s's words at NQ_SB + 256 s:
const NQ_STAIL = 0;     //   ring bytes it consumed
const NQ_SSLEEP = 64;   //   1 while it may sleep
const NQ_SREADY = 96;   //   1 once its start-up is done (np_nq_start waits for it)
const NQ_SST = 128;     //   its counters (np_nq_stat), k at + 8 k, k < NQ_SNK
const NQ_SNK = 13;
// entry kinds
const NQ_K_FRAME = 1;
const NQ_K_TAKE = 2;
const NQ_K_DROP = 3;
const NQ_K_WRAP = 4;

var np_nq: u64;               // 0 off, 1 senders run (this process frames), 2 in a sender
var np_sh: u64;               // the shared map (NP_SHALL bytes; npv_init) or 0
var np_qn: u64;               // senders
var np_qefds: [u64; NQ_SMAX]; // sender s's eventfd + 1
var np_qpids: [u64; NQ_SMAX]; // producer: sender s's pid
var np_qrip: [u64; NQ_SMAX];  // producer: 1 once sender s was reaped (or found gone)
var np_qown: [u64; NQ_SMAX];  // sender s's members (bit i: member i)
var np_qme: u64;              // in a sender: its index
var np_qmine: u64;            // in a sender: its members
var np_qefd: u64;             // in a sender: its eventfd + 1
var np_qhead: u64;            // producer: ring bytes written (published or about to be)
var np_qtl: u64;              // producer: the furthest-behind sender's cursor as last read
var np_qnudge: u64;           // producer: np_qhead + 1 when the full ring last woke sleepers
var np_qgen: u64;             // producer: connections handed over
var np_gen: [u64; NP_MAX];    // member i's connection's generation (both sides)
var np_qstuck: u64;           // members dropped as stuck (np_send_framed)
var np_qdead: u64;            // sender: members it gave up
var np_qfull: u64;            // producer: frames the full ring refused
var np_qwakes: u64;           // sender: sleeps
var np_qlost: u64;            // sender: sleeps that timed out with entries of its members waiting
var np_qgone: u64;            // producer: 1 once a sender was found gone
var np_qkicks: u64;           // producer: eventfd writes (a sender was asleep)
var np_qflt0: u64;            // sender: its minor faults when its start-up ended
var np_qflt: u64;             // sender: its minor faults since then, as last read
var np_qfms: u64;             // sender: when it last read them (ms)
var np_qhit: u64;             // sender: 1 when its last batch had an entry of its members
var np_qone: [u8; 8];
var np_qrd: [u8; 8];
var np_qst: [u8; 8];
var np_qev: [u8; 16];
var np_statp: [u8; 16] = "/proc/self/stat";
var np_stb: [u8; 1024];

// Scalar syscalls tl0c proves (docs/ARCHITECTURE.md, "Typed syscalls"):
// eventfd2 290 (EFD_NONBLOCK), clone 56 (CLONE_FILES | SIGCHLD), getpid
// 39, getppid 110, wait4 61 (WNOHANG, status into np_qst), kill 62
// (SIGKILL, then wait4 without WNOHANG: a's process reaped), sched_yield
// 24, exit_group 231; any other refused (-ENOSYS).
@stage_root("kill 62 reaps the SIGKILLed sender: its wait4 without WNOHANG returns once that process is gone") fn np_qsys(nr: u64, a: u64) -> u64 {
    if nr == 290 {
        return syscall6(290, 0, 2048, 0, 0, 0, 0);
    }
    if nr == 56 {
        return syscall6(56, 1041, 0, 0, 0, 0, 0);
    }
    if nr == 39 {
        return syscall6(39, 0, 0, 0, 0, 0, 0);
    }
    if nr == 110 {
        return syscall6(110, 0, 0, 0, 0, 0, 0);
    }
    if nr == 61 {
        return syscall6(61, a, bufaddr(np_qst), 1, 0, 0, 0);
    }
    if nr == 62 {
        syscall6(62, a, 9, 0, 0, 0, 0);
        return syscall6(61, a, bufaddr(np_qst), 0, 0, 0, 0);
    }
    if nr == 24 {
        return syscall6(24, 0, 0, 0, 0, 0, 0);
    }
    if nr == 231 {
        return syscall6(231, a, 0, 0, 0, 0, 0);
    }
    return wsub(0, 38);
}

// The shared map: a span global (its only assignment os_shm's, of a
// constant length), so past the guard the checker knows its span.
@span(return, NP_SHALL) fn np_qsh() -> u64 {
    if np_sh == 0 {
        exit(70);
    }
    return np_sh;
}

// Header word k (a multiple of 8 below NQ_HDR).
fn nq_r(k: u64) -> u64 {
    if k >= NQ_HDR {
        // no such word: read as 0
        return 0;
    }
    return mem_ld64(np_qsh(), NP_SHALL / 8, k / 8);
}

fn nq_w(k: u64, v: u64) -> u64 {
    if k >= NQ_HDR {
        // no such word: nothing written
        return 0;
    }
    mem_st64(np_qsh(), NP_SHALL / 8, k / 8, v);
    return 0;
}

// Sender s's header word k (NQ_STAIL, NQ_SSLEEP, NQ_SST + 8 j).
@pre(s < NQ_SMAX && k < 256) fn nq_sw(s: u64, k: u64) -> u64 {
    return NQ_SB + 256 * s + k;
}

// Every sender's counter k, summed.
fn nq_sum(k: u64) -> u64 {
    if k >= NQ_SNK {
        return 0;
    }
    let v = 0;
    let s = 0;
    while s < np_qn && s < NQ_SMAX fuel NQ_SMAX {
        v = wadd(v, nq_r(nq_sw(s, NQ_SST + 8 * k)));
        s = s + 1;
    }
    return v;
}

// Counter k (np_nq_stat), the senders' summed: 0 seal_us, 1 seal_n, 2
// wr_us, 3 wr_n, 4 queue drops, 5 stuck, 6 given up, 7 records sealed, 8
// sleeps, 9 lost wake-ups; 10, 11 and 12 this process's ring-full frames,
// drops and wake-ups sent; 13 the senders' minor page faults since their
// start-up, 14 the senders, 15 their outbound buffers' wraps, 16 (TL_NETPROF)
// their minor page faults over their batches (the entries read and sealed).
fn np_nq_stat(k: u64) -> u64 {
    if np_nq == 0 || k >= 17 {
        return 0;
    }
    if k == 16 {
        return nq_sum(12);
    }
    if k == 12 {
        return np_qkicks;
    }
    if k == 10 {
        return np_qfull;
    }
    if k == 11 {
        return np_qdrops;
    }
    if k == 13 {
        return nq_sum(10);
    }
    if k == 14 {
        return np_qn;
    }
    if k == 15 {
        return nq_sum(11);
    }
    return nq_sum(k);
}

// The ring bytes of an entry whose length is len: a multiple of 32;
// U64_ALL for len above NP_RCAP (more than the ring: nq_room finds no room).
fn nq_size(len: u64) -> u64 {
    if len > NP_RCAP {
        return U64_ALL;
    }
    return NQ_EH + (len + 31) / 32 * 32;
}

// The 32-byte header of the entry at ring offset o (nothing written when
// o leaves no room for it: never, each caller's o has its entry's bytes).
fn nq_hdr(o: u64, w0: u64, len: Len, w2: u64, w3: u64) -> u64 {
    if o > NQ_RING - NQ_EH {
        return 0;
    }
    let e = mem_sl(np_qsh(), NP_SHALL, NQ_HDR + o, NQ_EH);
    mem_st64(e, 4, 0, w0);
    mem_st64(e, 4, 1, len);
    mem_st64(e, 4, 2, w2);
    mem_st64(e, 4, 3, w3);
    return 0;
}

// Sender s's eventfd count up by one (write(2) of np_qone's 8 bytes): a
// net seam.
fn nq_kick(s: u64) -> u64 {
    if s >= NQ_SMAX {
        // no such sender (callers loop below np_qn <= NQ_SMAX)
        return 0;
    }
    store64(bufaddr(np_qone), 1);
    syscall6(1, wsub(np_qefds[s], 1), bufaddr(np_qone), 8, 0, 0, 0);
    return 0;
}

// This sender's eventfd count read away (read(2) into np_qrd): a net seam.
fn nq_drain() -> u64 {
    syscall6(0, wsub(np_qefd, 1), bufaddr(np_qrd), 8, 0, 0, 0);
    return 0;
}

// Producer: the cursor of the sender furthest behind (every ring byte
// before it was consumed by all).
fn nq_mintl() -> u64 {
    let hd = np_qhead;
    let tl = hd;
    let mu = 0;
    let s = 0;
    while s < np_qn && s < NQ_SMAX fuel NQ_SMAX {
        let x = nq_r(nq_sw(s, NQ_STAIL));
        let u = wsub(hd, x);
        if u > mu {
            mu = u;
            tl = x;
        }
        s = s + 1;
    }
    return tl;
}

// Producer: the ring is full: each sleeping sender with entries waiting
// is woken, once per head (one woken for no member of its would otherwise
// hold the ring until its NQ_NAP).
fn nq_nudge() -> u64 {
    if np_qnudge == wadd(np_qhead, 1) {
        return 0;
    }
    np_qnudge = wadd(np_qhead, 1);
    let s = 0;
    while s < np_qn && s < NQ_SMAX fuel NQ_SMAX {
        if nq_r(nq_sw(s, NQ_SSLEEP)) != 0 && nq_r(nq_sw(s, NQ_STAIL)) != np_qhead {
            np_qkicks = mem_inc(np_qkicks);
            nq_kick(s);
        }
        s = s + 1;
    }
    return 0;
}

// Producer: the ring offset where an entry of sz bytes goes, with resv
// more bytes free (a WRAP written first when it does not fit before the
// ring's end); U64_ALL when the ring has no such room.
fn nq_room(sz: u64, resv: u64) -> u64 {
    let hd = np_qhead;
    let used = wsub(hd, np_qtl);
    if used > NQ_RING || sz > NQ_RING || resv > NQ_RING {
        // never (refused: no room)
        return U64_ALL;
    }
    let o = hd % NQ_RING;
    let pad = 0;
    if sz > NQ_RING - o {
        pad = NQ_RING - o;
    }
    let need = mem_add(mem_add(pad, sz), resv);
    if need > NQ_RING - used {
        np_qtl = nq_mintl();
        used = wsub(hd, np_qtl);
        if used > NQ_RING || need > NQ_RING - used {
            nq_nudge();
            return U64_ALL;
        }
    }
    if pad > 0 {
        nq_hdr(o, NQ_K_WRAP, 0, 0, 0);
        np_qhead = wadd(hd, pad);
        return 0;
    }
    return o;
}

// Producer: the entry of sz bytes at np_qhead is written: published, and
// each sleeping sender owning a member in mask woken.
fn nq_pub(sz: u64, mask: u64) -> u64 {
    np_qhead = wadd(np_qhead, sz);
    nq_w(NQ_HEAD, np_qhead);
    let s = 0;
    while s < np_qn && s < NQ_SMAX fuel NQ_SMAX {
        if (mask & np_qown[s]) != 0 && nq_r(nq_sw(s, NQ_SSLEEP)) != 0 {
            np_qkicks = mem_inc(np_qkicks);
            nq_kick(s);
        }
        s = s + 1;
    }
    return 0;
}

// Producer: a frame for the members in mask did not fit the ring.
fn nq_full(mask: u64) -> u64 {
    np_qfull = mem_inc(np_qfull);
    let j = 0;
    while j < NP_MAX fuel NP_MAX {
        np_qdrops = wadd(np_qdrops, (mask >> j) & 1);
        j = j + 1;
    }
    return 0;
}

// Producer: the data message (ch, epoch, msg) framed as np_build frames
// it, straight into a ring entry for the members in mask (one copy of msg
// however many they are): 1 queued, 0 when it would not fit a record or
// the ring was full.
@span(msg, n) fn nq_build(mask: u64, ch: u64, epoch: Epoch, msg: u64, n: u64) -> u64 {
    if n > NP_CAP - 32 {
        return 0;
    }
    let cap = n + 32;
    let sz = nq_size(cap);
    let o = nq_room(sz, NQ_RESV);
    if o == U64_ALL {
        return nq_full(mask);
    }
    if sz > NQ_RING || o > NQ_RING - sz {
        // never: nq_room's offset has sz bytes (refused: not queued)
        return 0;
    }
    let d = mem_sl(np_qsh(), NP_SHALL, NQ_HDR + NQ_EH + o, cap);
    let k = 0;
    if ch <= 2 || ch == 5 {
        k = pp_put_varint(bufaddr(np_qev), epoch);
    }
    if k > 10 {
        // never: a u64 varint is at most 10 bytes (refused: not queued)
        return 0;
    }
    mem_st8(d, cap, 0, 0);
    let r1 = cap - 1;
    let k1 = pp_vput(mem_sl(d, cap, 1, r1), r1, ch);
    if k1 > 10 {
        // never (refused: not queued)
        return 0;
    }
    let h = 1 + k1;
    let r2 = cap - h;
    let k2 = pp_vput(mem_sl(d, cap, h, r2), r2, k + n);
    if k2 > 10 {
        // never (refused: not queued)
        return 0;
    }
    h = h + k2;
    if k > 0 {
        let r3 = cap - h;
        let k3 = pp_vput(mem_sl(d, cap, h, r3), r3, epoch);
        if k3 != k {
            // never (refused: not queued)
            return 0;
        }
        h = h + k3;
    }
    pp_cpy(mem_sl(d, cap, h, n), n, msg, n);
    let len = h + n;
    nq_hdr(o, NQ_K_FRAME | (np_n << 16), len, mask, 0);
    nq_pub(nq_size(len), mask);
    return 1;
}

// np_send0 with the senders: to member i.
@span(msg, n) fn nq_send(i: u64, ch: u64, epoch: Epoch, msg: u64, n: u64) -> u64 {
    if i >= np_n || i >= NP_MAX || np_fd[i] == U64_ALL {
        return 0;
    }
    return nq_build(1 << i, ch, epoch, msg, n);
}

// np_bcast_skip with the senders: one entry for every connected member
// whose bit is clear in skip; the count (0 when the ring was full).
@span(msg, n) fn nq_bcast(ch: u64, epoch: Epoch, msg: u64, n: u64, skip: u64) -> u64 {
    let mask = 0;
    let c = 0;
    let i = 0;
    while i < np_n && i < NP_MAX fuel NP_MAX {
        if i != np_me && ((skip >> i) & 1) == 0 && np_fd[i] != U64_ALL {
            mask = mask | (1 << i);
            c = wadd(c, 1);
        }
        i = i + 1;
    }
    if c == 0 {
        return 0;
    }
    let te = 0;
    if np_pf_on == 1 {
        te = sk_now_us();
    }
    let q = nq_build(mask, ch, epoch, msg, n);
    if np_pf_on == 1 {
        np_pf_add(NP_PF_ENQ, te);
        np_pf_bout(ch, n, c * q);
    }
    return c * q;
}

// Producer: 1 when a sender is gone (wait4 WNOHANG: not still running);
// those found are marked reaped.
fn nq_gone() -> u64 {
    let g = 0;
    let s = 0;
    while s < np_qn && s < NQ_SMAX fuel NQ_SMAX {
        if np_qrip[s] == 0 && np_qsys(61, np_qpids[s]) != 0 {
            np_qrip[s] = 1;
            g = 1;
        }
        s = s + 1;
    }
    return g;
}

// Producer: a ping (one byte) to every connected member, and the senders
// checked.
fn nq_ping() -> u64 {
    if nq_gone() == 1 {
        return nq_fallback();
    }
    let mask = 0;
    let i = 0;
    while i < np_n && i < NP_MAX fuel NP_MAX {
        if np_fd[i] != U64_ALL {
            mask = mask | (1 << i);
        }
        i = i + 1;
    }
    if mask == 0 {
        return 0;
    }
    let o = nq_room(NQ_EH + 32, NQ_RESV);
    if o == U64_ALL {
        return nq_full(mask);
    }
    if o > NQ_RING - 64 {
        // never: nq_room's offset has the 64 bytes (refused: no ping)
        return 0;
    }
    pp_ping(mem_sl(np_qsh(), NP_SHALL, NQ_HDR + NQ_EH + o, 1));
    nq_hdr(o, NQ_K_FRAME | (np_n << 16), 1, mask, 0);
    nq_pub(NQ_EH + 32, mask);
    return 0;
}

// Producer: room for a TAKE or DROP of sz bytes (NQ_RESV is theirs), the
// senders given about a second to make it (NQ_YIELDS yields, then 1 ms
// naps); U64_ALL when they never did (a sender is gone, or stopped and
// killed here: TL_NSEND is off now, nq_fallback).
fn nq_ctl_room(sz: u64) -> u64 {
    let k = 0;
    while k < NQ_TRIES fuel NQ_TRIES {
        let o = nq_room(sz, 0);
        if o != U64_ALL {
            return o;
        }
        if k % 64 == 63 && nq_gone() == 1 {
            nq_fallback();
            return U64_ALL;
        }
        if k < NQ_YIELDS {
            np_qsys(24, 0);
        } else {
            sk_sleep_ms(1);
        }
        k = k + 1;
    }
    nq_fallback();
    return U64_ALL;
}

// Producer: member i's connection (np_fd, np_c) to its sender, as a new
// generation.
@pre(i < NP_MAX) fn nq_take_ent(i: u64) -> u64 {
    let sz = nq_size(NS_BYTES);
    let o = nq_ctl_room(sz);
    if o == U64_ALL {
        return 0;
    }
    if sz > NQ_RING || o > NQ_RING - sz {
        // never: nq_room's offset has sz bytes (refused: TL_NSEND off, as
        // when the senders never made room)
        nq_fallback();
        return 0;
    }
    np_qgen = mem_inc(np_qgen);
    np_gen[i] = np_qgen;
    ns_copy(mem_sl(np_qsh(), NP_SHALL, NQ_HDR + NQ_EH + o, NS_BYTES), np_g_c(i), NS_BYTES);
    nq_hdr(o, NQ_K_TAKE | (i << 8) | (np_n << 16), NS_BYTES, np_gen[i], np_fd[i]);
    nq_pub(sz, 1 << i);
    return 1;
}

// Producer: member i's connection ends (its sender closes the socket): 1
// queued, 0 when the senders are gone (the caller closes it).
@pre(i < NP_MAX) fn nq_drop_ent(i: u64) -> u64 {
    let o = nq_ctl_room(NQ_EH);
    if o == U64_ALL {
        return 0;
    }
    nq_hdr(o, NQ_K_DROP | (i << 8) | (np_n << 16), 0, np_gen[i], np_fd[i]);
    nq_pub(NQ_EH, 1 << i);
    return 1;
}

// Producer: drops each member a sender gave up (its dead word names the
// connection's generation).
fn nq_reap() -> u64 {
    let i = 0;
    while i < NP_MAX fuel NP_MAX {
        if np_fd[i] != U64_ALL && np_gen[i] != 0 && nq_r(NQ_DEAD + 64 * i) == np_gen[i] {
            np_drop_rx(i);
        }
        i = i + 1;
    }
    return 0;
}

// Producer: the senders not yet reaped are killed and reaped.
fn nq_killall() -> u64 {
    let s = 0;
    while s < np_qn && s < NQ_SMAX fuel NQ_SMAX {
        if np_qrip[s] == 0 {
            np_qsys(62, np_qpids[s]);
            np_qrip[s] = 1;
        }
        s = s + 1;
    }
    return 0;
}

// Producer: a sender is gone, or stuck: every other one is killed and
// reaped first, before any socket it may write to closes; TL_NSEND off,
// and every member dropped (its send state went with its sender; members
// reconnect afresh and this process seals again).
fn nq_fallback() -> u64 {
    nq_killall();
    nr_stop();
    np_nq = 0;
    np_qgone = 1;
    let i = 0;
    while i < NP_MAX fuel NP_MAX {
        if np_fd[i] != U64_ALL {
            sys_close(np_fd[i]);
            np_fd[i] = U64_ALL;
            np_drops = mem_inc(np_drops);
        }
        np_rn[i] = 0;
        np_oh[i] = 0;
        np_ot[i] = 0;
        np_ow[i] = 0;
        i = i + 1;
    }
    return 0;
}

// Producer: the eventfds made for senders s < k closed (a start that
// failed).
fn nq_efds_close(k: u64) -> u64 {
    let s = 0;
    while s < k && s < NQ_SMAX fuel NQ_SMAX {
        if np_qefds[s] != 0 {
            sys_close(wsub(np_qefds[s], 1));
            np_qefds[s] = 0;
        }
        s = s + 1;
    }
    return 0;
}

// TL_NSEND (node/val_glue.tl node_start, after the cipher's generated code
// and TL_NETPROF, so the senders have both): n senders (1..NQ_SMAX), each
// owning the members i with i mod n == s; the ring faulted in here, an
// eventfd for each, and each cloned. Members already connected are handed
// over (one with bytes still queued is dropped: its queue cannot move to
// a sender mid-record; it redials). n when they run, 0 when none could
// start (this process keeps sealing).
fn np_nq_start(n: u64) -> u64 {
    if np_nq != 0 || np_qgone != 0 || np_c[0] == 0 || n == 0 || n > NQ_SMAX || np_sh == 0 {
        return 0;
    }
    let i = 0;
    while i < NP_MAX fuel NP_MAX {
        if np_fd[i] != U64_ALL && np_oq(i) == 1 {
            np_flush(i, sk_now_ms());
            if np_oq(i) == 1 {
                np_drop(i);
            }
        }
        i = i + 1;
    }
    // the header and the ring present in this process (it writes them)
    np_touch(0, NQ_SHB, 1);
    let s = 0;
    while s < NQ_SMAX fuel NQ_SMAX {
        np_qown[s] = 0;
        s = s + 1;
    }
    i = 0;
    while i < NP_MAX fuel NP_MAX {
        let o = i % n;
        if o < NQ_SMAX {
            np_qown[o] = np_qown[o] | (1 << i);
        }
        i = i + 1;
    }
    s = 0;
    while s < n && s < NQ_SMAX fuel NQ_SMAX {
        let e = np_qsys(290, 0);
        if sk_bad(e) {
            nq_efds_close(s);
            return 0;
        }
        np_qefds[s] = wadd(e, 1);
        s = s + 1;
    }
    // nothing buffered twice: a sender never writes stdout
    flush();
    let me = np_qsys(39, 0);
    np_qn = 0;
    s = 0;
    while s < n && s < NQ_SMAX fuel NQ_SMAX {
        let pid = np_qsys(56, 0);
        if pid == 0 {
            ly_child();
            nq_run(me, s, n);
            exit(0);    // never: nq_run exits (231)
        }
        if sk_bad(pid) {
            nq_killall();
            nq_efds_close(n);
            np_qn = 0;
            return 0;
        }
        np_qpids[s] = pid;
        np_qrip[s] = 0;
        s = s + 1;
        np_qn = s;
    }
    // each sender faults its memory in before it takes entries: wait for
    // that, so no frame meets a ring full of a start-up
    let up = 0;
    let k = 0;
    while k < NQ_UP_MS && up < n fuel NQ_UP_MS {
        k = k + 1;
        up = 0;
        s = 0;
        while s < n && s < NQ_SMAX fuel NQ_SMAX {
            up = wadd(up, nq_r(nq_sw(s, NQ_SREADY)));
            s = s + 1;
        }
        if up < n {
            if nq_gone() == 1 {
                break;
            }
            sk_sleep_ms(1);
        }
    }
    if up < n {
        nq_killall();
        nq_efds_close(n);
        np_qn = 0;
        return 0;
    }
    np_nq = 1;
    i = 0;
    while i < NP_MAX fuel NP_MAX {
        if np_fd[i] != U64_ALL {
            nq_take_ent(i);
        }
        i = i + 1;
    }
    return n;
}

// This process's minor page faults: field 10 (minflt) of /proc/self/stat,
// the counter getrusage(RUSAGE_SELF)'s ru_minflt reports; 0 when
// unreadable.
fn np_minflt() -> u64 {
    let n = sys_read_file(bufaddr(np_statp), bufaddr(np_stb), 1024);
    if n >= 1024 {
        return 0;
    }
    // after the last ')' (the end of comm): state ppid pgrp session
    // tty_nr tpgid flags minflt, one space before each
    let at = 0;
    let i = 0;
    while i < n fuel 1024 {
        if np_stb[i] == ')' {
            at = i + 1;
        }
        i = i + 1;
    }
    let f = 0;
    let v = 0;
    let j = at;
    while j < n fuel 1024 {
        let c = np_stb[j];
        if c == ' ' {
            f = f + 1;
            if f > 8 {
                break;
            }
        } else if f == 8 && c >= '0' && c <= '9' {
            v = wadd(wmul(v, 10), c - '0');
        }
        j = j + 1;
    }
    return v;
}

// --- in a sender ---

// A sender: member i given up (stuck or a failed write): it writes no more
// to it and names the connection for nq_reap; its socket stays open until
// the DROP.
@pre(i < NP_MAX) fn nq_cgone(i: u64) -> u64 {
    if np_fd[i] != U64_ALL {
        nq_w(NQ_DEAD + 64 * i, np_gen[i]);
        np_qdead = mem_inc(np_qdead);
    }
    np_fd[i] = U64_ALL;
    np_oh[i] = 0;
    np_ot[i] = 0;
    np_ow[i] = 0;
    return 0;
}

// A sender: a TAKE: member i now speaks over fd with state c.
@span(c, NS_BYTES) @pre(i < NP_MAX) fn nq_ctake(i: u64, gen: u64, fd: u64, c: u64) -> u64 {
    ns_copy(np_g_c(i), c, NS_BYTES);
    np_fd[i] = fd;
    np_gen[i] = gen;
    np_oh[i] = 0;
    np_ot[i] = 0;
    np_ow[i] = 0;
    np_oprog[i] = sk_now_ms();
    return 0;
}

// A sender: a DROP: closes fd; member i's connection ends if it is still
// that one.
@pre(i < NP_MAX) fn nq_cdrop(i: u64, gen: u64, fd: u64) -> u64 {
    sys_close(fd);
    if np_gen[i] == gen {
        np_fd[i] = U64_ALL;
        np_oh[i] = 0;
        np_ot[i] = 0;
        np_ow[i] = 0;
    }
    return 0;
}

// A sender: member i's queued bytes written as its socket takes them
// (NP_PF_WR when TL_NETPROF).
@pre(i < NP_MAX) fn nq_wr(i: u64) -> u64 {
    if np_pf_on == 1 {
        let t = sk_now_us();
        np_flush(i, t / 1000);
        np_pf_add(NP_PF_WR, t);
        return 0;
    }
    np_flush(i, sk_now_ms());
    return 0;
}

// A sender: the entry at tail (its members' part of it); the tail past it.
fn nq_one(tail: u64) -> u64 {
    let o = tail % NQ_RING;
    if o > NQ_RING - NQ_EH {
        // never: entries are multiples of 32 bytes
        rt_fatal(70);
        return 0;
    }
    let e = mem_sl(np_qsh(), NP_SHALL, NQ_HDR + o, NQ_EH);
    let w0 = mem_ld64(e, 4, 0);
    let len = mem_ld64(e, 4, 1);
    let w2 = mem_ld64(e, 4, 2);
    let w3 = mem_ld64(e, 4, 3);
    let kind = w0 & 255;
    if kind == NQ_K_WRAP {
        return wadd(tail, NQ_RING - o);
    }
    let sz = nq_size(len);
    if sz > NQ_RING - o {
        rt_fatal(70);
        return 0;
    }
    let i = (w0 >> 8) & 255;
    let b = mem_sl(np_qsh(), NP_SHALL, NQ_HDR + NQ_EH + o, len);
    if kind == NQ_K_FRAME {
        let mk = w2 & np_qmine;
        if mk != 0 {
            np_qhit = 1;
        }
        let j = 0;
        while j < NP_MAX && mk != 0 fuel NP_MAX {
            if ((mk >> j) & 1) == 1 && np_fd[j] != U64_ALL && np_send_framed(j, b, len) == 1 && len >= NQ_BIG {
                nq_wr(j);
            }
            j = j + 1;
        }
    } else if kind == NQ_K_TAKE && i < NP_MAX && len == NS_BYTES {
        // members known: every sender follows the peer set's growth
        np_grow((w0 >> 16) & 255);
        if ((np_qmine >> i) & 1) == 1 {
            np_qhit = 1;
            nq_ctake(i, w2, w3, mem_sl(b, len, 0, NS_BYTES));
        }
    } else if kind == NQ_K_DROP && i < NP_MAX {
        if ((np_qmine >> i) & 1) == 1 {
            np_qhit = 1;
            nq_cdrop(i, w2, w3);
        }
    } else {
        rt_fatal(70);
        return 0;
    }
    return wadd(tail, sz);
}

// A sender: every member with queued bytes written as far as its socket
// takes them.
fn nq_wall() -> u64 {
    let i = 0;
    while i < NP_MAX fuel NP_MAX {
        if np_fd[i] != U64_ALL && np_oq(i) == 1 {
            nq_wr(i);
        }
        i = i + 1;
    }
    return 0;
}

// A sender: poll(2) on its eventfd and the sockets with queued bytes
// (POLLOUT), at most ms; writes those that take more. poll's result.
fn nq_wait(ms: Millis) -> u64 {
    np_put_pfd(0, wsub(np_qefd, 1), 1);
    np_pidx[0] = U64_ALL;
    let k = 1;
    let i = 0;
    while i < NP_MAX && k < 25 fuel NP_MAX {
        if np_fd[i] != U64_ALL && np_oq(i) == 1 {
            np_put_pfd(k, np_fd[i], 4);
            np_pidx[k] = i;
            k = k + 1;
        }
        i = i + 1;
    }
    let r = np_pollfds(k, ms);
    if sk_bad(r) || r == 0 {
        return 0;
    }
    let q = 0;
    while q < k && q < 25 fuel 25 {
        if np_pfd[8 * q + 6] != 0 {
            let x = np_pidx[q];
            if x == U64_ALL {
                nq_drain();
            } else if x < NP_MAX && np_fd[x] != U64_ALL {
                nq_wr(x);
            }
        }
        q = q + 1;
    }
    return r;
}

// A sender: its counters into its header words (np_nq_stat); its minor
// faults read again each NQ_FMS.
fn nq_export() -> u64 {
    let now = sk_now_ms();
    if now >= mem_add(np_qfms, NQ_FMS) {
        np_qfms = now;
        np_qflt = wsub(np_minflt(), np_qflt0);
    }
    let b = nq_sw(np_qme, NQ_SST);
    nq_w(b, np_pf_us[NP_PF_SEAL]);
    nq_w(b + 8, np_pf_n[NP_PF_SEAL]);
    nq_w(b + 16, np_pf_us[NP_PF_WR]);
    nq_w(b + 24, np_pf_n[NP_PF_WR]);
    nq_w(b + 32, np_qdrops);
    nq_w(b + 40, np_qstuck);
    nq_w(b + 48, np_qdead);
    nq_w(b + 56, np_sent);
    nq_w(b + 64, np_qwakes);
    nq_w(b + 72, np_qlost);
    nq_w(b + 80, np_qflt);
    nq_w(b + 88, np_owraps);
    nq_w(b + 96, np_pf_fsl);
    return 0;
}

// Sender s of n (np_nq_start's clone; ppid the process that cloned it):
// owns the members i with i mod n == s, none until their TAKE; faults in
// the ring and its members' outbound buffers, then reads the ring's
// entries in order, NQ_BATCH at a time, then writes its members' queued
// bytes; NQ_SPIN_US past its last entry it sleeps (nq_wait, NQ_NAP ms at
// most). Exits when its parent is gone; never returns.
@run fn nq_run(ppid: u64, s: u64, n: u64) -> u64 {
    np_nq = 2;
    if s >= NQ_SMAX || n > NQ_SMAX {
        np_qsys(231, 70);
        return 0;
    }
    np_qme = s;
    np_qn = n;
    np_qmine = np_qown[s];
    np_qefd = np_qefds[s];
    np_qdrops = 0;
    np_qstuck = 0;
    np_sent = 0;
    np_owraps = 0;
    let i = 0;
    while i < NP_MAX fuel NP_MAX {
        np_fd[i] = U64_ALL;
        np_oh[i] = 0;
        np_ot[i] = 0;
        np_ow[i] = 0;
        i = i + 1;
    }
    let c = np_ocap;
    if c > NP_OCAP {
        np_qsys(231, 70);
    }
    i = 0;
    while i < NP_MAX fuel NP_MAX {
        if ((np_qmine >> i) & 1) == 1 {
            np_touch(NP_OOFF + i * NP_OCAP, c, 1);
        }
        i = i + 1;
    }
    np_touch(0, NQ_SHB, 0);
    np_qflt0 = np_minflt();
    np_qfms = sk_now_ms();
    nq_w(nq_sw(s, NQ_SREADY), 1);
    let tw = nq_sw(s, NQ_STAIL);
    let sl = nq_sw(s, NQ_SSLEEP);
    let tail = nq_r(tw);
    let idle = 0;
    let pend = 0;
    let last = sk_now_us();
    let it = 0;
    while it < NQ_FUEL fuel NQ_FUEL {
        it = it + 1;
        let head = nq_r(NQ_HEAD);
        if head != tail {
            let b = 0;
            np_qhit = 0;
            // TL_NETPROF: the batch's minor faults (np_pf_fsl)
            let f0 = 0;
            if np_pf_on == 1 {
                f0 = np_minflt();
            }
            while head != tail && b < NQ_BATCH fuel NQ_BATCH {
                tail = nq_one(tail);
                nq_w(tw, tail);
                b = b + 1;
            }
            if np_pf_on == 1 {
                np_pf_fsl = wadd(np_pf_fsl, wsub(np_minflt(), f0));
            }
            if pend == 1 && np_qhit == 1 {
                np_qlost = mem_inc(np_qlost);
            }
            pend = 0;
            nq_wall();
            nq_export();
            idle = 0;
            last = sk_now_us();
        } else {
            idle = idle + 1;
            if idle >= NQ_SPIN && wsub(sk_now_us(), last) < NQ_SPIN_US {
                idle = 0;
            }
            if idle >= NQ_SPIN {
                nq_w(sl, 1);
                if nq_r(NQ_HEAD) == tail {
                    np_qwakes = mem_inc(np_qwakes);
                    if nq_wait(NQ_NAP) == 0 && nq_r(NQ_HEAD) != tail {
                        // timed out with entries waiting: lost if one is
                        // for a member of this sender (the next batch says)
                        pend = 1;
                    }
                }
                nq_w(sl, 0);
                if nq_r(NQ_HEAD) == tail {
                    idle = NQ_SPIN;
                } else {
                    idle = 0;
                }
                nq_export();
                if np_qsys(110, 0) != ppid {
                    np_qsys(231, 0);
                }
            }
        }
    }
    np_qsys(231, 0);
    return 0;
}


// --- the receiver (TL_NRECV) -------------------------------------------------
//
// np_nr_start(n) clones n receiver processes (clone(2) CLONE_FILES |
// SIGCHLD, as the senders) that read and open every member's records, so
// this loop never runs a member's recvfrom(2) or open cipher: each
// receiver writes the opened data messages into a single-producer ring of
// its own in the shared map, which np_poll reads here in place
// (docs/engine/receiver.md).
//   Members: receiver r owns the members i with i mod n == r for the
//   whole run (np_rown).
//   Hand-over: np_take writes the connection (fd and NS_BYTES state, whose
//   receive key and counter the owner opens with from then on) into member
//   i's control slot under a new generation, and kicks the owner; np_drop
//   writes a DROP of that generation and waits for the owner's ack before
//   the socket closes (or its DROP goes to the sender), so no socket
//   accepted or dialed later reuses the number while a receiver may still
//   read it.
//   Failure: a receiver that reads EOF, fails a read or an open gives the
//   member up as a sender does (nq_cgone: the connection's generation, the
//   one its TAKE to the senders carried, in its dead word) and stops
//   reading it; np_poll drops it here (nq_reap). The receivers run only
//   beside the senders, so this process never seals or writes on a
//   connection they read, and np_drop's send paths stay as they were. A receiver found gone (np_ping_all's
//   wait4), or one that never acks a DROP, turns TL_NRECV off: the others
//   are killed and reaped and every member dropped (their receive state
//   went with them; they reconnect and this process reads again).
//   Entries: a 64-byte header (kind | member << 8, plaintext bytes,
//   channel, epoch, the message's offset and length in the plaintext, when
//   its record began arriving and when it was opened, us) and the
//   plaintext, 64-byte aligned; a WRAP entry sends the reader to the
//   ring's start. A record opens straight into its entry, so its bytes are
//   copied once (the cipher's output). np_poll hands out one message at a
//   time: np_msg points into its entry, which is given back to the
//   receiver at the next np_poll (the lifetime np_buf's message had).
//   Backpressure: a record that does not fit the ring waits whole in its
//   member's receive buffer, and the member's socket is not read until it
//   fits (TCP holds the rest); the receiver says so in its full word, and
//   np_poll kicks it when it gives ring bytes back.
//   Wake-ups: a receiver sleeps in poll(2) on its eventfd and its members'
//   sockets (NQ_NAP ms at most, for the getppid check); np_poll waits on
//   one eventfd the receivers write after a publish while its sleep word
//   is set. Both sides store, mfence, then load (the publish and the sleep
//   word, the give-back and the full word), so no wake-up is lost.
//
// Map (NR_OFF in the shared map): NP_MAX control slots of NR_CTL bytes
// (request, fd, ack, state), then per receiver r at NR_BOFF +
// NR_STEP r its NR_HB bytes of header words and its NR_RING-byte ring.

const NR_MAX = 4;         // receivers at most
const NR_OFF = 655384576;
const NR_CTL = 8192;
// NR_OFF + NP_MAX * NR_CTL
const NR_BOFF = 655515648;
const NR_HB = 8192;
const NR_RING = 50331648;
// NR_HB + NR_RING
const NR_STEP = 50339840;
const NR_EH = 64;
const NR_DROPB = 9223372036854775808;
// control slot words
const NR_CREQ = 0;        // np_poll: the generation of a TAKE, | NR_DROPB for its DROP
const NR_CFD = 8;         // np_poll: the TAKE's socket
const NR_CRN = 16;        // np_poll: the bytes of a record it read already (in the member's shared receive buffer)
const NR_CACK = 64;       // receiver: the last request it carried out
const NR_CST = 256;       // np_poll: the TAKE's NS_BYTES state
// receiver header words
const NR_HEAD = 0;        // receiver: ring bytes published
const NR_TAIL = 64;       // np_poll: ring bytes given back
const NR_FULL = 128;      // receiver: 1 while a record waits for ring room
const NR_READY = 192;     // receiver: 1 once its start-up is done
const NR_CSLEEP = 256;    // np_poll: 1 while it may sleep in poll(2)
const NR_ST = 512;        // its counters (np_nr_stat), k at + 8 k, k < NR_NK
const NR_NK = 12;
const NR_K_DATA = 1;
const NR_K_WRAP = 2;
const NR_BURST = 32;      // ring messages np_poll returns in a row before it polls the sockets
// TL_RXHX (default 1, the validator sets np_rxhx before np_nr_start): a
// receiver hands a channel-6 message's transaction hashes to np_poll's side
// with it, computed by np_rx_hx (node/val_glue.tl: a block part's records,
// keccak256 each), so the consensus thread does not hash them
// (node/val_glue.tl vg_sv_prep). The entry then has NR_F_HX in its word 0,
// the hashes 32 bytes apiece at plaintext offset word 6 (past the message,
// the plaintext length word 1 counting them), word 7 their count | the
// records' plaintext offset << 32. All or none: a part whose hashes do not
// fit the room the receiver kept (NR_HXR) goes without them.
const NR_F_HX = 65536;
const NR_HXMIN = 4096;    // records below this many bytes keep no room for hashes
var np_rxhx: u64;             // 1: receivers attach channel 6's hashes (TL_RXHX)
var np_hxn: u64;              // np_poll's side: the current message's attached hashes (0: none)
var np_hxo: u64;              // the entry's ring offset (np_rcur's ring, np_rcsz bytes)
var np_hxb: u64;              // the hashes' byte offset in the entry (32 bytes apiece)
var np_hxr: u64;              // the address of the records they are of

var np_nr: u64;               // 0 off, 1 receivers run (this process reads their rings), 2 in a receiver
var np_rcn: u64;              // receivers
var np_refds: [u64; NR_MAX];  // receiver r's eventfd + 1
var np_rpids: [u64; NR_MAX];  // np_poll's side: receiver r's pid
var np_rrip: [u64; NR_MAX];   // 1 once receiver r was reaped (or found gone)
var np_rown: [u64; NR_MAX];   // receiver r's members (bit i: member i)
var np_rxfd: u64;             // the eventfd + 1 receivers write when np_poll sleeps
var np_rreq: [u64; NP_MAX];   // np_poll's side: the last request written to member i's slot
var np_rgone: u64;            // 1 once a receiver was found gone (TL_NRECV off for good)
var np_rtl: [u64; NR_MAX];    // np_poll's side: ring bytes consumed per receiver
var np_rcur: u64;             // np_poll's side: receiver + 1 whose entry np_msg is in (0: none)
var np_rcsz: u64;             // that entry's bytes
var np_rrr: u64;              // np_poll's side: the receiver looked at first
var np_rburst: u64;           // np_poll's side: ring messages returned since the last poll(2)
var np_rme: u64;              // in a receiver: its index
var np_rmine: u64;            // in a receiver: its members
var np_refd: u64;             // in a receiver: its eventfd + 1
var np_rhd: u64;              // in a receiver: ring bytes written
var np_rct: u64;              // in a receiver: np_poll's give-back as last read
var np_rack: [u64; NP_MAX];   // in a receiver: the last request carried out per member
var np_rblk: [u64; NP_MAX];   // in a receiver: 1 when member i's whole record waits for ring room
var np_rfull: u64;            // in a receiver: records that waited for room
var np_rwakes: u64;           // in a receiver: sleeps
var np_rkicks: u64;           // in a receiver: wake-ups it sent np_poll
var np_rflt0: u64;            // in a receiver: its minor faults when its start-up ended
var np_rflt: u64;             // in a receiver: its minor faults since then, as last read
var np_rfms: u64;             // in a receiver: when it last read them (ms)

// Shared-map word at byte offset k of the receivers' area (a multiple of 8).
fn nr_r(k: u64) -> u64 {
    if k < NR_OFF || k >= NP_SHALL {
        return 0;
    }
    return mem_ld64(np_qsh(), NP_SHALL / 8, k / 8);
}

fn nr_w(k: u64, v: u64) -> u64 {
    if k < NR_OFF || k >= NP_SHALL {
        return 0;
    }
    mem_st64(np_qsh(), NP_SHALL / 8, k / 8, v);
    return 0;
}

// Member i's control slot word k.
@pre(i < NP_MAX && k < NR_CTL) fn nr_cs(i: u64, k: u64) -> u64 {
    return NR_OFF + NR_CTL * i + k;
}

// Receiver r's header word k.
@pre(r < NR_MAX && k < NR_HB) fn nr_hw(r: u64, k: u64) -> u64 {
    return NR_BOFF + NR_STEP * r + k;
}

// The ring bytes of an entry with n plaintext bytes: a multiple of 64
// (more than the ring, which no entry fits, for n past a record).
fn nr_size(n: u64) -> u64 {
    if n > NP_RCAP {
        return NR_STEP;
    }
    return NR_EH + (n + 63) / 64 * 64;
}

// Receiver r's ring: sz bytes at ring offset o (mem_sl halts past the
// ring's end).
@pre(r < NR_MAX) @span(return, sz) fn nr_ent(r: u64, o: u64, sz: u64) -> u64 {
    let rb = mem_sl(np_qsh(), NP_SHALL, NR_BOFF + NR_STEP * r + NR_HB, NR_RING);
    return mem_sl(rb, NR_RING, o, sz);
}

// An eventfd's count up by one (write(2) of np_qone's 8 bytes; efd + 1 as
// kept): a net seam.
fn nr_kick(efd: u64) -> u64 {
    if efd == 0 {
        return 0;
    }
    store64(bufaddr(np_qone), 1);
    syscall6(1, wsub(efd, 1), bufaddr(np_qone), 8, 0, 0, 0);
    return 0;
}

// An eventfd's count read away (efd + 1 as kept): a net seam.
fn nr_drain(efd: u64) -> u64 {
    if efd == 0 {
        return 0;
    }
    syscall6(0, wsub(efd, 1), bufaddr(np_qrd), 8, 0, 0, 0);
    return 0;
}

// Every receiver's counter k, summed (np_poll's side).
fn nr_sum(k: u64) -> u64 {
    if k >= NR_NK {
        return 0;
    }
    let v = 0;
    let r = 0;
    while r < np_rcn && r < NR_MAX fuel NR_MAX {
        v = wadd(v, nr_r(nr_hw(r, NR_ST + 8 * k)));
        r = r + 1;
    }
    return v;
}

// Counter k (TL_NRECV, the receivers' summed): 0 rd_us, 1 rd_n, 2 open_us,
// 3 open_n (TL_NETPROF), 4 messages, 5 pings, 6 bad records, 7 records
// that waited for ring room, 8 sleeps, 9 wake-ups sent, 10 connections
// given up, 11 minor page faults since their start-up; 12 the receivers.
fn np_nr_stat(k: u64) -> u64 {
    if np_nr != 1 {
        return 0;
    }
    if k == 12 {
        return np_rcn;
    }
    return nr_sum(k);
}

// --- np_poll's side ---

// The entry np_msg points into given back to its receiver (kicked when it
// waits for room).
fn nr_release() -> u64 {
    if np_rcur == 0 {
        return 0;
    }
    let r = np_rcur - 1;
    np_rcur = 0;
    if np_rpcur == NrCur.Ahead {
        // a priority entry taken ahead of the ring's order: given back
        // when the in-order cursor reaches it (nr_one)
        np_rpcur = NrCur.InOrder;
        return 0;
    }
    if r >= NR_MAX {
        return 0;
    }
    np_rtl[r] = wadd(np_rtl[r], np_rcsz);
    nr_w(nr_hw(r, NR_TAIL), np_rtl[r]);
    mfence();
    if nr_r(nr_hw(r, NR_FULL)) != 0 {
        nr_kick(np_refds[r]);
    }
    return 0;
}

// 1 when a receiver's ring has an entry waiting.
fn nr_any() -> u64 {
    let r = 0;
    while r < np_rcn && r < NR_MAX fuel NR_MAX {
        if nr_r(nr_hw(r, NR_HEAD)) != np_rtl[r] {
            return 1;
        }
        r = r + 1;
    }
    return 0;
}

// Receiver r's next entry: 2 a WRAP stepped over, 1 a data message set as
// np_read sets one (np_from, np_ch, np_epoch, np_msg, np_len), 0 none.
@pre(r < NR_MAX) fn nr_one(r: u64) -> u64 {
    let t = np_rtl[r];
    if nr_r(nr_hw(r, NR_HEAD)) == t {
        return 0;
    }
    let o = t % NR_RING;
    let e = nr_ent(r, o, NR_EH);
    let w0 = mem_ld64(e, 8, 0);
    if (w0 & 255) == NR_K_WRAP {
        np_rtl[r] = wadd(t, NR_RING - o);
        nr_w(nr_hw(r, NR_TAIL), np_rtl[r]);
        return 2;
    }
    let n = mem_ld64(e, 8, 1);
    let sz = nr_size(n);
    if np_rpn > 0 && nr_pk_take(r, t) == 1 {
        // handled already through the priority lane (which checked its
        // size against the ring): given back now
        np_rtl[r] = wadd(t, sz);
        nr_w(nr_hw(r, NR_TAIL), np_rtl[r]);
        mfence();
        if nr_r(nr_hw(r, NR_FULL)) != 0 {
            nr_kick(np_refds[r]);
        }
        return 2;
    }
    let i = (w0 >> 8) & 255;
    let mo = mem_ld64(e, 8, 4);
    let ml = mem_ld64(e, 8, 5);
    if (w0 & 255) != NR_K_DATA || i >= NP_MAX || mo > n || ml > n - mo || sz > NR_RING - o {
        // never: a receiver writes only these; the receivers stopped
        nr_fallback();
        return 0;
    }
    let p = nr_ent(r, o, sz);
    np_rcur = r + 1;
    np_rcsz = sz;
    np_from = i;
    np_ch = mem_ld64(e, 8, 2);
    np_epoch = mem_ld64(e, 8, 3);
    np_msg = mem_add(mem_add(p, NR_EH), mo);
    np_len = ml;
    np_hxn = 0;
    if np_ch == 6 && (w0 & NR_F_HX) != 0 {
        let ho = mem_ld64(e, 8, 6);
        let hw = mem_ld64(e, 8, 7);
        let hk = hw & 4294967295;
        let ro = hw >> 32;
        if hk > 0 && hk <= 65536 && ho <= n && wmul(hk, 32) <= n - ho && ro >= mo && ro <= mo + ml {
            np_hxo = o;
            np_hxb = wadd(NR_EH, ho);
            np_hxr = mem_add(mem_add(p, NR_EH), ro);
            np_hxn = hk;
        }
    }
    if np_ch == 3 {
        np_rx3_first = mem_ld64(e, 8, 6);
        np_rx3_done = mem_ld64(e, 8, 7);
    }
    np_msgs = mem_inc(np_msgs);
    if np_pf_on == 1 {
        let j = np_ch;
        if j > 7 {
            j = 7;
        }
        np_pf_bi[j] = wadd(np_pf_bi[j], ml);
    }
    return 1;
}

// ---- the consensus priority lane (TL_RXPRI, default 1) ----
//
// Votes (channel 0), certificates (channel 1) and early seed partials
// (channel 6 messages tagged 0xf8 1, drivers/sx_validator.tl VD_ES_TAG) go
// ahead of the transaction gossip and block parts queued before them in a
// receiver's ring: nr_next looks NR_PSCAN entries past each ring's cursor
// for one first. Such an entry is handled at once and kept (np_rpk_*) until
// the in-order cursor reaches it, which then steps over it and gives its
// bytes back (nr_one): the receivers and the wire are unchanged, and the
// ring's room is given back in order as before. At most NR_PKN entries are
// taken ahead at a time.
const NR_PKN = 32;
const NR_PSCAN = 512;
const NR_BP_TAG = 0xfb;             // net/bparts.tl BP_TAG (a block part)
const NR_PKG = 34;                 // NR_PKN + 2: a WRAP and every entry taken ahead
var np_rxpri: u64;                 // TL_RXPRI (node/val_glue.tl reads it)
machine NrCur {
    InOrder, Ahead = 1;
    * -> InOrder;
    * -> Ahead;
}
var np_rpcur: NrCur;               // Ahead while np_msg is an entry taken ahead
var np_rpn: u64;                   // entries taken ahead and not yet stepped over
var np_rpk_r: [u64; NR_PKN];       // their receiver + 1 (0: free slot)
var np_rpk_t: [u64; NR_PKN];       // their ring position (bytes consumed before them)
var np_rpri_n: u64;                // messages taken ahead (stats)

// 1 when receiver r's entry at ring position t was taken ahead; its slot
// freed.
fn nr_pk_take(r: u64, t: u64) -> u64 {
    let j = 0;
    while j < NR_PKN fuel NR_PKN {
        if np_rpk_r[j] == r + 1 && np_rpk_t[j] == t {
            np_rpk_r[j] = 0;
            np_rpn = wsub(np_rpn, 1);
            return 1;
        }
        j = j + 1;
    }
    return 0;
}

// 1 when receiver r's entry at ring position t is taken ahead already.
fn nr_pk_has(r: u64, t: u64) -> u64 {
    if np_rpn == 0 {
        return 0;
    }
    let j = 0;
    while j < NR_PKN fuel NR_PKN {
        if np_rpk_r[j] == r + 1 && np_rpk_t[j] == t {
            return 1;
        }
        j = j + 1;
    }
    return 0;
}

// A free slot for an entry taken ahead, or NR_PKN when none.
fn nr_pk_free() -> u64 {
    let j = 0;
    while j < NR_PKN fuel NR_PKN {
        if np_rpk_r[j] == 0 {
            return j;
        }
        j = j + 1;
    }
    return NR_PKN;
}

// 1 when an entry (channel ch, its message's first two bytes b0 b1, ml
// bytes) is consensus traffic for the priority lane.
fn nr_is_pri(ch: u64, ml: u64, b0: u64, b1: u64) -> u64 {
    if ch == 0 || ch == 1 {
        return 1;
    }
    if ch == 6 && ml >= 2 && ml <= 128 && b0 == 0xf8 && b1 == 1 {
        return 1;
    }
    return 0;
}

// The priority lane: the first consensus message behind the cursor of any
// receiver's ring, set as nr_one sets one (1), or 0 when none waits there
// (the entry at a ring's cursor itself is left to nr_one).
fn nr_pri() -> u64 {
    if np_rpn >= NR_PKN {
        return 0;
    }
    let nn = np_rcn;
    if nn == 0 || nn > NR_MAX {
        return 0;
    }
    let k = 0;
    while k < nn fuel NR_MAX {
        let r = (np_rrr + k) % nn;
        if r < NR_MAX && nr_pri1(r) == 1 {
            return 1;
        }
        k = k + 1;
    }
    return 0;
}

@pre(r < NR_MAX) fn nr_pri1(r: u64) -> u64 {
    let h = nr_r(nr_hw(r, NR_HEAD));
    let t = np_rtl[r];
    let c = 0;
    while t != h && c < NR_PSCAN fuel NR_PSCAN {
        let o = t % NR_RING;
        if NR_RING - o < NR_EH {
            return 0;
        }
        let e = nr_ent(r, o, NR_EH);
        let w0 = mem_ld64(e, 8, 0);
        if (w0 & 255) == NR_K_WRAP {
            t = wadd(t, NR_RING - o);
        } else {
            if (w0 & 255) != NR_K_DATA {
                return 0;
            }
            let n = mem_ld64(e, 8, 1);
            let sz = nr_size(n);
            let i = (w0 >> 8) & 255;
            let mo = mem_ld64(e, 8, 4);
            let ml = mem_ld64(e, 8, 5);
            if i >= NP_MAX || mo > n || ml > n - mo || sz > NR_RING - o {
                return 0;
            }
            let ch = mem_ld64(e, 8, 2);
            let p = nr_ent(r, o, sz);
            let b0 = 0;
            let b1 = 0;
            let f0 = wadd(NR_EH, mo);
            let f1 = wadd(f0, 1);
            if ml >= 2 && f0 < sz && f1 < sz {
                b0 = mem_ld8(p, sz, f0);
                b1 = mem_ld8(p, sz, f1);
            }
            let pri = nr_is_pri(ch, ml, b0, b1);
            if pri == 0 && (ch != 6 || b0 == NR_BP_TAG) {
                // a block, its parts or a fetch: the consensus messages
                // behind it keep their order (no vote or certificate
                // overtakes a block, or its view's notarization would come
                // before the block and fetch it)
                return 0;
            }
            if c > 0 && pri == 1 && nr_pk_has(r, t) == 0 {
                let j = nr_pk_free();
                if j >= NR_PKN {
                    return 0;
                }
                np_rpk_r[j] = r + 1;
                np_rpk_t[j] = t;
                np_rpn = wadd(np_rpn, 1);
                np_rpcur = NrCur.Ahead;
                np_rcur = r + 1;
                np_rcsz = sz;
                np_from = i;
                np_ch = ch;
                np_epoch = mem_ld64(e, 8, 3);
                np_msg = mem_add(mem_add(p, NR_EH), mo);
                np_len = ml;
                if ch == 3 {
                    np_rx3_first = mem_ld64(e, 8, 6);
                    np_rx3_done = mem_ld64(e, 8, 7);
                }
                np_msgs = mem_inc(np_msgs);
                np_rpri_n = wadd(np_rpri_n, 1);
                return 1;
            }
            t = wadd(t, sz);
        }
        c = c + 1;
    }
    return 0;
}

// The next data message from the receivers' rings, round robin: 1, or 0
// when none waits.
fn nr_next() -> u64 {
    let nn = np_rcn;
    if nn == 0 || nn > NR_MAX {
        return 0;
    }
    if np_rxpri == 1 && nr_pri() == 1 {
        return 1;
    }
    let k = 0;
    while k < nn fuel NR_MAX {
        let r = (np_rrr + k) % nn;
        if r < NR_MAX {
            // WRAPs and entries the priority lane took, stepped over
            let v = nr_one(r);
            let g = 0;
            while v == 2 && g < NR_PKG fuel NR_PKG {
                v = nr_one(r);
                g = g + 1;
            }
            if v == 1 {
                np_rrr = (r + 1) % nn;
                return 1;
            }
        }
        k = k + 1;
    }
    return 0;
}

// Member i's connection (np_fd, np_c) to its receiver, under the
// generation its TAKE to the senders just took (np_gen).
@pre(i < NP_MAX) fn nr_take(i: u64) -> u64 {
    if np_nr != 1 || np_gen[i] == 0 {
        return 0;
    }
    let nn = np_rcn;
    if nn == 0 {
        return 0;
    }
    ns_copy(mem_sl(np_qsh(), NP_SHALL, nr_cs(i, NR_CST), NS_BYTES), np_g_c(i), NS_BYTES);
    nr_w(nr_cs(i, NR_CFD), np_fd[i]);
    // a record this process began reading goes on in the receiver: the
    // receive buffer is shared
    nr_w(nr_cs(i, NR_CRN), np_rn[i]);
    np_rn[i] = 0;
    np_rreq[i] = np_gen[i];
    nr_w(nr_cs(i, NR_CREQ), np_gen[i]);
    let r = i % nn;
    if r < NR_MAX {
        nr_kick(np_refds[r]);
    }
    return 1;
}

// Member i's connection ends: its receiver stops reading the socket before
// the caller closes it (or queues its DROP); 1 when it acked, 0 when it
// never did (TL_NRECV is off now, nr_fallback, and every member dropped).
@pre(i < NP_MAX) fn nr_drop(i: u64) -> u64 {
    let q0 = np_rreq[i];
    let nn = np_rcn;
    if np_nr != 1 || q0 == 0 || (q0 & NR_DROPB) != 0 || nn == 0 {
        return 1;
    }
    let q = q0 | NR_DROPB;
    np_rreq[i] = q;
    nr_w(nr_cs(i, NR_CREQ), q);
    let r = i % nn;
    if r >= NR_MAX {
        return 1;
    }
    nr_kick(np_refds[r]);
    let k = 0;
    while k < NQ_TRIES fuel NQ_TRIES {
        if nr_r(nr_cs(i, NR_CACK)) == q {
            return 1;
        }
        if k % 64 == 63 && nr_gone() == 1 {
            break;
        }
        if k < NQ_YIELDS {
            np_qsys(24, 0);
        } else {
            sk_sleep_ms(1);
        }
        k = k + 1;
    }
    nr_fallback();
    return 0;
}

// 1 when a receiver is gone (wait4 WNOHANG); those found are marked reaped.
fn nr_gone() -> u64 {
    let g = 0;
    let r = 0;
    while r < np_rcn && r < NR_MAX fuel NR_MAX {
        if np_rrip[r] == 0 && np_qsys(61, np_rpids[r]) != 0 {
            np_rrip[r] = 1;
            g = 1;
        }
        r = r + 1;
    }
    return g;
}

fn nr_killall() -> u64 {
    let r = 0;
    while r < np_rcn && r < NR_MAX fuel NR_MAX {
        if np_rrip[r] == 0 {
            np_qsys(62, np_rpids[r]);
            np_rrip[r] = 1;
        }
        r = r + 1;
    }
    return 0;
}

// A receiver is gone or stuck: every other one is killed and reaped, before
// any socket it may read closes; TL_NRECV off, and every member dropped
// (its receive state went with its receiver; members reconnect afresh and
// this process reads again).
fn nr_fallback() -> u64 {
    nr_stop();
    let i = 0;
    while i < NP_MAX fuel NP_MAX {
        if np_fd[i] != U64_ALL {
            np_drop(i);
        }
        i = i + 1;
    }
    return 0;
}

// The senders are gone (nq_fallback, which drops every member): the
// receivers are killed and reaped first, before any socket they may read
// closes; TL_NRECV off.
fn nr_stop() -> u64 {
    if np_nr != 1 {
        return 0;
    }
    nr_killall();
    np_nr = 0;
    np_rgone = 1;
    np_rcur = 0;
    let i = 0;
    while i < NP_MAX fuel NP_MAX {
        np_rreq[i] = 0;
        i = i + 1;
    }
    return 0;
}

// The eventfds made for receivers r < k (and np_poll's) closed: a start
// that failed.
fn nr_efds_close(k: u64) -> u64 {
    let r = 0;
    while r < k && r < NR_MAX fuel NR_MAX {
        if np_refds[r] != 0 {
            sys_close(wsub(np_refds[r], 1));
            np_refds[r] = 0;
        }
        r = r + 1;
    }
    if np_rxfd != 0 {
        sys_close(wsub(np_rxfd, 1));
        np_rxfd = 0;
    }
    return 0;
}

// TL_NRECV (node/val_glue.tl vg_nsend, after the senders): n receivers
// (1..NR_MAX), each owning the members i with i mod n == r; the control
// slots and headers faulted in here, an eventfd for each and one for
// np_poll, and each cloned. Members already connected are handed over. n
// when they run, 0 when none could start (this process keeps reading).
fn np_nr_start(n: u64) -> u64 {
    // beside the senders only (np_drop's send paths never run here then)
    if np_nr != 0 || np_rgone != 0 || np_nq != 1 || np_c[0] == 0 || n == 0 || n > NR_MAX || np_sh == 0 {
        return 0;
    }
    // the control slots and every receiver's header present in this
    // process (it writes them), and the rings it reads
    np_touch(NR_OFF, NR_BOFF - NR_OFF, 1);
    let r = 0;
    while r < n && r < NR_MAX fuel NR_MAX {
        np_touch(NR_BOFF + NR_STEP * r, NR_STEP, 1);
        np_rown[r] = 0;
        np_rtl[r] = 0;
        r = r + 1;
    }
    let i = 0;
    while i < NP_MAX fuel NP_MAX {
        np_rreq[i] = 0;
        let o = i % n;
        if o < NR_MAX {
            np_rown[o] = np_rown[o] | (1 << i);
        }
        i = i + 1;
    }
    let x = np_qsys(290, 0);
    if sk_bad(x) {
        return 0;
    }
    np_rxfd = wadd(x, 1);
    r = 0;
    while r < n && r < NR_MAX fuel NR_MAX {
        let e = np_qsys(290, 0);
        if sk_bad(e) {
            nr_efds_close(r);
            return 0;
        }
        np_refds[r] = wadd(e, 1);
        r = r + 1;
    }
    // nothing buffered twice: a receiver never writes stdout
    flush();
    let me = np_qsys(39, 0);
    np_rcn = 0;
    r = 0;
    while r < n && r < NR_MAX fuel NR_MAX {
        let pid = np_qsys(56, 0);
        if pid == 0 {
            ly_child();
            nr_run(me, r, n);
            // never reached: nr_run exits
            exit(0);
        }
        if sk_bad(pid) {
            nr_killall();
            nr_efds_close(n);
            np_rcn = 0;
            return 0;
        }
        np_rpids[r] = pid;
        np_rrip[r] = 0;
        r = r + 1;
        np_rcn = r;
    }
    let up = 0;
    let k = 0;
    while k < NQ_UP_MS && up < n fuel NQ_UP_MS {
        k = k + 1;
        up = 0;
        r = 0;
        while r < n && r < NR_MAX fuel NR_MAX {
            up = wadd(up, nr_r(nr_hw(r, NR_READY)));
            r = r + 1;
        }
        if up < n {
            if nr_gone() == 1 {
                break;
            }
            sk_sleep_ms(1);
        }
    }
    if up < n {
        nr_killall();
        nr_efds_close(n);
        np_rcn = 0;
        return 0;
    }
    np_nr = 1;
    i = 0;
    while i < NP_MAX fuel NP_MAX {
        if np_fd[i] != U64_ALL {
            nr_take(i);
        }
        i = i + 1;
    }
    return n;
}

// --- in a receiver ---

// A receiver: its members' control slots, each new request carried out
// and acked.
fn nr_ctl() -> u64 {
    let i = 0;
    while i < NP_MAX fuel NP_MAX {
        if ((np_rmine >> i) & 1) == 1 {
            let q = nr_r(nr_cs(i, NR_CREQ));
            if q != np_rack[i] {
                if (q & NR_DROPB) != 0 {
                    // after the ack np_poll closes the socket: never read again
                    np_fd[i] = U64_ALL;
                    np_rn[i] = 0;
                } else {
                    ns_copy(np_g_c(i), mem_sl(np_qsh(), NP_SHALL, nr_cs(i, NR_CST), NS_BYTES), NS_BYTES);
                    np_fd[i] = nr_r(nr_cs(i, NR_CFD));
                    np_gen[i] = q;
                    let crn = nr_r(nr_cs(i, NR_CRN));
                    if crn > NP_RCAP {
                        crn = 0;
                    }
                    np_rfirst[i] = 0;
                    np_rn[i] = crn;
                }
                np_rblk[i] = 0;
                np_rack[i] = q;
                nr_w(nr_cs(i, NR_CACK), q);
            }
        }
        i = i + 1;
    }
    return 0;
}

// np_poll's side: the current message's attached hash j (TL_RXHX) into
// d (32 bytes), read in its entry (the receiver nr_one took it from): 1,
// else 0 (no such hash).
@span(d, 32) fn np_hx_get(j: u64, d: u64) -> u64 {
    let r1 = np_rcur;
    let sz = np_rcsz;
    if j >= np_hxn || r1 == 0 || r1 > NR_MAX || sz > NR_RING || np_hxo > NR_RING - sz {
        return 0;
    }
    let s = mem_sl(nr_ent(r1 - 1, np_hxo, sz), sz, wadd(np_hxb, wmul(32, j)), 32);
    mem_st64(d, 4, 0, mem_ld64(s, 4, 0));
    mem_st64(d, 4, 1, mem_ld64(s, 4, 1));
    mem_st64(d, 4, 2, mem_ld64(s, 4, 2));
    mem_st64(d, 4, 3, mem_ld64(s, 4, 3));
    return 1;
}

// A receiver: the ring offset where an entry of sz bytes goes (a WRAP
// written first when it does not fit before the ring's end); U64_ALL when
// the ring has no such room yet.
fn nr_room(sz: u64) -> u64 {
    let hd = np_rhd;
    let used = wsub(hd, np_rct);
    if used > NR_RING || sz > NR_RING {
        return U64_ALL;
    }
    let o = hd % NR_RING;
    let pad = 0;
    if sz > NR_RING - o {
        pad = NR_RING - o;
    }
    if pad + sz > NR_RING - used {
        np_rct = nr_r(nr_hw(np_rme, NR_TAIL));
        used = wsub(hd, np_rct);
        if used > NR_RING || pad + sz > NR_RING - used {
            return U64_ALL;
        }
    }
    if pad > 0 {
        let e = nr_ent(np_rme, o, NR_EH);
        mem_st64(e, 8, 0, NR_K_WRAP);
        np_rhd = wadd(hd, pad);
        return 0;
    }
    return o;
}

// A receiver: bytes from member i (np_read's steps, the plaintext opened
// into a ring entry): 1 when it made progress (bytes read or a record
// done), 2 when its whole record waits for ring room, 0 otherwise.
@run(report) @input @pre(i < NP_MAX) fn nr_read(i: u64) -> u64 {
    let b = np_g_rb(i);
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
        // never: np_rlen bounds the record
        np_drop(i);
        return 0;
    }
    if rn < total {
        let tr = 0;
        if np_pf_on == 1 {
            tr = sk_now_us();
        }
        let r = np_rd(np_fd[i], b + rn, total - rn);
        if np_pf_on == 1 {
            np_pf_add(NP_PF_RD, tr);
        }
        if r == U64_ALL {
            np_drop(i);
            return 0;
        }
        if r > total - rn {
            // never: recv returns at most what it was asked for
            np_drop(i);
            return 0;
        }
        if r == 0 {
            return 0;
        }
        if rn == 0 {
            np_rfirst[i] = sk_now_us();
        }
        np_rn[i] = rn + r;
        if fl == NS_FAIL {
            fl = np_rlen(i);
            if fl == 0 {
                return 0;
            }
            if fl == NS_FAIL {
                return 1;
            }
            total = np_total(fl);
        }
        if np_rn[i] < total {
            return 1;
        }
    }
    if fl > NP_CAP + 16 || fl < 16 {
        // never: np_rlen dropped such a header
        np_drop(i);
        return 0;
    }
    let fz = fl;
    let sz = nr_size(fz);
    let sx = sz;
    if np_rxhx == 1 && fz >= NR_HXMIN && fz <= NP_RCAP - fz / 4 {
        // room for the hashes of a block part's records (one per 128
        // bytes: n4's transfers take ~160 apiece)
        sx = nr_size(fz + fz / 4);
    }
    let o = nr_room(sx);
    if o == U64_ALL {
        if np_rblk[i] == 0 {
            np_rfull = mem_inc(np_rfull);
        }
        np_rblk[i] = 1;
        return 2;
    }
    np_rblk[i] = 0;
    let p = nr_ent(np_rme, o, sz);
    let pt = mem_sl(p, sz, NR_EH, fz);
    let to = 0;
    if np_pf_on == 1 {
        to = sk_now_us();
    }
    let n = ns_open1(np_g_c(i), mem_at(b, NP_RCAP, ns_vlen), fz, pt);
    if np_pf_on == 1 {
        np_pf_add(NP_PF_OPEN, to);
    }
    np_rn[i] = 0;
    if n == NS_FAIL {
        np_bad = mem_inc(np_bad);
        np_drop(i);
        return 0;
    }
    if n > fz {
        // never: a record's plaintext is its frame less the tag
        np_drop(i);
        return 0;
    }
    let ps = mem_sl(pt, fz, 0, n);
    if pp_decode(ps, n, NP_CAP) == 0 {
        np_bad = mem_inc(np_bad);
        return 1;
    }
    if pp_kind == 1 {
        np_pings = mem_inc(np_pings);
        return 1;
    }
    let ch = pp_ch;
    let mo = pp_off;
    let ml = pp_len;
    let ep = 0;
    if ch <= 2 || ch == 5 {
        if np_mux(ps, n, mo, ml) == 0 {
            np_bad = mem_inc(np_bad);
            return 1;
        }
        ep = pp_sub;
        mo = mo + pp_off;
        ml = pp_len;
    }
    let e = mem_sl(p, sz, 0, NR_EH);
    let n2 = n;
    let w6 = np_rfirst[i];
    let w7 = sk_now_us();
    let fx = 0;
    let ho = wadd(n, 31) / 32 * 32;
    if ch == 6 && sx > sz && ml >= 2 && mo <= n && ml <= n - mo {
        let hl = ml;
        let hs = sx;
        let hm = mem_sl(ps, n, mo, hl);
        let hq = nr_ent(np_rme, o, hs);
        let r = np_rx_hx(hm, hl, hq, hs, wadd(NR_EH, ho));
        let hk = r & 65535;
        let to = r >> 16;
        if hk > 0 && wadd(wadd(NR_EH, ho), wmul(32, hk)) <= sx && to <= ml {
            n2 = wadd(ho, wmul(32, hk));
            w6 = ho;
            w7 = hk | (wadd(mo, to) << 32);
            fx = NR_F_HX;
        }
    }
    mem_st64(e, 8, 0, NR_K_DATA | (i << 8) | fx);
    mem_st64(e, 8, 1, n2);
    mem_st64(e, 8, 2, ch);
    mem_st64(e, 8, 3, ep);
    mem_st64(e, 8, 4, mo);
    mem_st64(e, 8, 5, ml);
    mem_st64(e, 8, 6, w6);
    mem_st64(e, 8, 7, w7);
    np_rhd = wadd(np_rhd, nr_size(n2));
    nr_w(nr_hw(np_rme, NR_HEAD), np_rhd);
    np_msgs = mem_inc(np_msgs);
    mfence();
    if nr_r(nr_hw(np_rme, NR_CSLEEP)) != 0 {
        np_rkicks = mem_inc(np_rkicks);
        nr_kick(np_rxfd);
    }
    return 1;
}

// A receiver: member i read until its socket has nothing more now (at most
// NR_BURST records, so one member's flood leaves the others room); 1 when
// a record waits for ring room.
@pre(i < NP_MAX) fn nr_pump(i: u64) -> u64 {
    let k = 0;
    while k < 128 fuel 128 {
        if np_fd[i] == U64_ALL {
            return 0;
        }
        let v = nr_read(i);
        if v == 2 {
            return 1;
        }
        if v == 0 {
            return 0;
        }
        k = k + 1;
    }
    return 0;
}

// A receiver: its counters into its header words (np_nr_stat); its minor
// faults read again each NQ_FMS.
fn nr_export() -> u64 {
    let now = sk_now_ms();
    if now >= mem_add(np_rfms, NQ_FMS) {
        np_rfms = now;
        np_rflt = wsub(np_minflt(), np_rflt0);
    }
    let b = nr_hw(np_rme, NR_ST);
    nr_w(b, np_pf_us[NP_PF_RD]);
    nr_w(b + 8, np_pf_n[NP_PF_RD]);
    nr_w(b + 16, np_pf_us[NP_PF_OPEN]);
    nr_w(b + 24, np_pf_n[NP_PF_OPEN]);
    nr_w(b + 32, np_msgs);
    nr_w(b + 40, np_pings);
    nr_w(b + 48, np_bad);
    nr_w(b + 56, np_rfull);
    nr_w(b + 64, np_rwakes);
    nr_w(b + 72, np_rkicks);
    nr_w(b + 80, np_qdead);
    nr_w(b + 88, np_rflt);
    return 0;
}

// Receiver r of n (np_nr_start's clone; ppid the process that cloned it):
// owns the members i with i mod n == r, none until their TAKE; faults in
// its ring and its members' receive buffers, then sleeps in poll(2) on its
// eventfd and its members' sockets (NQ_NAP ms at most), carries out its
// control requests and reads every member whose socket has bytes. Exits
// when its parent is gone; never returns.
@run fn nr_run(ppid: u64, r: u64, n: u64) -> u64 {
    np_nr = 2;
    // np_drop here gives a member up as a sender does (nq_cgone)
    np_nq = 2;
    if r >= NR_MAX || n > NR_MAX {
        np_qsys(231, 70);
        return 0;
    }
    np_rme = r;
    np_rcn = n;
    np_rmine = np_rown[r];
    np_refd = np_refds[r];
    np_msgs = 0;
    np_pings = 0;
    np_bad = 0;
    np_qdead = 0;
    let i = 0;
    while i < NP_MAX fuel NP_MAX {
        np_fd[i] = U64_ALL;
        np_rn[i] = 0;
        np_rblk[i] = 0;
        np_rack[i] = 0;
        np_gen[i] = 0;
        i = i + 1;
    }
    i = 0;
    while i < NP_PF_NB && i < 12 fuel 12 {
        np_pf_us[i] = 0;
        np_pf_n[i] = 0;
        i = i + 1;
    }
    i = 0;
    while i < NP_MAX fuel NP_MAX {
        if ((np_rmine >> i) & 1) == 1 {
            np_touch(NP_ROFF + i * NP_RCAP, NP_RCAP, 1);
        }
        i = i + 1;
    }
    np_touch(NR_OFF, NR_BOFF - NR_OFF, 0);
    np_touch(NR_BOFF + NR_STEP * r, NR_STEP, 1);
    np_rhd = nr_r(nr_hw(r, NR_HEAD));
    np_rct = nr_r(nr_hw(r, NR_TAIL));
    np_rflt0 = np_minflt();
    np_rfms = sk_now_ms();
    nr_w(nr_hw(r, NR_READY), 1);
    let blk = 0;
    let nap = NQ_NAP;
    let it = 0;
    while it < NQ_FUEL fuel NQ_FUEL {
        it = it + 1;
        // poll(2): the eventfd, and every member of its with no record
        // waiting for room
        np_put_pfd(0, wsub(np_refd, 1), 1);
        np_pidx[0] = U64_ALL;
        let k = 1;
        i = 0;
        while i < NP_MAX && k < 25 fuel NP_MAX {
            if np_fd[i] != U64_ALL && np_rblk[i] == 0 {
                np_put_pfd(k, np_fd[i], 1);
                np_pidx[k] = i;
                k = k + 1;
            }
            i = i + 1;
        }
        np_rwakes = mem_inc(np_rwakes);
        let pr = np_pollfds(k, nap);
        nap = NQ_NAP;
        if np_qsys(110, 0) != ppid {
            np_qsys(231, 0);
        }
        nr_ctl();
        if sk_bad(pr) == 0 && pr != 0 {
            let q = 0;
            while q < k && q < 25 fuel 25 {
                if np_pfd[8 * q + 6] != 0 {
                    let x = np_pidx[q];
                    if x == U64_ALL {
                        nr_drain(np_refd);
                    } else if x < NP_MAX && np_fd[x] != U64_ALL {
                        nr_pump(x);
                    }
                }
                q = q + 1;
            }
        }
        // records that waited for ring room
        blk = 0;
        i = 0;
        while i < NP_MAX fuel NP_MAX {
            if np_fd[i] != U64_ALL && np_rblk[i] == 1 {
                if nr_pump(i) == 1 {
                    blk = 1;
                }
            }
            i = i + 1;
        }
        if blk == 1 {
            nr_w(nr_hw(r, NR_FULL), 1);
            mfence();
            // np_poll gave bytes back meanwhile: try again at once
            if nr_r(nr_hw(r, NR_TAIL)) != np_rct {
                nr_w(nr_hw(r, NR_FULL), 0);
                nap = 0;
            }
        } else {
            nr_w(nr_hw(r, NR_FULL), 0);
        }
        nr_export();
    }
    np_qsys(231, 0);
    return 0;
}


unitless np_bcast.epoch "the message's Epoch, kept u64: tl0c inlines np_bcast and binds a literal or lone-local argument only to a parameter spelled u64 (tl0c/gen.tl il_pu64), so a unit here changes the node ELF";
unitless np_send0.epoch "the message's Epoch, kept u64: tl0c inlines np_send0 and binds a literal or lone-local argument only to a parameter spelled u64 (tl0c/gen.tl il_pu64), so a unit here changes the node ELF";
unitless nq_size.len "the entry's Len, kept u64: tl0c inlines nq_size and binds a literal or lone-local argument only to a parameter spelled u64 (tl0c/gen.tl il_pu64), so a unit here changes the node ELF";
@deterministic;
@kinds("compares NQ_ kinds as numbers: those families are not enums yet");
