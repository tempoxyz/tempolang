// devp2p peers for the validator: eth/68 over RLPx to reth-based tempo
// nodes, so a tempolang validator and tempo validators share one mempool.
// Non-blocking, polled from the validator's loop (node/val_glue.tl
// node_idle, between the commonware network's polls), with every socket
// read and written with MSG_DONTWAIT and the handshakes run as state
// machines over per-connection buffers, so a slow, silent or dead peer
// costs the loop no more than the bytes it moves.
//
// Build: ... rlp.tl crypto/(sha256 hmac_sha256 aes aes_ctr keccak keccak_f
// keccak_stream secp256k1 secp256k1_sign secp256k1_ecdh).tl net/sock.tl
// net/ecies.tl net/rlpx.tl net/snappy.tl net/forkid.tl net/devp2p.tl
// net/dpeers.tl, and three hooks the program defines:
//   node_dw_have(h32) -> 1 when the pool already holds the transaction
//   node_dw_get(h32) -> its raw length (dw_gp = its bytes), 0 unknown
//   node_dw_tx(raw, n) -> 1 when a peer's transaction entered the pool
//   node_dw_live(i) a connection turned live: the program announces its
//       pool to that peer alone (dw_ann_add for each transaction, then
//       dw_ann_to(i)), so a peer that reconnects learns what it missed
// Names dw_.
//
//   dw_config(line, n) -> 0 | 1     one "D" line of the node input, without
//       the tag: "key PATH" (the node key: 64 hex digits, as reth's
//       --p2p-secret-key and a localnet's enode.key; created, mode 0600,
//       when missing, so the enode stays the same across restarts), "port
//       N" (listen on 0.0.0.0:N), "peer enode://HEX@IP:PORT" (dial it and
//       keep it dialed), "forks gtime b0,t123,..." (the genesis timestamp
//       and every block and time activation, for the EIP-2124 fork id),
//       "net N" (the network id; default the chain id)
//   dw_start(genesis32, chain) -> 0 | 1   after the config: 1 when the key
//       or the listener failed
//   dw_set_head(hash32, number)     the Status head (the finalized tip)
//   dw_poll(now)                    accepts, dials, handshakes, reads and
//       answers what is ready, flushes the announcements; never waits
//   dw_announce(raw, n, h32)        a transaction the pool turned pending
//       (and did not get from a devp2p peer): announced to every live peer
//       in the next poll's NewPooledTransactionHashes
//
// What a live peer gets: Pong for Ping, Ping every 15 s, empty answers to
// header, body and receipt requests (the validator serves no chain over
// devp2p), PooledTransactions from the pool for GetPooledTransactions
// (2 MiB at most, unknown hashes left out), and our announcements. What it
// sends: Transactions and PooledTransactions go to node_dw_tx;
// NewPooledTransactionHashes are requested (GetPooledTransactions, 256 a
// request) unless the pool holds them or one was requested in the last
// 10 s. A peer whose Status has another genesis, network or an
// incompatible fork id, a second connection with a key already live, a
// handshake past 10 s, 90 s without a message or 30 s of an output buffer
// that does not drain is disconnected. Targets are redialed every 5 s while
// no connection (either way) carries their key; a dial refused, unreachable
// or not connected within 10 s counts in dw_n_dfail, not in dw_n_bad. The
// listener takes at most DW_RATE_N connections an address in
// DW_RATE_MS (more are closed at once: dw_n_rate). Memory is fixed per slot
// (DW_MAX connections: 4 MiB in, 8 MiB out, the RLPx contexts reused).
// scripts/mixnet/up.sh (TL_DEVP2P, default 1) gives each full-state tl
// validator its slot's key and port and every other slot's enode;
// scripts/mixnet/devp2p.sh checks the shared mempool.

const DW_MAX = 16;
const DW_TGT = 16;
const DW_IN = 4194432;
const DW_OUT = 8388608;
const DW_BLD = 2228224;
const DW_REPLY = 2097152;
const DW_ANN = 4096;
const DW_WANT = 4096;
const DW_REQ = 256;
const DW_RATE_N = 32;       // accepted connections an address ...
const DW_RATE_MS = 10000;   // ... in this window
const DW_RIP = 32;          // addresses the limit tracks (the oldest replaced)
const DW_HS_MS = 10000;
const DW_IDLE_MS = 90000;
const DW_PING_MS = 15000;
const DW_DIAL_MS = 5000;
const DW_STUCK_MS = 30000;
const DW_RECENT_MS = 10000;
const DW_RT = 65536;
const DW_EAGAIN = 18446744073709551605;
const DW_EINTR = 18446744073709551612;
const DW_EINPROGRESS = 18446744073709551501;
const DW_DW = 64;
const DW_DWNS = 16448;

const DW_FREE = 0;
const DW_CONN = 1;      // dialing: waiting for the connect
const DW_ACKW = 2;      // auth sent, waiting for ack
const DW_AUTHW = 3;     // accepted, waiting for auth
const DW_HELLO = 4;     // Hello sent, waiting for theirs
const DW_STATUS = 5;    // Status sent, waiting for theirs
const DW_LIVE = 6;

var dw_on: u64;
var dw_cfg: u64;
var dw_kpath: [u8; 512];
var dw_haskey: u64;
var dw_lport: u64;
var dw_lfd: u64;
var dw_priv: [u8; 32];
var dw_pub: [u8; 64];
var dw_gen: [u8; 32];
var dw_gtime: u64;
var dw_net: u64;
var dw_head: [u8; 32];
var dw_headn: u64;
var dw_fd: [u64; DW_MAX];
var dw_st: [u64; DW_MAX];
var dw_c: [u64; DW_MAX];
var dw_ib: [u64; DW_MAX];
var dw_in: [u64; DW_MAX];
var dw_fsz: [u64; DW_MAX];
var dw_ob: [u64; DW_MAX];
var dw_oh: [u64; DW_MAX];
var dw_ot: [u64; DW_MAX];
var dw_t0: [u64; DW_MAX];
var dw_last: [u64; DW_MAX];
var dw_ping: [u64; DW_MAX];
var dw_moved: [u64; DW_MAX];
var dw_tg: [u64; DW_MAX];
var dw_out: [u64; DW_MAX];
var dw_hask: [u64; DW_MAX];
var dw_tp: [u64; DW_MAX];      // the peer offered tempo/1
var dw_keys: [u8; 1024];
var dw_tkey: [u8; 1024];
var dw_tip: [u64; DW_TGT];
var dw_tport: [u64; DW_TGT];
var dw_tnext: [u64; DW_TGT];
@capacity(DW_TGT, full) var dw_nt: u64;
var dw_ah: u64;
var dw_aty: [u8; DW_ANN];
var dw_asz: [u64; DW_ANN];
@capacity(DW_ANN, drop) var dw_an: u64;
var dw_want: u64;
@capacity(DW_WANT, drop) var dw_wn: u64;
var dw_rtag: u64;
var dw_rtime: u64;
var dw_bld: u64;
var dw_rid: u64;
var dw_rnd: [u8; 512];
var dw_pfd: [u8; 160];
var dw_pmap: [u64; 20];
var dw_kb: [u8; 4096];
var dw_one: [u8; 8];
var dw_sol: [u8; 16];
var dw_gp: u64;
var dw_now: u64;
// counters
var dw_n_in: u64;          // connections accepted
var dw_n_out: u64;         // dials started
var dw_n_live: u64;        // live now
var dw_n_lived: u64;       // ever live
var dw_n_drop: u64;
var dw_n_dup: u64;         // second connections with a live key
var dw_n_bad: u64;         // handshake, MAC, Status or framing failures
var dw_n_aout: u64;        // hashes announced (to each peer once)
var dw_n_ain: u64;         // hashes announced to us
var dw_n_req: u64;         // hashes requested
var dw_n_txin: u64;        // transactions received
var dw_n_txnew: u64;       // of those, new to the pool
var dw_n_served: u64;      // transactions served
var dw_n_adrop: u64;       // announcements dropped (queue full)
var dw_disc_last: u64;     // the last Disconnect reason a peer sent
var dw_n_dfail: u64;       // dials that failed: refused, unreachable, connect timed out
var dw_n_rate: u64;        // accepted connections closed by the per-address limit
var dw_n_apool: u64;       // pool hashes announced to peers that turned live
var dw_rip: [u64; DW_RIP]; // the limit's addresses (IPv4 + 1, 0: unused)
var dw_rt0: [u64; DW_RIP]; // their window's start
var dw_rcnt: [u64; DW_RIP];
var dw_aaddr: [u8; 16];    // accept4's peer address
var dw_alen: [u8; 8];

