// rlpx_dial: a live devp2p client (tests/net/rlpx_live.sh builds and runs
// it against a tempo node). Dials the enode, runs the RLPx handshake,
// exchanges Hello and eth/68 Status, checks the peer's genesis and fork id
// (EIP-2124 rules), then stays connected for SECS seconds: answers Ping,
// pings every 5 s, counts what the peer sends. With a raw transaction it
// gossips it: "tx" sends Transactions (0x12); "ann" sends
// NewPooledTransactionHashes (0x18) and answers GetPooledTransactions
// (0x19) with PooledTransactions (0x1a).
//
//   rlpx_dial IP PORT PUBHEX GENESISHEX HEADHEX NETID SECS FORKS [MODE TXHEX]
// FORKS: "-" or a comma list of bN (block) and tN (timestamp) activations.
// Prints one line per event; exits 0 when Status was exchanged and the
// connection lived SECS seconds, 1 otherwise.

var dl_rpub: [u8; 64];
var dl_gen: [u8; 32];
var dl_head: [u8; 32];
var dl_tx: [u8; 2048];
var dl_txn: u64;
var dl_txh: [u8; 32];
var dl_seen: [u64; 256];
var dl_fk: [u8; 4096];

fn dl_puts(s: u64) -> u64 {
    let i = 0;
    while load8(s + i) != 0 fuel 4096 {
        put(load8(s + i));
        i = i + 1;
    }
    return 0;
}

var dl_hx: [u8; 16] = "0123456789abcdef";
fn dl_hex(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        put(dl_hx[load8(a + i) >> 4]);
        put(dl_hx[load8(a + i) & 15]);
        i = i + 1;
    }
    return 0;
}

fn dl_hex32(v: u64) -> u64 {
    let k = 0;
    while k < 8 fuel 8 {
        put(dl_hx[(v >> (28 - 4 * k)) & 15]);
        k = k + 1;
    }
    return 0;
}

var dl_s_hs: [u8; 32] = "handshake ok\n";
var dl_s_hello: [u8; 32] = "hello ";
var dl_s_status: [u8; 32] = "status net ";
var dl_s_disc: [u8; 32] = "disconnect reason ";
var dl_s_err: [u8; 32] = "error ";
var dl_s_msg: [u8; 32] = "msg 0x";
var dl_s_done: [u8; 64] = "done pings_sent pongs pings_recv ";
var dl_s_tx: [u8; 32] = "sent tx ";
var dl_s_ann: [u8; 32] = "announced tx ";
var dl_s_get: [u8; 32] = "served GetPooledTransactions\n";

fn dl_fail(code: u64) -> u64 {
    dl_puts(bufaddr(dl_s_err));
    put_num(code);
    put(10);
    flush();
    exit(1);
    return 0;
}

// FORKS argument -> fi_add_block / fi_add_time.
fn dl_forks() -> u64 {
    fi_reset();
    let n = argv(8, dl_fk, 0, 4095);
    if n == 1 && dl_fk[0] == '-' {
        return 0;
    }
    let i = 0;
    while i < n fuel 4096 {
        let kind = dl_fk[i];
        i = i + 1;
        let v = 0;
        while i < n && dl_fk[i] != ',' fuel 32 {
            v = v * 10 + dl_fk[i] - 48;
            i = i + 1;
        }
        i = i + 1;
        if kind == 't' {
            fi_add_time(v);
        } else {
            fi_add_block(v);
        }
    }
    return 0;
}

var dl_body: [u8; 4096];

// Transactions: [tx] (a typed transaction is an RLP string of its bytes,
// a legacy one its own list).
fn dl_txlist(out: u64) -> u64 {
    let b = bufaddr(dl_body);
    let k = 0;
    if dl_tx[0] >= 0xc0 {
        rx_cp(b, bufaddr(dl_tx), dl_txn);
        k = dl_txn;
    } else {
        k = rlp_put_bytes(b, bufaddr(dl_tx), dl_txn);
    }
    let h = rlp_put_hdr(out, 0xc0, k);
    rx_cp(out + h, b, k);
    return h + k;
}

