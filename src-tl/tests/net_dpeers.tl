// net_dpeers: net/dpeers.tl, the validator's devp2p peers, over loopback
// TCP in one process (the remote side is written here step by step with
// net/rlpx.tl and net/devp2p.tl's blocking calls, pumping dw_poll while it
// waits, so a dw_poll that blocked on a peer would hang the test):
//   key       the node key is created (mode 0600) when missing and read
//             back the same on the next start; a bad key file is refused
//   inbound   auth / ack / Hello / Status with the listener; Transactions
//             and PooledTransactions reach node_dw_tx byte for byte;
//             NewPooledTransactionHashes are requested except what the
//             pool has, and not again within 10 s; GetPooledTransactions
//             is answered from the pool (unknown hashes left out);
//             announcements go out as NewPooledTransactionHashes; Ping,
//             GetBlockHeaders answered
//   refused   a Status with another genesis is disconnected; a silent
//             connection does not hold up a poll and is dropped after the
//             handshake deadline
//   outbound  a "peer" target is dialed, the handshake runs as recipient
//             here, and the target is not dialed again while connected

var tc_pass: u64;
var tc_fail: u64;
var tc_kpath: [u8; 64] = "/tmp/tl_net_dpeers_key_";
var tc_cfg: [u8; 512];
var tc_gen: [u8; 32];
var tc_priv: [u8; 32];
var tc_eph: [u8; 64];
var tc_rnd: [u8; 512];
var tc_b: u64;
var tc_txa: [u8; 64];     // a typed transaction (0x02 then 40 bytes)
var tc_txb: [u8; 64];     // a legacy one (an RLP list)
var tc_ha: [u8; 32];
var tc_hb: [u8; 32];
var tc_hc: [u8; 32];      // the hash the pool "has"
var tc_got: [u8; 256];
var tc_gotn: u64;
var tc_ntx: u64;
var tc_port: u64;

fn tc_check(ok: u64, id: u64) -> u64 {
    if ok != 0 {
        tc_pass = tc_pass + 1;
        return 0;
    }
    tc_fail = tc_fail + 1;
    put('F');
    put(' ');
    put_num(id);
    put(10);
    flush();
    return 0;
}

// --- the pool hooks -----------------------------------------------------------

fn node_dw_have(h: u64) -> u64 {
    return dw_eq(h, bufaddr(tc_hc), 32);
}

fn node_dw_get(h: u64) -> u64 {
    if dw_eq(h, bufaddr(tc_ha), 32) == 1 {
        dw_gp = bufaddr(tc_txa);
        return 41;
    }
    if dw_eq(h, bufaddr(tc_hb), 32) == 1 {
        dw_gp = bufaddr(tc_txb);
        return 4;
    }
    return 0;
}

fn node_dw_block(h: u64, num: u64) -> u64 {
    return 0;
}

var tc_nlive: u64;
fn node_dw_live(i: u64) -> u64 {
    tc_nlive = tc_nlive + 1;
    dw_ann_add(i, bufaddr(tc_txa), 41, bufaddr(tc_ha));
    return dw_ann_to(i);
}

fn node_dw_tx(raw: u64, n: u64) -> u64 {
    tc_ntx = tc_ntx + 1;
    if n <= 256 {
        rx_cp(bufaddr(tc_got), raw, n);
        tc_gotn = n;
    }
    return 1;
}

// --- helpers ------------------------------------------------------------------

fn tc_line(s: u64) -> u64 {
    let n = 0;
    while load8(s + n) != 0 fuel 512 {
        n = n + 1;
    }
    return dw_config(s, n);
}

// tc_cfg = word, then the decimal v (when v != U64_ALL)
fn tc_cfg_num(w0: u64, w1: u64, w2: u64, w3: u64, v: u64) -> u64 {
    let b = bufaddr(tc_cfg);
    store8(b, w0);
    store8(b + 1, w1);
    store8(b + 2, w2);
    store8(b + 3, w3);
    store8(b + 4, ' ');
    let k = 5;
    let p = 1;
    while v / p >= 10 fuel 19 {
        p = p * 10;
    }
    while p > 0 fuel 20 {
        store8(b + k, '0' + v / p % 10);
        k = k + 1;
        p = p / 10;
    }
    store8(b + k, 0);
    return tc_line(b);
}