fn dw_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// dst = src[0..n] (dst <= src or apart: a forward copy).
fn dw_mv(dst: u64, src: u64, n: u64) -> u64 {
    let i = 0;
    while i + 8 <= n fuel 1099511627776 {
        store64(dst + i, load64(src + i));
        i = i + 8;
    }
    while i < n fuel 8 {
        store8(dst + i, load8(src + i));
        i = i + 1;
    }
    return 0;
}

@total fn dw_nib(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    if c >= 'A' && c <= 'F' {
        return c - 'A' + 10;
    }
    return 255;
}

// n bytes from 2n hex digits at s into dst: 1, or 0 on a non-digit.
fn dw_unhex(s: u64, n: u64, dst: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        let h = dw_nib(load8(s + 2 * i));
        let l = dw_nib(load8(s + 2 * i + 1));
        if h > 15 || l > 15 {
            return 0;
        }
        store8(dst + i, h * 16 + l);
        i = i + 1;
    }
    return 1;
}

var dw_hx: [u8; 16] = "0123456789abcdef";
fn dw_tohex(src: u64, n: u64, dst: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        store8(dst + 2 * i, dw_hx[load8(src + i) >> 4]);
        store8(dst + 2 * i + 1, dw_hx[load8(src + i) & 15]);
        i = i + 1;
    }
    return 2 * n;
}

// --- config -----------------------------------------------------------------

var dw_w_key: [u8; 8] = "key";
var dw_w_port: [u8; 8] = "port";
var dw_w_peer: [u8; 8] = "peer";
var dw_w_forks: [u8; 8] = "forks";
var dw_w_net: [u8; 8] = "net";
var dw_w_enode: [u8; 16] = "enode://";

fn dw_word(s: u64, n: u64, w: u64) -> u64 {
    let i = 0;
    while load8(w + i) != 0 fuel 16 {
        if i >= n || load8(s + i) != load8(w + i) {
            return 0;
        }
        i = i + 1;
    }
    if i < n && load8(s + i) != ' ' {
        return 0;
    }
    return 1;
}

// A decimal at s[*p..e]: the value, *p moved past it (dw_cp).
var dw_cp: u64;
fn dw_dec(s: u64, e: u64) -> u64 {
    let v = 0;
    while dw_cp < e && load8(s + dw_cp) >= '0' && load8(s + dw_cp) <= '9' fuel 32 {
        v = v * 10 + load8(s + dw_cp) - '0';
        dw_cp = dw_cp + 1;
    }
    return v;
}

fn dw_sp(s: u64, e: u64) -> u64 {
    while dw_cp < e && load8(s + dw_cp) == ' ' fuel 4096 {
        dw_cp = dw_cp + 1;
    }
    return 0;
}

// "enode://HEX@A.B.C.D:PORT[?...]" at s[dw_cp..e] -> a dial target.
@must
fn dw_enode(s: u64, e: u64) -> u64 {
    if e - dw_cp >= 8 && dw_eq(s + dw_cp, bufaddr(dw_w_enode), 8) == 1 {
        dw_cp = dw_cp + 8;
    }
    if dw_nt >= DW_TGT || e - dw_cp < 129 {
        return 1;
    }
    if dw_unhex(s + dw_cp, 64, bufaddr(dw_tkey) + 64 * dw_nt) == 0 || load8(s + dw_cp + 128) != '@' {
        return 1;
    }
    dw_cp = dw_cp + 129;
    let ip = 0;
    let k = 0;
    while k < 4 fuel 4 {
        ip = (ip << 8) | (dw_dec(s, e) & 255);
        if k < 3 {
            if dw_cp >= e || load8(s + dw_cp) != '.' {
                return 1;
            }
            dw_cp = dw_cp + 1;
        }
        k = k + 1;
    }
    if dw_cp >= e || load8(s + dw_cp) != ':' {
        return 1;
    }
    dw_cp = dw_cp + 1;
    dw_tip[dw_nt] = ip;
    dw_tport[dw_nt] = dw_dec(s, e);
    dw_tnext[dw_nt] = 0;
    dw_nt = dw_nt + 1;
    return 0;
}

fn dw_config(s: u64, n: u64) -> u64 {
    dw_cfg = 1;
    dw_cp = 0;
    dw_sp(s, n);
    let w = s + dw_cp;
    let wn = n - dw_cp;
    if dw_word(w, wn, bufaddr(dw_w_key)) == 1 {
        dw_cp = dw_cp + 3;
        dw_sp(s, n);
        let k = 0;
        while dw_cp < n && load8(s + dw_cp) != ' ' && k < 500 fuel 512 {
            dw_kpath[k] = load8(s + dw_cp);
            k = k + 1;
            dw_cp = dw_cp + 1;
        }
        dw_kpath[k] = 0;
        dw_haskey = 1;
        return 0;
    }
    if dw_word(w, wn, bufaddr(dw_w_port)) == 1 {
        dw_cp = dw_cp + 4;
        dw_sp(s, n);
        dw_lport = dw_dec(s, n);
        return 0;
    }
    if dw_word(w, wn, bufaddr(dw_w_peer)) == 1 {
        dw_cp = dw_cp + 4;
        dw_sp(s, n);
        return dw_enode(s, n);
    }
    if dw_word(w, wn, bufaddr(dw_w_net)) == 1 {
        dw_cp = dw_cp + 3;
        dw_sp(s, n);
        dw_net = dw_dec(s, n);
        return 0;
    }
    if dw_word(w, wn, bufaddr(dw_w_forks)) == 1 {
        dw_cp = dw_cp + 5;
        dw_sp(s, n);
        dw_gtime = dw_dec(s, n);
        dw_sp(s, n);
        fi_reset();
        while dw_cp < n fuel 256 {
            let kind = load8(s + dw_cp);
            dw_cp = dw_cp + 1;
            let v = dw_dec(s, n);
            if kind == 't' {
                fi_add_time(v);
            } else if kind == 'b' {
                fi_add_block(v);
            } else {
                return 1;
            }
            if dw_cp < n && load8(s + dw_cp) == ',' {
                dw_cp = dw_cp + 1;
            } else {
                break;
            }
        }
        return 0;
    }
    return 1;
}