fn main() -> u64 {
    let ip = na_ip(1);
    let port = na_num(2);
    na_hex(3, bufaddr(dl_rpub));
    na_hex(4, bufaddr(dl_gen));
    na_hex(5, bufaddr(dl_head));
    let netid = na_num(6);
    let secs = na_num(7);
    dl_forks();
    let mode = 0;
    if argc() > 10 {
        let mb = argv(9, dl_fk, 0, 16);
        mode = 1;
        if mb == 3 && dl_fk[0] == 'a' {
            mode = 2;
        }
        dl_txn = na_hex(10, bufaddr(dl_tx));
    }
    let keys = arena_alloc(512);
    sk_random(keys, 512);
    // a scalar below n: clear the top bit of each key
    store8(keys, load8(keys) & 127);
    store8(keys + 32, load8(keys + 32) & 127);
    store8(keys + 96, load8(keys + 96) & 127);
    let fd = sk_connect(ip, port);
    if fd == U64_ALL {
        dl_fail(100);
    }
    let t0 = sk_now_ms();
    let c = rx_new(keys, bufaddr(dl_rpub));
    rx_set_eph(c, keys + 32, keys + 64);
    let r = dp_dial(c, fd, keys + 96);
    if r != 0 {
        dl_fail(r);
    }
    let t1 = sk_now_ms();
    dl_puts(bufaddr(dl_s_hs));
    let b = arena_alloc(8192);
    let n = dp_hello(b, c + RX_PUB);
    if dp_send(c, fd, 0, b, n) != 0 {
        dl_fail(101);
    }
    r = dp_recv(c, fd, 10000);
    if r != 0 {
        dl_fail(r);
    }
    if dp_id == 1 {
        dl_puts(bufaddr(dl_s_disc));
        put_num(dp_reason(dp_msg, dp_n));
        put(10);
        flush();
        exit(1);
    }
    if dp_id != 0 || dp_read_hello(dp_msg, dp_n) != 0 {
        dl_fail(102);
    }
    dl_puts(bufaddr(dl_s_hello));
    let i = 0;
    while i < dp_cidn fuel 256 {
        put(load8(dp_cid + i));
        i = i + 1;
    }
    put(' ');
    put('v');
    put_num(dp_pver);
    put(' ');
    put('e');
    put('t');
    put('h');
    put('6');
    put('8');
    put('=');
    put_num(dp_has68);
    put(10);
    if dp_has68 == 0 {
        dl_fail(103);
    }
    if dp_pver >= 5 {
        store64(c + RX_SNAPPY, 1);
    }
    let fh = fi_compute(bufaddr(dl_gen), 0, 0, t0 / 1000);
    let fnx = fi_next;
    n = dp_status(b, netid, bufaddr(dl_head), bufaddr(dl_gen), fh, fnx);
    if dp_send(c, fd, 0x10, b, n) != 0 {
        dl_fail(104);
    }
    // the peer's Status (skipping anything else first)
    let got = 0;
    while got == 0 fuel 64 {
        r = dp_recv(c, fd, 10000);
        if r != 0 {
            dl_fail(r);
        }
        if dp_id == 1 {
            dl_puts(bufaddr(dl_s_disc));
            put_num(dp_reason(dp_msg, dp_n));
            put(10);
            flush();
            exit(1);
        }
        if dp_id == 0x10 {
            got = 1;
        }
    }
    if dp_read_status(dp_msg, dp_n) != 0 {
        dl_fail(105);
    }
    let t2 = sk_now_ms();
    let fv = fi_validate(bufaddr(dl_gen), 0, 0, t0 / 1000, dp_fhash, dp_fnext);
    dl_puts(bufaddr(dl_s_status));
    put_num(dp_snet);
    put(' ');
    put('v');
    put_num(dp_sver);
    put(' ');
    put('f');
    put('o');
    put('r');
    put('k');
    put(' ');
    dl_hex32(dp_fhash);
    put(' ');
    put_num(dp_fnext);
    put(' ');
    put('o');
    put('u');
    put('r');
    put('s');
    put(' ');
    dl_hex32(fh);
    put(' ');
    put_num(fnx);
    put(' ');
    put('v');
    put('a');
    put('l');
    put('i');
    put('d');
    put('=');
    put_num(fv);
    put(' ');
    put('g');
    put('e');
    put('n');
    put('e');
    put('s');
    put('i');
    put('s');
    put('=');
    put_num(dl_same(dp_sgen, bufaddr(dl_gen), 32));
    put(' ');
    put('m');
    put('s');
    put('=');
    put_num(t1 - t0);
    put('/');
    put_num(t2 - t0);
    put(10);
    flush();
    if fv != 0 || dl_same(dp_sgen, bufaddr(dl_gen), 32) == 0 || dp_snet != netid {
        dl_fail(106);
    }
    // gossip
    if mode != 0 {
        keccak256(bufaddr(dl_tx), dl_txn, bufaddr(dl_txh));
        if mode == 1 {
            n = dl_txlist(b);
            if dp_send(c, fd, 0x12, b, n) != 0 {
                dl_fail(107);
            }
            dl_puts(bufaddr(dl_s_tx));
        } else {
            // [types, [sizes], [hashes]]
            let p = b + 4;
            let ty = 0;
            if dl_tx[0] < 0x80 {
                ty = dl_tx[0];
            }
            // types: one byte, below 0x80, so its own RLP
            store8(p, ty);
            p = p + 1;
            let sz = rlp_put_u64(p + 1, dl_txn);
            store8(p, 0xc0 + sz);
            p = p + 1 + sz;
            store8(p, 0xe1);
            p = p + 1 + rlp_put_bytes(p + 1, bufaddr(dl_txh), 32);
            let ln = p - b - 4;
            let h = rlp_put_hdr_len(ln);
            rlp_put_hdr(b + 4 - h, 0xc0, ln);
            if dp_send(c, fd, 0x18, b + 4 - h, ln + h) != 0 {
                dl_fail(108);
            }
            dl_puts(bufaddr(dl_s_ann));
        }
        dl_hex(bufaddr(dl_txh), 32);
        put(10);
        flush();
    }
    let pings = 0;
    let pongs = 0;
    let rpings = 0;
    let last = sk_now_ms();
    let ping = arena_alloc(8);
    store8(ping, 0xc0);
    while sk_now_ms() < t0 + secs * 1000 fuel 1099511627776 {
        if sk_now_ms() >= last + 5000 {
            if dp_send(c, fd, 2, ping, 1) != 0 {
                dl_fail(109);
            }
            pings = pings + 1;
            last = sk_now_ms();
        }
        r = dp_recv(c, fd, 500);
        if r == 0 {
            if dp_id == 1 {
                dl_puts(bufaddr(dl_s_disc));
                put_num(dp_reason(dp_msg, dp_n));
                put(10);
                flush();
                exit(1);
            }
            if dp_id == 2 {
                rpings = rpings + 1;
                dp_send(c, fd, 3, ping, 1);
            }
            if dp_id == 3 {
                pongs = pongs + 1;
            }
            if dp_id == 0x19 && mode == 2 {
                // [request-id, [hashes]] -> [request-id, [tx]]
                if rlp_list(dp_msg, dp_msg + dp_n) == 0 && rlp_u64(rd_off, rd_end) == 0 {
                    let rid = rd_val;
                    let p = b + 8;
                    p = p + rlp_put_u64(p, rid);
                    p = p + dl_txlist(p);
                    let ln = p - b - 8;
                    let h = rlp_put_hdr_len(ln);
                    rlp_put_hdr(b + 8 - h, 0xc0, ln);
                    dp_send(c, fd, 0x1a, b + 8 - h, ln + h);
                    dl_puts(bufaddr(dl_s_get));
                }
            }
            if dp_id < 256 {
                if dl_seen[dp_id] == 0 {
                    dl_puts(bufaddr(dl_s_msg));
                    put(dl_hx[dp_id >> 4]);
                    put(dl_hx[dp_id & 15]);
                    put(' ');
                    put_num(dp_n);
                    put(10);
                    flush();
                }
                dl_seen[dp_id] = dl_seen[dp_id] + 1;
            }
        } else {
            if r != DP_TIMEOUT {
                dl_fail(r);
            }
        }
    }
    dl_puts(bufaddr(dl_s_done));
    put_num(pings);
    put(' ');
    put_num(pongs);
    put(' ');
    put_num(rpings);
    put(10);
    // Disconnect [client quitting]
    store8(ping, 0xc1);
    store8(ping + 1, 8);
    dp_send(c, fd, 1, ping, 2);
    flush();
    return 0;
}

fn dl_same(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 64 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}
@legacy;
