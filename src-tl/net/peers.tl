// A commonware-p2p authenticated::lookup peer set over net/conn.tl: one
// listening socket on our registered address, one connection per committee
// member (the members dial us), polled together. Build after net/conn.tl,
// net/p2p.tl and net/args.tl. Names np_.
//
//   np_init(sk, ns, nsn, keys, n, me)  our ed25519 secret, the stream
//                            namespace, the committee's ed25519 keys (n x 32
//                            bytes, participant order) and our index
//   np_listen(port)          1 listening, 0 not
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
//                            muxed channels); 1 sent
//   np_bcast(ch, epoch, msg, n)     to every connected member; the count

const NP_MAX = 16;
const NP_PING = 5000;
const NP_CAP = 16777216;

var np_fd: [u64; NP_MAX];
var np_c: [u64; NP_MAX];
var np_keys: u64;
var np_n: u64;
var np_me: u64;
var np_sk: u64;
var np_ns: u64;
var np_nsn: u64;
var np_lfd: u64;
var np_pfd: [u8; 160];
var np_pidx: [u64; 20];
var np_buf: u64;
// The listener's handshake state, reused by every accept (the arena is
// never freed: a per-connection allocation lets anyone who connects grow
// memory without bound).
var np_hs: u64;
var np_out: u64;
var np_lping: u64;
var np_rr: u64;

var np_from: u64;
var np_ch: u64;
var np_epoch: u64;
var np_msg: u64;
var np_len: u64;

var np_accepts: u64;
var np_rejects: u64;
var np_drops: u64;
var np_pings: u64;
var np_msgs: u64;
var np_bad: u64;
var np_sent: u64;

fn np_init(sk: u64, ns: u64, nsn: u64, keys: u64, n: u64, me: u64) -> u64 {
    np_sk = sk;
    np_ns = ns;
    np_nsn = nsn;
    np_keys = keys;
    np_n = n;
    np_me = me;
    np_lfd = U64_ALL;
    let i = 0;
    while i < NP_MAX fuel NP_MAX {
        np_fd[i] = U64_ALL;
        np_c[i] = arena_alloc(NS_BYTES);
        i = i + 1;
    }
    np_hs = arena_alloc(NS_BYTES);
    np_buf = arena_alloc(NP_CAP + 64);
    np_out = arena_alloc(NP_CAP + 64);
    return 0;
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
    return 0;
}

// Accept one connection and run the listener side of the handshake.
fn np_accept() -> u64 {
    let fd = sk_accept(np_lfd);
    if fd == U64_ALL {
        return 0;
    }
    let c = np_hs;
    let r = nc_listen(c, fd, 0, 0, np_sk, np_ns, np_nsn, 0);
    let i = U64_ALL;
    if r == 0 {
        i = np_index(c + NS_PEER);
    }
    if i == U64_ALL || i == np_me {
        sys_close(fd);
        np_rejects = np_rejects + 1;
        return 0;
    }
    np_drop(i);
    ns_copy(np_c[i], c, NS_BYTES);
    np_fd[i] = fd;
    np_accepts = np_accepts + 1;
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
            if nc_send(np_c[i], np_fd[i], np_out, pp_ping(np_out)) != 0 {
                np_drop(i);
            }
        }
        i = i + 1;
    }
    return 0;
}

fn np_put_pfd(k: u64, fd: u64) -> u64 {
    let a = 8 * k;
    np_pfd[a] = fd & 255;
    np_pfd[a + 1] = (fd >> 8) & 255;
    np_pfd[a + 2] = (fd >> 16) & 255;
    np_pfd[a + 3] = (fd >> 24) & 255;
    np_pfd[a + 4] = 1;
    np_pfd[a + 5] = 0;
    np_pfd[a + 6] = 0;
    np_pfd[a + 7] = 0;
    return 0;
}

// One record from member i: 1 a data message (np_*), 0 nothing usable.
fn np_read(i: u64) -> u64 {
    let n = nc_recv(np_c[i], np_fd[i], np_buf, NP_CAP, 0);
    if n == NC_TIMEOUT {
        return 0;
    }
    if n == NS_FAIL {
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
    np_ping_all(sk_now_ms());
    let k = 0;
    if np_lfd != U64_ALL {
        np_put_pfd(0, np_lfd);
        np_pidx[0] = U64_ALL;
        k = 1;
    }
    let j = 0;
    while j < np_n fuel NP_MAX {
        let i = (np_rr + j) % np_n;
        if np_fd[i] != U64_ALL {
            np_put_pfd(k, np_fd[i]);
            np_pidx[k] = i;
            k = k + 1;
        }
        j = j + 1;
    }
    np_rr = (np_rr + 1) % np_n;
    if k == 0 {
        sk_sleep_ms(ms);
        return 0;
    }
    let r = syscall6(SK_POLL, bufaddr(np_pfd), k, ms, 0, 0, 0);
    if sk_bad(r) || r == 0 {
        return 0;
    }
    let q = 0;
    while q < k fuel 20 {
        let rev = np_pfd[8 * q + 6];
        if rev != 0 {
            if np_pidx[q] == U64_ALL {
                np_accept();
            } else {
                let i = np_pidx[q];
                if np_fd[i] != U64_ALL && np_read(i) == 1 {
                    return 1;
                }
            }
        }
        q = q + 1;
    }
    return 0;
}

fn np_send_framed(i: u64, m: u64, mn: u64) -> u64 {
    if np_fd[i] == U64_ALL {
        return 0;
    }
    if nc_send(np_c[i], np_fd[i], m, mn) != 0 {
        np_drop(i);
        return 0;
    }
    np_sent = np_sent + 1;
    return 1;
}

var np_tx: u64;

fn np_txbuf() -> u64 {
    if np_tx == 0 {
        np_tx = arena_alloc(NP_CAP + 64);
    }
    return np_tx;
}

// The lookup Data message for (ch, epoch, msg) into np_txbuf(); its length.
fn np_build(ch: u64, epoch: u64, msg: u64, n: u64) -> u64 {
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
    return np_send_framed(i, np_txbuf(), mn);
}

fn np_bcast(ch: u64, epoch: u64, msg: u64, n: u64) -> u64 {
    let mn = np_build(ch, epoch, msg, n);
    let c = 0;
    let i = 0;
    while i < np_n fuel NP_MAX {
        if i != np_me {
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