// The node key at dw_kpath: 0 read, 1 created, 2 unreadable or invalid.
fn dw_key() -> u64 {
    let b = bufaddr(dw_kb);
    let n = sys_read_file(bufaddr(dw_kpath), b, 4000);
    if n != U64_ALL {
        let p = 0;
        if n >= 2 && load8(b) == '0' && load8(b + 1) == 'x' {
            p = 2;
        }
        if n < p + 64 || dw_unhex(b + p, 32, bufaddr(dw_priv)) == 0 {
            return 2;
        }
        if ei_pub(bufaddr(dw_priv), bufaddr(dw_pub)) == 0 {
            return 2;
        }
        return 0;
    }
    let ok = 0;
    let t = 0;
    while ok == 0 && t < 64 fuel 64 {
        sk_random(bufaddr(dw_priv), 32);
        ok = ei_pub(bufaddr(dw_priv), bufaddr(dw_pub));
        t = t + 1;
    }
    if ok == 0 {
        return 2;
    }
    dw_tohex(bufaddr(dw_priv), 32, b);
    let fd = sys_open(bufaddr(dw_kpath), O_WRONLY_CREAT_TRUNC, 384);
    if slt(fd, 0) == 1 {
        return 2;
    }
    let w = sys_write_all(fd, b, 64);
    sys_close(fd);
    let i = 0;
    while i < 64 fuel 64 {
        store8(b + i, 0);
        i = i + 1;
    }
    if w != 0 {
        return 2;
    }
    return 1;
}

// --- sockets ----------------------------------------------------------------

fn dw_rd(fd: u64, buf: u64, n: u64) -> u64 {
    let r = syscall6(45, fd, buf, n, DW_DW, 0, 0);
    if r == DW_EAGAIN || r == DW_EINTR {
        return 0;
    }
    if sk_bad(r) || r == 0 {
        return U64_ALL;
    }
    return r;
}

fn dw_wr(fd: u64, buf: u64, n: u64) -> u64 {
    let r = syscall6(44, fd, buf, n, DW_DWNS, 0, 0);
    if r == DW_EAGAIN || r == DW_EINTR {
        return 0;
    }
    if sk_bad(r) || r == 0 {
        return U64_ALL;
    }
    return r;
}

fn dw_nodelay(fd: u64) -> u64 {
    dw_one[0] = 1;
    // IPPROTO_TCP 6, TCP_NODELAY 1
    syscall6(54, fd, 6, 1, bufaddr(dw_one), 4, 0);
    return 0;
}

fn dw_listen(port: u64) -> u64 {
    // SOCK_STREAM | SOCK_NONBLOCK
    let fd = syscall6(41, 2, 2049, 0, 0, 0, 0);
    if sk_bad(fd) {
        return 1;
    }
    dw_one[0] = 1;
    syscall6(54, fd, 1, 2, bufaddr(dw_one), 4, 0);
    if sk_bad(syscall6(49, fd, sk_sockaddr(0, port), 16, 0, 0, 0)) || sk_bad(syscall6(50, fd, 64, 0, 0, 0, 0)) {
        sys_close(fd);
        return 1;
    }
    dw_lfd = fd;
    return 0;
}

// --- slots ------------------------------------------------------------------

// A free slot with its buffers (allocated once) and a fresh RLPx state
// (keeping its cipher and MAC contexts), or U64_ALL.
fn dw_slot(now: u64) -> u64 {
    let i = 0;
    while i < DW_MAX fuel DW_MAX {
        if dw_st[i] == DW_FREE {
            if dw_ib[i] == 0 {
                dw_ib[i] = arena_alloc(DW_IN);
                dw_ob[i] = arena_alloc(DW_OUT);
                dw_c[i] = arena_alloc(RX_SIZE);
                let k = 0;
                while k < RX_SIZE fuel RX_SIZE {
                    store8(dw_c[i] + k, 0);
                    k = k + 1;
                }
            }
            let c = dw_c[i];
            let k = 0;
            while k < RX_ENC fuel RX_ENC {
                store8(c + k, 0);
                k = k + 1;
            }
            k = RX_INIT;
            while k < RX_AUTH fuel RX_AUTH {
                store8(c + k, 0);
                k = k + 1;
            }
            rx_cp(c + RX_PRIV, bufaddr(dw_priv), 32);
            rx_cp(c + RX_PUB, bufaddr(dw_pub), 64);
            // the ephemeral key and nonce: random (a key below n)
            let ok = 0;
            let t = 0;
            while ok == 0 && t < 64 fuel 64 {
                sk_random(c + RX_EPRIV, 32);
                ok = ei_pub(c + RX_EPRIV, c + RX_EPUB);
                t = t + 1;
            }
            sk_random(c + RX_NONCE, 32);
            dw_in[i] = 0;
            dw_fsz[i] = U64_ALL;
            dw_oh[i] = 0;
            dw_ot[i] = 0;
            dw_t0[i] = now;
            dw_last[i] = now;
            dw_ping[i] = now;
            dw_moved[i] = now;
            dw_tg[i] = U64_ALL;
            dw_out[i] = 0;
            dw_hask[i] = 0;
            return i;
        }
        i = i + 1;
    }
    return U64_ALL;
}

// 48 ECIES bytes (a scalar below n, then the IV) and pad bytes of padding.
fn dw_ecies_rnd() -> u64 {
    let ok = 0;
    let t = 0;
    let b = bufaddr(dw_rnd);
    while ok == 0 && t < 64 fuel 64 {
        sk_random(b, 300);
        ok = ei_pub(b, b + 400);
        t = t + 1;
    }
    return b;
}

fn dw_close(i: u64) -> u64 {
    if dw_st[i] == DW_LIVE {
        dw_n_live = dw_n_live - 1;
    }
    sys_close(dw_fd[i]);
    dw_st[i] = DW_FREE;
    dw_n_drop = dw_n_drop + 1;
    return 0;
}

// Write what the output buffer holds as the socket takes it; 1 when the
// peer failed (and was closed).
fn dw_flush(i: u64) -> u64 {
    let ob = dw_ob[i];
    while dw_oh[i] < dw_ot[i] fuel 1048576 {
        let w = dw_wr(dw_fd[i], ob + dw_oh[i], dw_ot[i] - dw_oh[i]);
        if w == U64_ALL {
            dw_close(i);
            return 1;
        }
        if w == 0 {
            break;
        }
        dw_oh[i] = dw_oh[i] + w;
        dw_moved[i] = dw_now;
    }
    if dw_oh[i] == dw_ot[i] {
        dw_oh[i] = 0;
        dw_ot[i] = 0;
        dw_moved[i] = dw_now;
    }
    return 0;
}

// Room for n more bytes in slot i's output buffer (compacting it): 1, or 0
// when they do not fit.
fn dw_room(i: u64, n: u64) -> u64 {
    if dw_ot[i] + n <= DW_OUT {
        return 1;
    }
    let used = dw_ot[i] - dw_oh[i];
    if used + n > DW_OUT {
        return 0;
    }
    dw_mv(dw_ob[i], dw_ob[i] + dw_oh[i], used);
    dw_oh[i] = 0;
    dw_ot[i] = used;
    return 1;
}