// Pump dw_poll until fd is readable: 1, or 0 after ~3 s.
fn tc_pump(fd: u64) -> u64 {
    let i = 0;
    while i < 3000 fuel 3000 {
        dw_poll(sk_now_ms());
        if sk_wait(fd, 1) == 1 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// The next message on the client connection c (pumping the server):
// dp_id, else U64_ALL. Pings from the server are skipped.
fn tc_recv(c: u64, fd: u64) -> u64 {
    let k = 0;
    while k < 8 fuel 8 {
        if tc_pump(fd) == 0 {
            return U64_ALL;
        }
        if dp_recv(c, fd, 2000) != 0 {
            return U64_ALL;
        }
        if dp_id != 2 {
            return dp_id;
        }
        k = k + 1;
    }
    return U64_ALL;
}

fn tc_key(dst: u64, seed: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(dst + i, (seed * 37 + i * 11 + 5) & 255);
        i = i + 1;
    }
    store8(dst, 1);
    return 0;
}

// A client connection to the listener through auth, ack, both Hellos and
// both Statuses (genesis g): the RLPx state, fd in tc_fd; 0 on failure.
var tc_fd: u64;
fn tc_dial(seed: u64, g: u64) -> u64 {
    let fd = sk_connect(0x7f000001, tc_port);
    if fd == U64_ALL {
        return 0;
    }
    tc_fd = fd;
    tc_key(bufaddr(tc_priv), seed);
    let c = rx_new(bufaddr(tc_priv), bufaddr(dw_pub));
    tc_key(bufaddr(tc_eph), seed + 100);
    tc_key(bufaddr(tc_eph) + 32, seed + 200);
    rx_set_eph(c, bufaddr(tc_eph), bufaddr(tc_eph) + 32);
    tc_key(bufaddr(tc_rnd), seed + 300);
    let n = rx_auth(c, bufaddr(tc_rnd), 120);
    if n == 0 || sk_write_all(fd, c + RX_AUTH, n) != 0 {
        return 0;
    }
    if tc_pump(fd) == 0 {
        return 0;
    }
    let b = tc_b;
    if sk_read_exact(fd, b, 2, 2000) != 0 {
        return 0;
    }
    let sz = (load8(b) << 8) | load8(b + 1);
    if sk_read_exact(fd, b + 2, sz, 2000) != 0 || rx_read_ack(c, b, sz + 2) != 0 {
        return 0;
    }
    n = dp_hello(b, c + RX_PUB);
    dp_send(c, fd, 0, b, n);
    if tc_recv(c, fd) != 0 || dp_read_hello(dp_msg, dp_n) != 0 || dw_eq(dp_rkey, bufaddr(dw_pub), 64) == 0 {
        return 0;
    }
    store64(c + RX_SNAPPY, 1);
    let fh = fi_compute(g, 0, 0, sk_now_ms() / 1000);
    n = dp_status(b, 4217, bufaddr(dw_head), g, fh, fi_next);
    dp_send(c, fd, 0x10, b, n);
    return c;
}

// [rid, [hash...]] or [types, [sizes], [hashes]] helpers: a list of the
// 32-byte hashes at hs (m of them) at out; its length.
fn tc_hashes(out: u64, hs: u64, m: u64) -> u64 {
    let h = rlp_put_hdr_s(out, 9, 0, 0xc0, 33 * m);
    let j = 0;
    while j < m fuel 16 {
        store8(out + h + 33 * j, 0xa0);
        rx_cp(out + h + 33 * j + 1, hs + 32 * j, 32);
        j = j + 1;
    }
    return h + 33 * m;
}

// Wrap b[s..s+k] (already written at b + s) in a list header ending at s.
fn tc_wrap(b: u64, s: u64, k: u64) -> u64 {
    let h = rlp_put_hdr_len(k);
    rlp_put_hdr_s(b + s - h, 9, 0, 0xc0, k);
    return h;
}

// --- the tests ----------------------------------------------------------------

fn tc_keys() -> u64 {
    // a fresh path: /tmp/tl_net_dpeers_key_<pid>
    let pid = syscall6(39, 0, 0, 0, 0, 0, 0);
    let p = bufaddr(tc_kpath);
    let k = 23;
    let v = pid;
    let d = 1;
    while v / d >= 10 fuel 19 {
        d = d * 10;
    }
    while d > 0 fuel 20 {
        store8(p + k, '0' + v / d % 10);
        k = k + 1;
        d = d / 10;
    }
    store8(p + k, 0);
    syscall6(87, p, 0, 0, 0, 0, 0);
    rx_cp(bufaddr(dw_kpath), p, k + 1);
    tc_check(dw_key() == 1, 1);
    let pub1 = arena_alloc(64);
    rx_cp(pub1, bufaddr(dw_pub), 64);
    let st = arena_alloc(256);
    // stat: mode at offset 24 (x86-64 struct stat)
    syscall6(4, p, st, 0, 0, 0, 0);
    tc_check((load64(st + 24) & 511) == 384, 2);
    store8(bufaddr(dw_pub), 0);
    tc_check(dw_key() == 0 && dw_eq(pub1, bufaddr(dw_pub), 64) == 1, 3);
    // a key file that is not a key
    let bad = arena_alloc(64);
    let i = 0;
    while i < 64 fuel 64 {
        store8(bad + i, 'z');
        i = i + 1;
    }
    sys_write_file(p, bad, 64);
    tc_check(dw_key() == 2, 4);
    syscall6(87, p, 0, 0, 0, 0, 0);
    // the zero scalar is refused too
    i = 0;
    while i < 64 fuel 64 {
        store8(bad + i, '0');
        i = i + 1;
    }
    sys_write_file(p, bad, 64);
    tc_check(dw_key() == 2, 5);
    syscall6(87, p, 0, 0, 0, 0, 0);
    // the run's key: created again at the same path
    tc_check(dw_key() == 1, 6);
    return 0;
}

fn tc_inbound() -> u64 {
    let b = tc_b;
    let c = tc_dial(1, bufaddr(tc_gen));
    tc_check(c != 0, 10);
    if c == 0 {
        return 0;
    }
    let fd = tc_fd;
    // the server's Status, then it counts us live
    tc_check(tc_recv(c, fd) == 0x10 && dp_read_status(dp_msg, dp_n) == 0 && dw_eq(dp_sgen, bufaddr(tc_gen), 32) == 1 && dp_snet == 4217, 11);
    dw_poll(sk_now_ms());
    tc_check(dw_n_live == 1, 12);
    // turned live: the pool (node_dw_live: tx a) announced to it alone
    tc_check(tc_nlive == 1 && tc_recv(c, fd) == 0x18 && dp_n > 32 && dw_eq(dp_msg + dp_n - 32, bufaddr(tc_ha), 32) == 1 && dw_n_apool == 1, 19);
    // Transactions [typed, legacy]
    let s = 16;
    let k = rlp_put_bytes_s(b + s, 41 + 9, 0, bufaddr(tc_txa), 41);
    rx_cp(b + s + k, bufaddr(tc_txb), 4);
    k = k + 4;
    let h = tc_wrap(b, s, k);
    dp_send(c, fd, 0x12, b + s - h, k + h);
    let t = 0;
    while tc_ntx < 2 && t < 500 fuel 500 {
        dw_poll(sk_now_ms());
        sk_sleep_ms(1);
        t = t + 1;
    }
    tc_check(tc_ntx == 2 && tc_gotn == 4 && dw_eq(bufaddr(tc_got), bufaddr(tc_txb), 4) == 1, 13);
    // NewPooledTransactionHashes [types, [sizes], [a, b, c]]: a and b
    // requested (c is in the pool)
    let hs = arena_alloc(96);
    rx_cp(hs, bufaddr(tc_ha), 32);
    rx_cp(hs + 32, bufaddr(tc_hb), 32);
    rx_cp(hs + 64, bufaddr(tc_hc), 32);
    s = 64;
    store8(b + s, 0x83);
    store8(b + s + 1, 2);
    store8(b + s + 2, 0);
    store8(b + s + 3, 2);
    store8(b + s + 4, 0xc3);
    store8(b + s + 5, 41);
    store8(b + s + 6, 4);
    store8(b + s + 7, 9);
    k = 8 + tc_hashes(b + s + 8, hs, 3);
    h = tc_wrap(b, s, k);
    dp_send(c, fd, 0x18, b + s - h, k + h);
    let id = tc_recv(c, fd);
    tc_check(id == 0x19, 14);
    let rid = 0;
    if id == 0x19 {
        let q = dw_rid_of(dp_msg, dp_msg + dp_n);
        rid = rd_val;
        let ok = q != U64_ALL && rlp_list(q, dp_msg + dp_n) == 0 && rd_len == 66;
        tc_check(ok && dw_eq(rd_off + 1, bufaddr(tc_ha), 32) == 1 && dw_eq(rd_off + 34, bufaddr(tc_hb), 32) == 1, 15);
    }
    // PooledTransactions [rid, [a]]
    let n0 = tc_ntx;
    s = 64;
    k = rlp_put_u64_s(b + s, 9, 0, rid);
    // [a]: one 42-byte item, a one-byte list header
    let k2 = rlp_put_bytes_s(b + s + k + 1, 41 + 9, 0, bufaddr(tc_txa), 41);
    rlp_put_hdr_s(b + s + k, 9, 0, 0xc0, k2);
    k = k + 1 + k2;
    h = tc_wrap(b, s, k);
    dp_send(c, fd, 0x1a, b + s - h, k + h);
    t = 0;
    while tc_ntx == n0 && t < 500 fuel 500 {
        dw_poll(sk_now_ms());
        sk_sleep_ms(1);
        t = t + 1;
    }
    tc_check(tc_ntx == n0 + 1 && tc_gotn == 41 && dw_eq(bufaddr(tc_got), bufaddr(tc_txa), 41) == 1, 16);
    // the same announcement again: nothing requested (asked within 10 s);
    // a Ping in between is answered with a Pong
    s = 64;
    store8(b + s, 0x83);
    store8(b + s + 1, 2);
    store8(b + s + 2, 0);
    store8(b + s + 3, 2);
    store8(b + s + 4, 0xc3);
    store8(b + s + 5, 41);
    store8(b + s + 6, 4);
    store8(b + s + 7, 9);
    k = 8 + tc_hashes(b + s + 8, hs, 3);
    h = tc_wrap(b, s, k);
    let req0 = dw_n_req;
    dp_send(c, fd, 0x18, b + s - h, k + h);
    store8(b, 0xc0);
    dp_send(c, fd, 2, b, 1);
    tc_check(tc_recv(c, fd) == 3 && dw_n_req == req0, 17);
    // GetPooledTransactions [7, [b, unknown]] -> PooledTransactions [7, [b]]
    rx_cp(hs + 32, bufaddr(tc_priv), 32);
    rx_cp(hs, bufaddr(tc_hb), 32);
    s = 64;
    k = rlp_put_u64_s(b + s, 9, 0, 7);
    k = k + tc_hashes(b + s + k, hs, 2);
    h = tc_wrap(b, s, k);
    dp_send(c, fd, 0x19, b + s - h, k + h);
    id = tc_recv(c, fd);
    let e = dp_msg + dp_n;
    let q = dw_rid_of(dp_msg, e);
    tc_check(id == 0x1a && rd_val == 7 && q != U64_ALL && rlp_list(q, e) == 0 && rd_len == 4 && dw_eq(rd_off, bufaddr(tc_txb), 4) == 1, 18);
    // GetBlockHeaders [9, [...]] -> BlockHeaders [9, []]
    s = 64;
    k = rlp_put_u64_s(b + s, 9, 0, 9);
    store8(b + s + k, 0xc4);
    store8(b + s + k + 1, 1);
    store8(b + s + k + 2, 1);
    store8(b + s + k + 3, 0x80);
    store8(b + s + k + 4, 0x80);
    k = k + 5;
    h = tc_wrap(b, s, k);
    dp_send(c, fd, 0x13, b + s - h, k + h);
    id = tc_recv(c, fd);
    tc_check(id == 0x14 && dp_n == 3 && load8(dp_msg) == 0xc2 && load8(dp_msg + 1) == 9 && load8(dp_msg + 2) == 0xc0, 19);
    // our announcement: NewPooledTransactionHashes [[2], [41], [a]]
    dw_announce(bufaddr(tc_txa), 41, bufaddr(tc_ha));
    id = tc_recv(c, fd);
    tc_check(id == 0x18 && dp_n == 38 && load8(dp_msg + 1) == 2 && load8(dp_msg + 3) == 41 && dw_eq(dp_msg + 6, bufaddr(tc_ha), 32) == 1, 20);
    // a big Transactions message (300 transactions of 3000 bytes, about
    // 900 KB before snappy, many frames' worth of reads) arrives whole
    let big = arena_alloc(1048576);
    let bt = arena_alloc(3000);
    let i = 0;
    while i < 3000 fuel 3000 {
        store8(bt + i, (i * 7 + i / 13) & 255);
        i = i + 1;
    }
    store8(bt, 2);
    s = 16;
    k = 0;
    i = 0;
    while i < 300 fuel 300 {
        store8(bt + 1, i & 255);
        k = k + rlp_put_bytes_s(big + s + k, 3000 + 9, 0, bt, 3000);
        i = i + 1;
    }
    h = tc_wrap(big, s, k);
    n0 = tc_ntx;
    dp_send(c, fd, 0x12, big + s - h, k + h);
    t = 0;
    while tc_ntx < n0 + 300 && t < 3000 fuel 3000 {
        dw_poll(sk_now_ms());
        sk_sleep_ms(1);
        t = t + 1;
    }
    tc_check(tc_ntx == n0 + 300, 21);
    // a second connection with the same key once the first is live: refused
    let c2 = tc_dial(1, bufaddr(tc_gen));
    let fd2 = tc_fd;
    tc_check(c2 != 0 && tc_recv(c2, fd2) == 0x10 && tc_recv(c2, fd2) == 1 && dp_reason(dp_msg, dp_n) == 5, 22);
    sys_close(fd2);
    // a Status with another genesis: Disconnect (0x10)
    let g2 = arena_alloc(32);
    rx_cp(g2, bufaddr(tc_gen), 32);
    store8(g2, load8(g2) ^ 1);
    let c3 = tc_dial(2, g2);
    let fd3 = tc_fd;
    tc_check(c3 != 0 && tc_recv(c3, fd3) == 0x10 && tc_recv(c3, fd3) == 1 && dp_reason(dp_msg, dp_n) == 0x10, 23);
    sys_close(fd3);
    tc_check(dw_n_live == 1, 24);
    // the peer leaves: Disconnect, and the server drops it
    store8(b, 0xc1);
    store8(b + 1, 8);
    dp_send(c, fd, 1, b, 2);
    t = 0;
    while dw_n_live == 1 && t < 500 fuel 500 {
        dw_poll(sk_now_ms());
        sk_sleep_ms(1);
        t = t + 1;
    }
    tc_check(dw_n_live == 0 && dw_disc_last == 8, 25);
    sys_close(fd);
    return 0;
}

fn tc_silent() -> u64 {
    // three connections that never send: a poll stays quick, and the
    // handshake deadline drops them
    let a = sk_connect(0x7f000001, tc_port);
    let b = sk_connect(0x7f000001, tc_port);
    let s3 = sk_connect(0x7f000001, tc_port);
    let t0 = sk_now_ms();
    let i = 0;
    while i < 50 fuel 50 {
        dw_poll(sk_now_ms());
        i = i + 1;
    }
    let t1 = sk_now_ms();
    tc_check(t1 - t0 < 2000, 30);
    let used = 0;
    let j = 0;
    while j < DW_MAX fuel DW_MAX {
        if dw_st[j] == DW_AUTHW {
            used = used + 1;
        }
        j = j + 1;
    }
    tc_check(used == 3, 31);
    dw_poll(sk_now_ms() + DW_HS_MS + 1000);
    used = 0;
    j = 0;
    while j < DW_MAX fuel DW_MAX {
        if dw_st[j] != DW_FREE {
            used = used + 1;
        }
        j = j + 1;
    }
    tc_check(used == 0, 32);
    sys_close(a);
    sys_close(b);
    sys_close(s3);
    return 0;
}

// Two free loopback ports p, p + 1 (the listener's and tc_outbound's),
// below Linux's ephemeral range (32768..60999 by default), where a busy
// host's outgoing connections took the port a pid-derived pick landed on:
// from 24000 + 2 (pid mod 3500), each pair tried with a bind, the next pair
// when either is taken.
fn tc_free_ports(pid: u64) -> u64 {
    let k = 0;
    while k < 3500 fuel 3500 {
        let p = 24000 + ((pid + k) % 3500) * 2;
        let a = sk_listen(0x7f000001, p);
        let b = sk_listen(0x7f000001, p + 1);
        if a != U64_ALL {
            sys_close(a);
        }
        if b != U64_ALL {
            sys_close(b);
        }
        if a != U64_ALL && b != U64_ALL {
            return p;
        }
        k = k + 1;
    }
    return 24000;
}

fn tc_outbound() -> u64 {
    // a listener here, named by a "peer" line
    let port = tc_port + 1;
    let lfd = sk_listen(0x7f000001, port);
    tc_check(lfd != U64_ALL, 40);
    tc_key(bufaddr(tc_priv), 9);
    let pub = arena_alloc(64);
    ei_pub(bufaddr(tc_priv), pub);
    let cfg = bufaddr(tc_cfg);
    let p = cfg;
    let w = bufaddr(tc_rnd);
    rx_cp(p, bufaddr(dw_w_peer), 4);
    store8(p + 4, ' ');
    rx_cp(p + 5, bufaddr(dw_w_enode), 8);
    dw_tohex(pub, 64, p + 13);
    rx_cp(p + 141, w, 0);
    let q = p + 141;
    store8(q, '@');
    rx_cp(q + 1, bufaddr(tc_ip), 9);
    q = q + 10;
    store8(q, ':');
    let k = 1;
    let d = 10000;
    while d > 0 fuel 5 {
        store8(q + k, '0' + port / d % 10);
        k = k + 1;
        d = d / 10;
    }
    store8(q + k, 0);
    tc_check(tc_line(cfg) == 0 && dw_nt == 1, 41);
    let out0 = dw_n_out;
    dw_poll(sk_now_ms());
    tc_check(dw_n_out == out0 + 1, 42);
    // the dial arrives within 5 s, or the check fails (never a blocking
    // accept that no dial will end)
    if sk_wait(lfd, 5000) != 1 {
        tc_check(0, 43);
        sys_close(lfd);
        return 0;
    }
    let fd = sk_accept(lfd);
    tc_check(fd != U64_ALL, 43);
    let c = rx_new(bufaddr(tc_priv), 0);
    tc_key(bufaddr(tc_eph), 77);
    tc_key(bufaddr(tc_eph) + 32, 78);
    rx_set_eph(c, bufaddr(tc_eph), bufaddr(tc_eph) + 32);
    let b = tc_b;
    let ok = tc_pump(fd) == 1 && sk_read_exact(fd, b, 2, 2000) == 0;
    let sz = (load8(b) << 8) | load8(b + 1);
    ok = ok && sk_read_exact(fd, b + 2, sz, 2000) == 0 && rx_read_auth(c, b, sz + 2) == 0;
    tc_check(ok && dw_eq(c + RX_RPUB, bufaddr(dw_pub), 64) == 1, 44);
    tc_key(bufaddr(tc_rnd), 79);
    let n = rx_ack(c, bufaddr(tc_rnd), 50);
    sk_write_all(fd, c + RX_ACK, n);
    n = dp_hello(b, c + RX_PUB);
    dp_send(c, fd, 0, b, n);
    tc_check(tc_recv(c, fd) == 0 && dp_read_hello(dp_msg, dp_n) == 0, 45);
    store64(c + RX_SNAPPY, 1);
    let fh = fi_compute(bufaddr(tc_gen), 0, 0, sk_now_ms() / 1000);
    n = dp_status(b, 4217, bufaddr(tc_gen), bufaddr(tc_gen), fh, fi_next);
    dp_send(c, fd, 0x10, b, n);
    tc_check(tc_recv(c, fd) == 0x10, 46);
    let t = 0;
    while dw_n_live == 0 && t < 500 fuel 500 {
        dw_poll(sk_now_ms());
        sk_sleep_ms(1);
        t = t + 1;
    }
    tc_check(dw_n_live == 1, 47);
    // connected: no second dial, even past the redial period
    dw_poll(sk_now_ms() + DW_DIAL_MS + 100);
    tc_check(dw_n_out == out0 + 1, 48);
    // the peer gone and its listener closed: a redial is refused, and
    // counts as a failed dial, not a bad peer
    sys_close(fd);
    sys_close(lfd);
    let f0 = dw_n_dfail;
    let b0 = dw_n_bad;
    dw_dial(0);
    t = 0;
    while dw_n_dfail == f0 && t < 500 fuel 500 {
        dw_poll(sk_now_ms());
        sk_sleep_ms(1);
        t = t + 1;
    }
    tc_check(dw_n_dfail == f0 + 1 && dw_n_bad == b0, 49);
    return 0;
}

fn tc_rate() -> u64 {
    // the listener's per-address limit: DW_RATE_N in DW_RATE_MS
    dw_now = 1000000;
    let i = 0;
    let ok = 1;
    while i < DW_RATE_N fuel DW_RATE_N {
        ok = ok & dw_rate_ok(0x0100000a);
        i = i + 1;
    }
    tc_check(ok == 1 && dw_rate_ok(0x0100000a) == 0 && dw_rate_ok(0x0200000a) == 1, 50);
    dw_now = dw_now + DW_RATE_MS;
    tc_check(dw_rate_ok(0x0100000a) == 1, 51);
    return 0;
}

var tc_ip: [u8; 16] = "127.0.0.1";

fn main() -> u64 {
    tc_b = arena_alloc(65536);
    let i = 0;
    while i < 41 fuel 41 {
        tc_txa[i] = (i * 13 + 1) & 255;
        i = i + 1;
    }
    tc_txa[0] = 2;
    tc_txb[0] = 0xc3;
    tc_txb[1] = 1;
    tc_txb[2] = 2;
    tc_txb[3] = 3;
    keccak256(bufaddr(tc_txa), 41, bufaddr(tc_ha));
    keccak256(bufaddr(tc_txb), 4, bufaddr(tc_hb));
    tc_hc[0] = 0x77;
    tc_gen[0] = 0x42;
    tc_gen[31] = 0x24;
    tc_keys();
    let pid = syscall6(39, 0, 0, 0, 0, 0, 0);
    tc_port = tc_free_ports(pid);
    tc_cfg_num('p', 'o', 'r', 't', tc_port);
    tc_line(bufaddr(tc_fk));
    tc_check(dw_start(bufaddr(tc_gen), 4217) == 0 && dw_on == 1 && dw_net == 4217, 7);
    tc_inbound();
    tc_silent();
    tc_outbound();
    tc_rate();
    syscall6(87, bufaddr(tc_kpath), 0, 0, 0, 0, 0);
    put_num(tc_pass);
    put(' ');
    put('o');
    put('k');
    put(10);
    flush();
    if tc_fail != 0 {
        exit(1);
    }
    return 0;
}

var tc_fk: [u8; 32] = "forks 0 t0,t1,b0";
@legacy;
