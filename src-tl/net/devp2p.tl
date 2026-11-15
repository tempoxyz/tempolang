// devp2p over RLPx: message framing with snappy (EIP-706), the p2p
// capability's Hello, Disconnect, Ping and Pong, and eth/68's Status.
// A blocking client side for one connection (the live driver); a node's
// poll loop (net/dpeers.tl) reuses the encoders and dp_take.
//
// Build: ... net/sock.tl net/ecies.tl net/rlpx.tl net/snappy.tl
// net/forkid.tl net/devp2p.tl.
// Message ids: p2p 0x00 Hello, 0x01 Disconnect, 0x02 Ping, 0x03 Pong; the
// only other capability offered is eth/68, so its messages start at 0x10
// (Status 0x10, Transactions 0x12, NewPooledTransactionHashes 0x18,
// GetPooledTransactions 0x19, PooledTransactions 0x1a).
//   dp_dial(c, fd, rnd) -> 0 | DP_E_*      auth, ack, secrets (rnd: 48
//       ECIES bytes then 200 padding bytes)
//   dp_send(c, fd, id, data, n) -> 0 | DP_E_IO
//   dp_recv(c, fd, ms) -> 0 (dp_id, dp_msg, dp_n) | DP_TIMEOUT | DP_E_*
//   dp_hello(out, pub64) -> n;  dp_read_hello(msg, n) -> 0 | DP_E_HELLO
//   dp_status(out, net, head32, genesis32, fhash, fnext) -> n
//   dp_read_status(msg, n) -> 0 | DP_E_STATUS
// Messages are capped at DP_CAP bytes (4 MiB) after decompression; a
// larger one is an error here (devp2p allows 16 MiB).

const DP_E_IO = 1;
const DP_E_HS = 2;
const DP_E_MAC = 3;
const DP_E_BIG = 4;
const DP_E_SNAPPY = 5;
const DP_E_RLP = 6;
const DP_E_HELLO = 7;
const DP_E_STATUS = 8;
const DP_TIMEOUT = 9;
const DP_CAP = 4194304;
const DP_HS_MS = 10000;

var dp_in: u64;
var dp_out: u64;
var dp_tmp: u64;
var dp_id: u64;
var dp_msg: u64;
var dp_n: u64;
var dp_hs: [u8; 1024];

@once fn dp_bufs() -> u64 {
    if dp_in == 0 {
        dp_in = arena_alloc(DP_CAP + 64);
        dp_out = arena_alloc(DP_CAP + DP_CAP / 6 + 128);
        dp_tmp = arena_alloc(DP_CAP + DP_CAP / 6 + 64);
    }
    return 0;
}

fn dp_dial(c: u64, fd: u64, rnd: u64) -> u64 {
    let n = rx_auth(c, rnd, 200);
    if n == 0 {
        return DP_E_HS;
    }
    if sk_write_all(fd, c + RX_AUTH, n) != 0 {
        return DP_E_IO;
    }
    let b = bufaddr(dp_hs);
    if sk_read_exact(fd, b, 2, DP_HS_MS) != 0 {
        return DP_E_IO;
    }
    let sz = (load8(b) << 8) | load8(b + 1);
    if sz + 2 > RX_PKT {
        return DP_E_HS;
    }
    if sk_read_exact(fd, b + 2, sz, DP_HS_MS) != 0 {
        return DP_E_IO;
    }
    if rx_read_ack(c, b, sz + 2) != 0 {
        return DP_E_HS;
    }
    return 0;
}

fn dp_send(c: u64, fd: u64, id: u64, data: u64, n: u64) -> u64 {
    dp_bufs();
    let k = rlp_put_u64(dp_tmp, id);
    if load64(c + RX_SNAPPY) == 1 {
        k = k + sn_encode(data, n, dp_tmp + k);
    } else {
        rx_cp(dp_tmp + k, data, n);
        k = k + n;
    }
    let f = rx_seal(c, dp_tmp, k, dp_out);
    if sk_write_all(fd, dp_out, f) != 0 {
        return DP_E_IO;
    }
    return 0;
}

// Take the frame-data at base[0..size]: the id, then the payload
// (decompressed into dp_tmp when snappy is on).
fn dp_take(c: u64, base: u64, size: u64) -> u64 {
    if rlp_u64(base, base + size) != 0 {
        return DP_E_RLP;
    }
    dp_id = rd_val;
    let p = rd_end;
    let m = base + size - p;
    if load64(c + RX_SNAPPY) == 1 {
        let u = sn_decode(p, m, dp_tmp, DP_CAP);
        if u == U64_ALL {
            return DP_E_SNAPPY;
        }
        dp_msg = dp_tmp;
        dp_n = u;
        return 0;
    }
    dp_msg = p;
    dp_n = m;
    return 0;
}