fn dw_queue(i: u64, p: u64, n: u64) -> u64 {
    if dw_room(i, n) == 0 {
        return 0;
    }
    dw_mv(dw_ob[i] + dw_ot[i], p, n);
    dw_ot[i] = dw_ot[i] + n;
    return 1;
}

// One message (id, payload) to slot i, sealed into its output buffer: 1
// queued, 0 dropped (no room: the stream stays whole).
fn dw_send(i: u64, id: u64, data: u64, n: u64) -> u64 {
    dp_bufs();
    if n > DP_CAP {
        return 0;
    }
    let c = dw_c[i];
    let k = rlp_put_u64(dp_tmp, id);
    if load64(c + RX_SNAPPY) == 1 {
        k = k + sn_encode(data, n, dp_tmp + k);
    } else {
        rx_cp(dp_tmp + k, data, n);
        k = k + n;
    }
    let need = 32 + rx_body_len(k);
    if dw_room(i, need) == 0 {
        return 0;
    }
    let f = rx_seal(c, dp_tmp, k, dw_ob[i] + dw_ot[i]);
    dw_ot[i] = dw_ot[i] + f;
    return 1;
}

// Disconnect (reason; 255: none) and close.
fn dw_drop(i: u64, reason: u64) -> u64 {
    if dw_st[i] >= DW_HELLO && reason != 255 {
        let b = bufaddr(dw_one);
        store8(b, 0xc1);
        store8(b + 1, reason);
        if dw_send(i, 1, b, 2) == 1 {
            if dw_flush(i) == 1 {
                return 0;
            }
        }
    }
    dw_close(i);
    return 0;
}

var dw_ping0: [u8; 8];
fn dw_hello(i: u64) -> u64 {
    dp_bufs();
    let n = dp_hello_tempo(dw_bld, bufaddr(dw_pub));
    dw_send(i, 0, dw_bld, n);
    dw_st[i] = DW_HELLO;
    return 0;
}

fn dw_status(i: u64) -> u64 {
    let fh = fi_compute(bufaddr(dw_gen), dw_gtime, dw_headn, dw_now / 1000);
    let n = dp_status(dw_bld, dw_net, bufaddr(dw_head), bufaddr(dw_gen), fh, fi_next);
    dw_send(i, 0x10, dw_bld, n);
    dw_st[i] = DW_STATUS;
    return 0;
}

// --- dialing and accepting --------------------------------------------------

fn dw_dial(t: u64) -> u64 {
    let fd = syscall6(41, 2, 2049, 0, 0, 0, 0);
    if sk_bad(fd) {
        dw_n_dfail = dw_n_dfail + 1;
        return 0;
    }
    let r = syscall6(42, fd, sk_sockaddr(dw_tip[t], dw_tport[t]), 16, 0, 0, 0);
    if sk_bad(r) && r != DW_EINPROGRESS {
        sys_close(fd);
        dw_n_dfail = dw_n_dfail + 1;
        return 0;
    }
    let i = dw_slot(dw_now);
    if i == U64_ALL {
        sys_close(fd);
        return 0;
    }
    dw_fd[i] = fd;
    dw_st[i] = DW_CONN;
    dw_tg[i] = t;
    dw_out[i] = 1;
    dw_hask[i] = 1;
    rx_cp(bufaddr(dw_keys) + 64 * i, bufaddr(dw_tkey) + 64 * t, 64);
    rx_cp(dw_c[i] + RX_RPUB, bufaddr(dw_tkey) + 64 * t, 64);
    dw_n_out = dw_n_out + 1;
    return 1;
}

// A dial's socket turned writable: the connect's result, then auth.
fn dw_connected(i: u64) -> u64 {
    let s = bufaddr(dw_sol);
    store64(s, 0);
    store64(s + 8, 4);
    syscall6(55, dw_fd[i], 1, 4, s, s + 8, 0);
    if load64(s) & 0xffffffff != 0 {
        dw_n_dfail = dw_n_dfail + 1;
        dw_close(i);
        return 0;
    }
    dw_nodelay(dw_fd[i]);
    let c = dw_c[i];
    let n = rx_auth(c, dw_ecies_rnd(), 200);
    if n == 0 || dw_queue(i, c + RX_AUTH, n) == 0 {
        dw_n_bad = dw_n_bad + 1;
        dw_close(i);
        return 0;
    }
    dw_st[i] = DW_ACKW;
    dw_t0[i] = dw_now;
    return dw_flush(i);
}

// 1 when the listener may take another connection from IPv4 address ip
// (DW_RATE_N in DW_RATE_MS).
fn dw_rate_ok(ip: u64) -> u64 {
    let j = 0;
    let old = 0;
    while j < DW_RIP fuel DW_RIP {
        if dw_rip[j] == ip + 1 {
            if dw_now >= dw_rt0[j] + DW_RATE_MS {
                dw_rt0[j] = dw_now;
                dw_rcnt[j] = 0;
            }
            dw_rcnt[j] = dw_rcnt[j] + 1;
            return dw_rcnt[j] <= DW_RATE_N;
        }
        if dw_rip[j] == 0 || (dw_rip[old] != 0 && dw_rt0[j] < dw_rt0[old]) {
            old = j;
        }
        j = j + 1;
    }
    dw_rip[old] = ip + 1;
    dw_rt0[old] = dw_now;
    dw_rcnt[old] = 1;
    return 1;
}

fn dw_accept() -> u64 {
    let k = 0;
    while k < 8 fuel 8 {
        // accept4(SOCK_NONBLOCK), with the peer's address
        store64(bufaddr(dw_alen), 16);
        let fd = syscall6(288, dw_lfd, bufaddr(dw_aaddr), bufaddr(dw_alen), 2048, 0, 0);
        if sk_bad(fd) {
            return 0;
        }
        let ip = dw_aaddr[4] | (dw_aaddr[5] << 8) | (dw_aaddr[6] << 16) | (dw_aaddr[7] << 24);
        if dw_rate_ok(ip) == 0 {
            dw_n_rate = dw_n_rate + 1;
            sys_close(fd);
            k = k + 1;
            continue;
        }
        let i = dw_slot(dw_now);
        if i == U64_ALL {
            sys_close(fd);
        } else {
            dw_nodelay(fd);
            dw_fd[i] = fd;
            dw_st[i] = DW_AUTHW;
            dw_n_in = dw_n_in + 1;
        }
        k = k + 1;
    }
    return 0;
}

// 1 when a connection (either way, any state) carries key k64.
fn dw_has_conn(k64: u64) -> u64 {
    let i = 0;
    while i < DW_MAX fuel DW_MAX {
        if dw_st[i] != DW_FREE && dw_hask[i] == 1 && dw_eq(bufaddr(dw_keys) + 64 * i, k64, 64) == 1 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// --- messages ---------------------------------------------------------------

// The transactions of the list at p..e (Transactions, or
// PooledTransactions' inner list) to node_dw_tx.
fn dw_txs(p: u64, e: u64) -> u64 {
    if rlp_list(p, e) != 0 {
        return 1;
    }
    let q = rd_off;
    let le = rd_end;
    while q < le fuel 1048576 {
        if rlp_hdr(q, le) != 0 {
            return 1;
        }
        let nx = rd_end;
        let raw = q;
        let n = rd_end - q;
        if rd_list == 0 {
            raw = rd_off;
            n = rd_len;
        }
        dw_n_txin = dw_n_txin + 1;
        dw_n_txnew = dw_n_txnew + node_dw_tx(raw, n);
        q = nx;
    }
    return 0;
}

// The message's rid (rd_val) and the start of its second element.
@total fn dw_rid_of(p: u64, e: u64) -> u64 {
    if rlp_list(p, e) != 0 {
        return U64_ALL;
    }
    let le = rd_end;
    if rlp_u64(rd_off, le) != 0 {
        return U64_ALL;
    }
    return rd_end;
}

// [rid, []] as message id to slot i.
fn dw_empty_reply(i: u64, id: u64) -> u64 {
    let q = dw_rid_of(dp_msg, dp_msg + dp_n);
    if q == U64_ALL {
        return 1;
    }
    let rid = rd_val;
    let b = dw_bld + 16;
    let k = rlp_put_u64(b, rid);
    store8(b + k, 0xc0);
    k = k + 1;
    let h = rlp_put_hdr_len(k);
    rlp_put_hdr(b - h, 0xc0, k);
    dw_send(i, id, b - h, k + h);
    return 0;
}

// NewPooledTransactionHashes [types, [sizes], [hashes]]: the hashes the pool
// lacks and nobody was asked for lately, requested from slot i.
fn dw_hashes_in(i: u64) -> u64 {
    let e = dp_msg + dp_n;
    if rlp_list(dp_msg, e) != 0 {
        return 1;
    }
    let le = rd_end;
    let q = rd_off;
    if rlp_str(q, le) != 0 {
        return 1;
    }
    q = rd_end;
    if rlp_list(q, le) != 0 {
        return 1;
    }
    q = rd_end;
    if rlp_list(q, le) != 0 {
        return 1;
    }
    let hq = rd_off;
    let he = rd_end;
    dw_wn = 0;
    while hq < he fuel 1048576 {
        if rlp_fixed(hq, he, 32) != 0 {
            return 1;
        }
        let h = rd_off;
        hq = rd_end;
        dw_n_ain = dw_n_ain + 1;
        if dw_wn < DW_WANT && node_dw_have(h) == 0 && dw_fresh(h) == 1 {
            rx_cp(dw_want + 32 * dw_wn, h, 32);
            dw_wn = dw_wn + 1;
        }
    }
    // GetPooledTransactions [rid, [hashes]], DW_REQ hashes each
    let s = 0;
    while s < dw_wn fuel DW_WANT {
        let m = dw_wn - s;
        if m > DW_REQ {
            m = DW_REQ;
        }
        let b = dw_bld + 16;
        dw_rid = dw_rid + 1;
        let k = rlp_put_u64(b, dw_rid);
        k = k + rlp_put_hdr(b + k, 0xc0, 33 * m);
        let j = 0;
        while j < m fuel DW_REQ {
            store8(b + k, 0xa0);
            rx_cp(b + k + 1, dw_want + 32 * (s + j), 32);
            k = k + 33;
            j = j + 1;
        }
        let h = rlp_put_hdr_len(k);
        rlp_put_hdr(b - h, 0xc0, k);
        if dw_send(i, 0x19, b - h, k + h) == 1 {
            dw_n_req = dw_n_req + m;
        }
        s = s + m;
    }
    return 0;
}

// 1 (and noted) when hash h was not requested in the last DW_RECENT_MS.
fn dw_fresh(h: u64) -> u64 {
    let x = (load8(h) << 8) | load8(h + 1);
    let tag = load64(h + 8);
    if load64(dw_rtag + 8 * x) == tag && dw_now < load64(dw_rtime + 8 * x) + DW_RECENT_MS {
        return 0;
    }
    store64(dw_rtag + 8 * x, tag);
    store64(dw_rtime + 8 * x, dw_now);
    return 1;
}

// GetPooledTransactions [rid, [hashes]] -> PooledTransactions [rid, [tx]]
// from the pool, up to DW_REPLY bytes.
fn dw_serve(i: u64) -> u64 {
    let e = dp_msg + dp_n;
    let q = dw_rid_of(dp_msg, e);
    if q == U64_ALL {
        return 1;
    }
    let rid = rd_val;
    if rlp_list(q, e) != 0 {
        return 1;
    }
    let hq = rd_off;
    let he = rd_end;
    let base = dw_bld + 64;
    let k = 0;
    while hq < he fuel 1048576 {
        if rlp_fixed(hq, he, 32) != 0 {
            return 1;
        }
        let h = rd_off;
        hq = rd_end;
        let n = node_dw_get(h);
        if n > 0 && k + n + 9 <= DW_REPLY {
            if load8(dw_gp) >= 0xc0 {
                rx_cp(base + k, dw_gp, n);
                k = k + n;
            } else {
                k = k + rlp_put_bytes(base + k, dw_gp, n);
            }
            dw_n_served = dw_n_served + 1;
        }
    }
    let h1 = rlp_put_hdr_len(k);
    let r = bufaddr(dw_rnd);
    let rl = rlp_put_u64(r, rid);
    let pl = rl + h1 + k;
    let h0 = rlp_put_hdr_len(pl);
    let st = base - h1 - rl - h0;
    rlp_put_hdr(st, 0xc0, pl);
    rx_cp(st + h0, r, rl);
    rlp_put_hdr(st + h0 + rl, 0xc0, k);
    dw_send(i, 0x1a, st, h0 + pl);
    return 0;
}

// --- blocks and finalizations (eth/68 headers and bodies, tempo/1) ---------

// GetBlockHeaders [rid, [origin, amount, skip, reverse]] from the blocks
// node_dw_block finds (the validator's finalized block store): origin a
// hash or a number; at most DW_HDRS headers or DW_REPLY bytes, stopping at
// the first height not held. A block's header is its raw RLP's first item.
const DW_HDRS = 1024;
var dw_n_hdrs: u64;        // headers served
var dw_n_bodies: u64;      // bodies served
var dw_n_fin: u64;         // finalization certificates sent (tempo/1)
fn dw_headers(i: u64) -> u64 {
    let e = dp_msg + dp_n;
    let q = dw_rid_of(dp_msg, e);
    if q == U64_ALL {
        return 1;
    }
    let rid = rd_val;
    if rlp_list(q, e) != 0 {
        return 1;
    }
    let le = rd_end;
    q = rd_off;
    if rlp_str(q, le) != 0 {
        return 1;
    }
    let ob = rd_off;
    let ol = rd_len;
    q = rd_end;
    if rlp_u64(q, le) != 0 {
        return 1;
    }
    let amount = rd_val;
    q = rd_end;
    if rlp_u64(q, le) != 0 {
        return 1;
    }
    let step = rd_val + 1;
    q = rd_end;
    if rlp_u64(q, le) != 0 {
        return 1;
    }
    let rev = rd_val;
    if amount > DW_HDRS {
        amount = DW_HDRS;
    }
    let num = 0;
    let n = 0;
    if ol == 32 {
        n = node_dw_block(ob, 0);
    } else {
        let k = 0;
        while k < ol fuel 8 {
            num = (num << 8) | load8(ob + k);
            k = k + 1;
        }
        n = node_dw_block(0, num);
    }
    let base = dw_bld + 64;
    let used = 0;
    let got = 0;
    while got < amount && n != 0 fuel 1024 {
        // the header: the block's first item
        if rlp_list(dw_gp, dw_gp + n) != 0 {
            break;
        }
        let hs = rd_off;
        if rlp_list(hs, dw_gp + n) != 0 {
            break;
        }
        let hl = rd_end - hs;
        if used + hl + 16 > DW_REPLY {
            break;
        }
        if got == 0 && ol == 32 {
            // the number of the block the hash named: [general gas limit,
            // shared gas limit, millis, [the Ethereum header: number 9th]]
            let le2 = rd_end;
            let p = rd_off;
            let k2 = 0;
            while k2 < 3 fuel 3 {
                rlp_hdr(p, le2);
                p = rd_end;
                k2 = k2 + 1;
            }
            if rlp_list(p, le2) != 0 {
                break;
            }
            let ie = rd_end;
            p = rd_off;
            k2 = 0;
            while k2 < 8 fuel 8 {
                rlp_hdr(p, ie);
                p = rd_end;
                k2 = k2 + 1;
            }
            if rlp_u64(p, ie) != 0 {
                break;
            }
            num = rd_val;
        }
        rx_cp(base + used, hs, hl);
        used = used + hl;
        got = got + 1;
        if rev == 1 {
            if num < step {
                break;
            }
            num = num - step;
        } else {
            num = num + step;
        }
        n = node_dw_block(0, num);
    }
    dw_n_hdrs = dw_n_hdrs + got;
    return dw_reply_list(i, 0x14, rid, base, used);
}

// [rid, [the items at base..base+k]] as message id to slot i (base has
// room before it for the list headers).
fn dw_reply_list(i: u64, id: u64, rid: u64, base: u64, k: u64) -> u64 {
    let h1 = rlp_put_hdr_len(k);
    let r = bufaddr(dw_rnd);
    let rl = rlp_put_u64(r, rid);
    let pl = rl + h1 + k;
    let h0 = rlp_put_hdr_len(pl);
    let st = base - h1 - rl - h0;
    rlp_put_hdr(st, 0xc0, pl);
    rx_cp(st + h0, r, rl);
    rlp_put_hdr(st + h0 + rl, 0xc0, k);
    dw_send(i, id, st, h0 + pl);
    return 0;
}

// GetBlockBodies [rid, [hash...]]: each held block's items after its
// header ([transactions, ommers, withdrawals]) as a list; stops at the
// first block not held or at DW_REPLY bytes.
fn dw_bodies(i: u64) -> u64 {
    let e = dp_msg + dp_n;
    let q = dw_rid_of(dp_msg, e);
    if q == U64_ALL {
        return 1;
    }
    let rid = rd_val;
    if rlp_list(q, e) != 0 {
        return 1;
    }
    let hq = rd_off;
    let he = rd_end;
    let base = dw_bld + 64;
    let used = 0;
    let got = 0;
    while hq < he && got < DW_HDRS fuel 1024 {
        if rlp_fixed(hq, he, 32) != 0 {
            return 1;
        }
        let h = rd_off;
        hq = rd_end;
        let n = node_dw_block(h, 0);
        if n == 0 || rlp_list(dw_gp, dw_gp + n) != 0 {
            break;
        }
        let be = rd_end;
        if rlp_hdr(rd_off, be) != 0 {
            break;
        }
        let bs = rd_end;
        let bl = be - bs;
        let bh = rlp_put_hdr_len(bl);
        if used + bh + bl + 16 > DW_REPLY {
            break;
        }
        rlp_put_hdr(base + used, 0xc0, bl);
        rx_cp(base + used + bh, bs, bl);
        used = used + bh + bl;
        got = got + 1;
    }
    dw_n_bodies = dw_n_bodies + got;
    return dw_reply_list(i, 0x16, rid, base, used);
}

// The newest finalization certificate (consensus_getFinalization's bytes)
// goes to every live peer that offered tempo/1 at once, and to each that
// turns live later, as tempo's nodes do.
var dw_fc: [u8; 1024];
var dw_fcn: u64;
fn dw_fin(cert: u64, n: u64) -> u64 {
    if dw_on == 0 || n == 0 || n > 1024 {
        return 0;
    }
    rx_cp(bufaddr(dw_fc), cert, n);
    dw_fcn = n;
    let i = 0;
    while i < DW_MAX fuel DW_MAX {
        if dw_st[i] == DW_LIVE && dw_tp[i] == 1 {
            dw_send(i, DP_NEW_FIN, bufaddr(dw_fc), n);
            dw_n_fin = dw_n_fin + 1;
        }
        i = i + 1;
    }
    return 0;
}

fn dw_fin_to(i: u64) -> u64 {
    if dw_fcn != 0 && dw_tp[i] == 1 {
        dw_send(i, DP_NEW_FIN, bufaddr(dw_fc), dw_fcn);
        dw_n_fin = dw_n_fin + 1;
    }
    return 0;
}

// One message (dp_id, dp_msg, dp_n) from slot i.
fn dw_msg(i: u64) -> u64 {
    let id = dp_id;
    if id == 1 {
        dw_disc_last = dp_reason(dp_msg, dp_n);
        dw_close(i);
        return 1;
    }
    if id == 2 {
        store8(bufaddr(dw_ping0), 0xc0);
        dw_send(i, 3, bufaddr(dw_ping0), 1);
        return 0;
    }
    if id == 3 {
        return 0;
    }
    if dw_st[i] == DW_HELLO {
        if id != 0 || dp_read_hello(dp_msg, dp_n) != 0 {
            dw_n_bad = dw_n_bad + 1;
            dw_drop(i, 2);
            return 1;
        }
        // Hello's key must be the one the handshake authenticated
        if dp_has68 == 0 || dw_eq(dp_rkey, dw_c[i] + RX_RPUB, 64) == 0 {
            dw_n_bad = dw_n_bad + 1;
            dw_drop(i, 3);
            return 1;
        }
        dw_tp[i] = dp_has_tempo;
        if dp_pver >= 5 {
            store64(dw_c[i] + RX_SNAPPY, 1);
        }
        dw_status(i);
        return 0;
    }
    if dw_st[i] == DW_STATUS {
        if id != 0x10 {
            return 0;
        }
        if dp_read_status(dp_msg, dp_n) != 0 || dp_snet != dw_net || dw_eq(dp_sgen, bufaddr(dw_gen), 32) == 0 {
            dw_n_bad = dw_n_bad + 1;
            dw_drop(i, 0x10);
            return 1;
        }
        if fi_validate(bufaddr(dw_gen), dw_gtime, dw_headn, dw_now / 1000, dp_fhash, dp_fnext) != FI_OK {
            dw_n_bad = dw_n_bad + 1;
            dw_drop(i, 0x10);
            return 1;
        }
        // a second connection to a key already live (both sides dialed)
        let j = 0;
        while j < DW_MAX fuel DW_MAX {
            if j != i && dw_st[j] == DW_LIVE && dw_eq(bufaddr(dw_keys) + 64 * j, bufaddr(dw_keys) + 64 * i, 64) == 1 {
                dw_n_dup = dw_n_dup + 1;
                dw_drop(i, 5);
                return 1;
            }
            j = j + 1;
        }
        dw_st[i] = DW_LIVE;
        dw_n_live = dw_n_live + 1;
        dw_n_lived = dw_n_lived + 1;
        // the queued announcements go to every live peer first, so the
        // queue carries only the pool's for this one
        dw_flush_ann();
        node_dw_live(i);
        dw_fin_to(i);
        return 0;
    }
    if dw_st[i] != DW_LIVE {
        return 0;
    }
    if id == 0x12 {
        dw_txs(dp_msg, dp_msg + dp_n);
    } else if id == 0x18 {
        dw_hashes_in(i);
    } else if id == 0x19 {
        dw_serve(i);
    } else if id == 0x1a {
        let q = dw_rid_of(dp_msg, dp_msg + dp_n);
        if q != U64_ALL {
            dw_txs(q, dp_msg + dp_n);
        }
    } else if id == 0x13 {
        dw_headers(i);
    } else if id == 0x15 {
        dw_bodies(i);
    } else if id == 0x1f {
        dw_empty_reply(i, 0x20);
    }
    return 0;
}

// Read what slot i's socket holds and handle every complete handshake
// packet and frame.
fn dw_input(i: u64) -> u64 {
    let ib = dw_ib[i];
    let k = 0;
    while dw_in[i] < DW_IN && k < 64 fuel 64 {
        let r = dw_rd(dw_fd[i], ib + dw_in[i], DW_IN - dw_in[i]);
        if r == U64_ALL {
            dw_close(i);
            return 1;
        }
        if r == 0 {
            break;
        }
        dw_in[i] = dw_in[i] + r;
        k = k + 1;
    }
    let c = dw_c[i];
    let pos = 0;
    while dw_st[i] != DW_FREE fuel 1048576 {
        let have = dw_in[i] - pos;
        let st = dw_st[i];
        if st == DW_ACKW || st == DW_AUTHW {
            if have < 2 {
                break;
            }
            let sz = (load8(ib + pos) << 8) | load8(ib + pos + 1);
            if sz + 2 > RX_PKT {
                dw_n_bad = dw_n_bad + 1;
                dw_close(i);
                return 1;
            }
            if have < sz + 2 {
                break;
            }
            if st == DW_ACKW {
                if rx_read_ack(c, ib + pos, sz + 2) != 0 {
                    dw_n_bad = dw_n_bad + 1;
                    dw_close(i);
                    return 1;
                }
            } else {
                if rx_read_auth(c, ib + pos, sz + 2) != 0 {
                    dw_n_bad = dw_n_bad + 1;
                    dw_close(i);
                    return 1;
                }
                rx_cp(bufaddr(dw_keys) + 64 * i, c + RX_RPUB, 64);
                dw_hask[i] = 1;
                let an = rx_ack(c, dw_ecies_rnd(), 100);
                if an == 0 || dw_queue(i, c + RX_ACK, an) == 0 {
                    dw_n_bad = dw_n_bad + 1;
                    dw_close(i);
                    return 1;
                }
            }
            pos = pos + sz + 2;
            dw_hello(i);
            dw_t0[i] = dw_now;
        } else {
            if dw_fsz[i] == U64_ALL {
                if have < 32 {
                    break;
                }
                let f = rx_open_hdr(c, ib + pos);
                if f == U64_ALL || f > DP_CAP {
                    dw_n_bad = dw_n_bad + 1;
                    dw_close(i);
                    return 1;
                }
                dw_fsz[i] = f;
            }
            let fs = dw_fsz[i];
            let need = 32 + rx_body_len(fs);
            if have < need {
                break;
            }
            if rx_open_body(c, ib + pos + 32, fs) != 0 || dp_take(c, ib + pos + 32, fs) != 0 {
                dw_n_bad = dw_n_bad + 1;
                dw_close(i);
                return 1;
            }
            pos = pos + need;
            dw_fsz[i] = U64_ALL;
            dw_last[i] = dw_now;
            if dw_msg(i) == 1 {
                return 1;
            }
        }
    }
    if dw_st[i] == DW_FREE {
        return 1;
    }
    if pos > 0 {
        dw_mv(ib, ib + pos, dw_in[i] - pos);
        dw_in[i] = dw_in[i] - pos;
    }
    return 0;
}

// --- the announcements ------------------------------------------------------

fn dw_announce(raw: u64, n: u64, h32: u64) -> u64 {
    if dw_on == 0 || dw_n_live == 0 || n == 0 {
        return 0;
    }
    if dw_an >= DW_ANN {
        dw_n_adrop = dw_n_adrop + 1;
        return 0;
    }
    return dw_ann_q(raw, n, h32);
}

fn dw_ann_q(raw: u64, n: u64, h32: u64) -> u64 {
    if dw_an >= DW_ANN {
        dw_n_adrop = dw_n_adrop + 1;
        return 0;
    }
    rx_cp(dw_ah + 32 * dw_an, h32, 32);
    let t = load8(raw);
    if t >= 0x80 {
        t = 0;
    }
    dw_aty[dw_an] = t;
    dw_asz[dw_an] = n;
    dw_an = dw_an + 1;
    return 1;
}

// node_dw_live's pool announcement: transaction raw (n bytes, hash h32)
// for the peer dw_ann_to names; a full queue goes to it at once.
var dw_apeer: u64;
fn dw_ann_add(i: u64, raw: u64, n: u64, h32: u64) -> u64 {
    if n == 0 || dw_st[i] != DW_LIVE {
        return 0;
    }
    dw_ann_q(raw, n, h32);
    if dw_an == DW_ANN {
        dw_ann_to(i);
    }
    return 1;
}

// The queue to peer i alone.
fn dw_ann_to(i: u64) -> u64 {
    let m = dw_an;
    dw_apeer = i + 1;
    dw_flush_ann();
    dw_apeer = 0;
    dw_n_apool = dw_n_apool + m;
    return 0;
}

// NewPooledTransactionHashes [types, [sizes], [hashes]] of the queue to
// every live peer (to peer dw_apeer - 1 alone when set).
fn dw_flush_ann() -> u64 {
    if dw_an == 0 {
        return 0;
    }
    let m = dw_an;
    dw_an = 0;
    let b = dw_bld + 16;
    let k = rlp_put_bytes(b, bufaddr(dw_aty), m);
    // sizes into a scratch area after the hashes' room
    let sz = dw_bld + 16 + 8 + DW_ANN + 9 * DW_ANN + 33 * DW_ANN + 64;
    let sk = 0;
    let j = 0;
    while j < m fuel DW_ANN {
        sk = sk + rlp_put_u64(sz + sk, dw_asz[j]);
        j = j + 1;
    }
    k = k + rlp_put_hdr(b + k, 0xc0, sk);
    rx_cp(b + k, sz, sk);
    k = k + sk;
    k = k + rlp_put_hdr(b + k, 0xc0, 33 * m);
    j = 0;
    while j < m fuel DW_ANN {
        store8(b + k, 0xa0);
        rx_cp(b + k + 1, dw_ah + 32 * j, 32);
        k = k + 33;
        j = j + 1;
    }
    let h = rlp_put_hdr_len(k);
    rlp_put_hdr(b - h, 0xc0, k);
    let i = 0;
    while i < DW_MAX fuel DW_MAX {
        if dw_st[i] == DW_LIVE && (dw_apeer == 0 || dw_apeer == i + 1) {
            if dw_send(i, 0x18, b - h, k + h) == 1 {
                dw_n_aout = dw_n_aout + m;
            }
        }
        i = i + 1;
    }
    return 0;
}

// --- start and poll ---------------------------------------------------------

var dw_m_key: [u8; 48] = "devp2p: key unreadable or invalid ";
var dw_m_new: [u8; 32] = "devp2p: created node key ";
var dw_m_enode: [u8; 24] = "devp2p: enode://";
var dw_m_lfail: [u8; 40] = "devp2p: cannot listen on port ";

fn dw_puts(s: u64) -> u64 {
    let i = 0;
    while load8(s + i) != 0 fuel 4096 {
        put(load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn dw_start(gen: u64, chain: u64) -> u64 {
    if dw_cfg == 0 {
        return 0;
    }
    rx_cp(bufaddr(dw_gen), gen, 32);
    rx_cp(bufaddr(dw_head), gen, 32);
    if dw_net == 0 {
        dw_net = chain;
    }
    dw_lfd = U64_ALL;
    dw_ah = arena_alloc(32 * DW_ANN);
    dw_want = arena_alloc(32 * DW_WANT);
    dw_rtag = arena_alloc(8 * DW_RT);
    dw_rtime = arena_alloc(8 * DW_RT);
    dw_bld = arena_alloc(DW_BLD + 32 * DW_ANN + 16 * DW_ANN);
    dp_bufs();
    let kr = 2;
    if dw_haskey == 1 {
        kr = dw_key();
    } else {
        // no key file: a fresh key for this run
        let ok = 0;
        let t = 0;
        while ok == 0 && t < 64 fuel 64 {
            sk_random(bufaddr(dw_priv), 32);
            ok = ei_pub(bufaddr(dw_priv), bufaddr(dw_pub));
            t = t + 1;
        }
        if ok == 1 {
            kr = 0;
        }
    }
    if kr == 2 {
        dw_puts(bufaddr(dw_m_key));
        dw_puts(bufaddr(dw_kpath));
        put(10);
        flush();
        return 1;
    }
    if kr == 1 {
        dw_puts(bufaddr(dw_m_new));
        dw_puts(bufaddr(dw_kpath));
        put(10);
    }
    if dw_lport != 0 && dw_listen(dw_lport) != 0 {
        dw_puts(bufaddr(dw_m_lfail));
        put_num(dw_lport);
        put(10);
        flush();
        return 1;
    }
    dw_puts(bufaddr(dw_m_enode));
    let hb = bufaddr(dw_kb);
    dw_tohex(bufaddr(dw_pub), 64, hb);
    let i = 0;
    while i < 128 fuel 128 {
        put(load8(hb + i));
        i = i + 1;
    }
    put('@');
    put(':');
    put_num(dw_lport);
    put(' ');
    put('p');
    put('e');
    put('e');
    put('r');
    put('s');
    put(' ');
    put_num(dw_nt);
    put(10);
    flush();
    dw_on = 1;
    return 0;
}

fn dw_set_head(h: u64, num: u64) -> u64 {
    if dw_on == 1 {
        rx_cp(bufaddr(dw_head), h, 32);
        dw_headn = num;
    }
    return 0;
}

fn dw_pfd_put(k: u64, fd: u64, ev: u64) -> u64 {
    let a = 8 * k;
    dw_pfd[a] = fd & 255;
    dw_pfd[a + 1] = (fd >> 8) & 255;
    dw_pfd[a + 2] = (fd >> 16) & 255;
    dw_pfd[a + 3] = (fd >> 24) & 255;
    dw_pfd[a + 4] = ev;
    dw_pfd[a + 5] = 0;
    dw_pfd[a + 6] = 0;
    dw_pfd[a + 7] = 0;
    return 0;
}

fn dw_poll(now: u64) -> u64 {
    if dw_on == 0 {
        return 0;
    }
    dw_now = now;
    // dial the targets no connection carries
    let t = 0;
    while t < dw_nt fuel DW_TGT {
        let tk = bufaddr(dw_tkey) + 64 * t;
        if now >= dw_tnext[t] && dw_eq(tk, bufaddr(dw_pub), 64) == 0 && dw_has_conn(tk) == 0 {
            dw_tnext[t] = now + DW_DIAL_MS;
            dw_dial(t);
        }
        t = t + 1;
    }
    let k = 0;
    if dw_lfd != U64_ALL {
        dw_pfd_put(0, dw_lfd, 1);
        dw_pmap[0] = U64_ALL;
        k = 1;
    }
    let i = 0;
    while i < DW_MAX fuel DW_MAX {
        if dw_st[i] != DW_FREE {
            let ev = 1;
            if dw_st[i] == DW_CONN || dw_ot[i] > dw_oh[i] {
                ev = 5;
            }
            dw_pfd_put(k, dw_fd[i], ev);
            dw_pmap[k] = i;
            k = k + 1;
        }
        i = i + 1;
    }
    if k == 0 {
        return 0;
    }
    let r = syscall6(7, bufaddr(dw_pfd), k, 0, 0, 0, 0);
    if sk_bad(r) || r == 0 {
        r = 0;
    }
    let j = 0;
    while j < k && r > 0 fuel 20 {
        let rev = dw_pfd[8 * j + 6] | (dw_pfd[8 * j + 7] << 8);
        if rev != 0 {
            let s = dw_pmap[j];
            if s == U64_ALL {
                dw_accept();
            } else if dw_st[s] == DW_CONN {
                if (rev & 28) != 0 {
                    dw_connected(s);
                }
            } else {
                if (rev & 25) != 0 {
                    dw_input(s);
                }
            }
        }
        j = j + 1;
    }
    dw_flush_ann();
    // timers, then what the buffers hold
    i = 0;
    while i < DW_MAX fuel DW_MAX {
        let st = dw_st[i];
        if st != DW_FREE {
            if st != DW_LIVE && now > dw_t0[i] + DW_HS_MS {
                if st == DW_CONN {
                    dw_n_dfail = dw_n_dfail + 1;
                } else {
                    dw_n_bad = dw_n_bad + 1;
                }
                dw_drop(i, 0x0b);
            } else if st == DW_LIVE && now > dw_last[i] + DW_IDLE_MS {
                dw_drop(i, 0x0b);
            } else {
                if st == DW_LIVE && now >= dw_ping[i] + DW_PING_MS {
                    store8(bufaddr(dw_ping0), 0xc0);
                    dw_send(i, 2, bufaddr(dw_ping0), 1);
                    dw_ping[i] = now;
                }
                if dw_ot[i] > dw_oh[i] && dw_st[i] != DW_CONN {
                    if dw_flush(i) == 0 && dw_ot[i] > dw_oh[i] && now > dw_moved[i] + DW_STUCK_MS {
                        dw_drop(i, 255);
                    }
                }
            }
        }
        i = i + 1;
    }
    return 0;
}
@legacy;