fn dp_recv(c: u64, fd: u64, ms: u64) -> u64 {
    dp_bufs();
    let w = sk_wait(fd, ms);
    if w == 0 {
        return DP_TIMEOUT;
    }
    if w == 2 {
        return DP_E_IO;
    }
    if sk_read_exact(fd, dp_in, 32, DP_HS_MS) != 0 {
        return DP_E_IO;
    }
    let size = rx_open_hdr(c, dp_in);
    if size == U64_ALL {
        return DP_E_MAC;
    }
    if size > DP_CAP {
        return DP_E_BIG;
    }
    let bl = rx_body_len(size);
    if sk_read_exact(fd, dp_in, bl, DP_HS_MS) != 0 {
        return DP_E_IO;
    }
    if rx_open_body(c, dp_in, size) != 0 {
        return DP_E_MAC;
    }
    return dp_take(c, dp_in, size);
}

var dp_name: [u8; 16] = "tempolang/v0.1";
var dp_eth: [u8; 4] = "eth";

fn dp_hello(out: u64, pub: u64) -> u64 {
    let b = out + 4;
    let p = b;
    p = p + rlp_put_u64(p, 5);
    p = p + rlp_put_bytes(p, bufaddr(dp_name), 14);
    // [["eth", 68]]: c6 c5 83 'e' 't' 'h' 44
    store8(p, 0xc6);
    store8(p + 1, 0xc5);
    p = p + 2;
    p = p + rlp_put_bytes(p, bufaddr(dp_eth), 3);
    p = p + rlp_put_u64(p, 68);
    p = p + rlp_put_u64(p, 0);
    p = p + rlp_put_bytes(p, pub, 64);
    let ln = p - b;
    let h = rlp_put_hdr_len(ln);
    rlp_put_hdr(out, 0xc0, ln);
    rx_cp(out + h, b, ln);
    return h + ln;
}

// Hello with the capabilities eth/68 and tempo/1 (tempo crates/node/src/
// gossip: finalization certificates), so eth's ids start at 0x10 (17 of
// them) and tempo/1's one message, NewFinalization, is 0x21 when both are
// shared (dp_has_tempo).
var dp_tempo: [u8; 8] = "tempo";
const DP_NEW_FIN = 0x21;
fn dp_hello_tempo(out: u64, pub: u64) -> u64 {
    let b = out + 4;
    let p = b;
    p = p + rlp_put_u64(p, 5);
    p = p + rlp_put_bytes(p, bufaddr(dp_name), 14);
    // ce | c5 83 'eth' 44 | c7 85 'tempo' 01
    store8(p, 0xce);
    store8(p + 1, 0xc5);
    p = p + 2;
    p = p + rlp_put_bytes(p, bufaddr(dp_eth), 3);
    p = p + rlp_put_u64(p, 68);
    store8(p, 0xc7);
    p = p + 1;
    p = p + rlp_put_bytes(p, bufaddr(dp_tempo), 5);
    p = p + rlp_put_u64(p, 1);
    p = p + rlp_put_u64(p, 0);
    p = p + rlp_put_bytes(p, pub, 64);
    let ln = p - b;
    let h = rlp_put_hdr_len(ln);
    rlp_put_hdr(out, 0xc0, ln);
    rx_cp(out + h, b, ln);
    return h + ln;
}

// The remote's Hello: version, client id (dp_cid, dp_cidn), whether it
// offers eth/68 (dp_has68) and tempo/1 (dp_has_tempo), its node key
// (dp_rkey); extra list elements are ignored (EIP-8).
var dp_pver: u64;
var dp_cid: u64;
var dp_cidn: u64;
var dp_has68: u64;
var dp_has_tempo: u64;
var dp_rkey: u64;

fn dp_read_hello(msg: u64, n: u64) -> u64 {
    let e = msg + n;
    if rlp_list(msg, e) != 0 {
        return DP_E_HELLO;
    }
    let q = rd_off;
    let le = rd_end;
    if rlp_u64(q, le) != 0 {
        return DP_E_HELLO;
    }
    dp_pver = rd_val;
    q = rd_end;
    if rlp_str(q, le) != 0 {
        return DP_E_HELLO;
    }
    dp_cid = rd_off;
    dp_cidn = rd_len;
    q = rd_end;
    if rlp_list(q, le) != 0 {
        return DP_E_HELLO;
    }
    let cq = rd_off;
    let ce = rd_end;
    q = rd_end;
    dp_has68 = 0;
    dp_has_tempo = 0;
    while cq < ce fuel 1024 {
        if rlp_list(cq, ce) != 0 {
            return DP_E_HELLO;
        }
        let nx = rd_end;
        let iq = rd_off;
        let ie = rd_end;
        if rlp_str(iq, ie) != 0 {
            return DP_E_HELLO;
        }
        let nm = rd_off;
        let nml = rd_len;
        iq = rd_end;
        if rlp_u64(iq, ie) != 0 {
            return DP_E_HELLO;
        }
        if nml == 3 && load8(nm) == 'e' && load8(nm + 1) == 't' && load8(nm + 2) == 'h' && rd_val == 68 {
            dp_has68 = 1;
        }
        if nml == 5 && load8(nm) == 't' && load8(nm + 1) == 'e' && load8(nm + 2) == 'm' && load8(nm + 3) == 'p' && load8(nm + 4) == 'o' && rd_val == 1 {
            dp_has_tempo = 1;
        }
        cq = nx;
    }
    if rlp_u64(q, le) != 0 {
        return DP_E_HELLO;
    }
    q = rd_end;
    if rlp_fixed(q, le, 64) != 0 {
        return DP_E_HELLO;
    }
    dp_rkey = rd_off;
    return 0;
}

// The fork id [hash as 4 bytes, next].
fn dp_forkid(f: u64, fhash: u64, fnext: u64) -> u64 {
    store8(f + 1, 0x84);
    store8(f + 2, (fhash >> 24) & 255);
    store8(f + 3, (fhash >> 16) & 255);
    store8(f + 4, (fhash >> 8) & 255);
    store8(f + 5, fhash & 255);
    let fl = 5 + rlp_put_u64(f + 6, fnext);
    store8(f, 0xc0 + fl);
    return 1 + fl;
}

fn dp_status(out: u64, net: u64, head: u64, genesis: u64, fhash: u64, fnext: u64) -> u64 {
    let b = out + 4;
    let p = b;
    p = p + rlp_put_u64(p, 68);
    p = p + rlp_put_u64(p, net);
    p = p + rlp_put_u64(p, 0);
    p = p + rlp_put_bytes(p, head, 32);
    p = p + rlp_put_bytes(p, genesis, 32);
    p = p + dp_forkid(p, fhash, fnext);
    let ln = p - b;
    let h = rlp_put_hdr_len(ln);
    rlp_put_hdr(out, 0xc0, ln);
    rx_cp(out + h, b, ln);
    return h + ln;
}

// eth/68 Status: version, network id, total difficulty (any size),
// head and genesis hashes, fork id.
var dp_sver: u64;
var dp_snet: u64;
var dp_shead: u64;
var dp_sgen: u64;
var dp_fhash: u64;
var dp_fnext: u64;

fn dp_read_status(msg: u64, n: u64) -> u64 {
    if rlp_list(msg, msg + n) != 0 {
        return DP_E_STATUS;
    }
    let q = rd_off;
    let le = rd_end;
    if rlp_u64(q, le) != 0 {
        return DP_E_STATUS;
    }
    dp_sver = rd_val;
    q = rd_end;
    if rlp_u64(q, le) != 0 {
        return DP_E_STATUS;
    }
    dp_snet = rd_val;
    q = rd_end;
    if rlp_uint(q, le, 32) != 0 {
        return DP_E_STATUS;
    }
    q = rd_end;
    if rlp_fixed(q, le, 32) != 0 {
        return DP_E_STATUS;
    }
    dp_shead = rd_off;
    q = rd_end;
    if rlp_fixed(q, le, 32) != 0 {
        return DP_E_STATUS;
    }
    dp_sgen = rd_off;
    q = rd_end;
    if rlp_list(q, le) != 0 {
        return DP_E_STATUS;
    }
    let fe = rd_end;
    q = rd_off;
    if rlp_fixed(q, fe, 4) != 0 {
        return DP_E_STATUS;
    }
    dp_fhash = (load8(rd_off) << 24) | (load8(rd_off + 1) << 16) | (load8(rd_off + 2) << 8) | load8(rd_off + 3);
    q = rd_end;
    if rlp_u64(q, fe) != 0 {
        return DP_E_STATUS;
    }
    dp_fnext = rd_val;
    return 0;
}

// Disconnect's reason: [reason] or a bare reason byte (older peers);
// 255 when unreadable.
fn dp_reason(msg: u64, n: u64) -> u64 {
    if n == 0 {
        return 255;
    }
    if rlp_list(msg, msg + n) == 0 {
        let le = rd_end;
        if rd_len == 0 {
            return 0;
        }
        if rlp_u64(rd_off, le) == 0 {
            return rd_val;
        }
        return 255;
    }
    if rlp_u64(msg, msg + n) == 0 {
        return rd_val;
    }
    return 255;
}
@legacy;
