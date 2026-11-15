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

// The buffers' sizes (dp_bufs).
const DP_IN = 4194368;
const DP_OUT = 4893482;
const DP_TMP = 4893418;
// The span a Hello or Status is written into (at most about 150 bytes).
const DP_MSG = 512;

var dp_in: u64;
var dp_out: u64;
var dp_tmp: u64;
var dp_id: u64;
var dp_msg: u64;
var dp_n: u64;
var dp_hs: [u8; 1024];

@once fn dp_bufs() -> u64 {
    if dp_in == 0 {
        dp_in = rx_alloc(DP_CAP + 64);
        dp_out = rx_alloc(DP_CAP + DP_CAP / 6 + 128);
        dp_tmp = rx_alloc(DP_CAP + DP_CAP / 6 + 64);
    }
    return 0;
}

fn dp_dial(c: u64, fd: u64, rnd: u64) -> u64 {
    let n = rx_auth(c, rnd, 200);
    if n == 0 {
        return DP_E_HS;
    }
    if sk_write_all(fd, rx_at(c, RX_AUTH), n) != 0 {
        return DP_E_IO;
    }
    let b = bufaddr(dp_hs);
    if sk_read_exact(fd, b, 2, DP_HS_MS) != 0 {
        return DP_E_IO;
    }
    let sz = (dp_hs[0] << 8) | dp_hs[1];
    if sz + 2 > RX_PKT {
        return DP_E_HS;
    }
    if sk_read_exact(fd, mem_at(b, RX_PKT, 2), sz, DP_HS_MS) != 0 {
        return DP_E_IO;
    }
    if rx_read_ack(c, b, sz + 2) != 0 {
        return DP_E_HS;
    }
    return 0;
}

// k + w for w more bytes written at dp_tmp + k (past dp_tmp the old code
// overran the buffer).
fn dp_tmp_adv(k: u64, w: u64) -> u64 {
    if k > DP_TMP || w > DP_TMP - k {
        rt_fatal(70);
        return 0;
    }
    return k + w;
}

// The message id's RLP, copied to the front of dp_tmp.
var dp_ib: [u8; 16];

fn dp_send(c: u64, fd: u64, id: u64, data: u64, n: u64) -> u64 {
    dp_bufs();
    let k = rlp_put_u64_s(dp_ib, 16, 0, id);
    if k > DP_TMP {
        rt_fatal(70);
        return 0;
    }
    rx_cp(dp_tmp, bufaddr(dp_ib), k);
    if rx_ld(c, RX_SNAPPY) == 1 {
        k = dp_tmp_adv(k, sn_encode(data, n, mem_at(dp_tmp, DP_TMP, k)));
    } else {
        rx_cp(mem_at(dp_tmp, DP_TMP, k), data, n);
        k = dp_tmp_adv(k, n);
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
    let e = dp_lim(base, size);
    if rlp_u64(base, e) != 0 {
        return DP_E_RLP;
    }
    dp_id = rd_val;
    let p = rd_end;
    if p > e {
        // the old length underflowed (trapped)
        rt_fatal(70);
        return 0;
    }
    let m = e - p;
    if rx_ld(c, RX_SNAPPY) == 1 {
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

// The limit p + n of a message at p, as the old code computed it (the
// span is any length: an overflow traps in mem_at's addition as it did).
fn dp_lim(p: u64, n: u64) -> u64 {
    return mem_at(p, U64_ALL, n);
}

// The writer of Hello and Status: dp_p is the offset in dp_mb (DP_MSG
// bytes) of the next byte; the list's payload starts at dp_mb + 4, and
// dp_wend copies the finished list to out.
@range(512) var dp_p: u64;
var dp_mb: [u8; 512];

fn dp_adv(w: u64) -> u64 {
    if w > DP_MSG {
        rt_fatal(70);
        return 0;
    }
    let np = dp_p + w;
    if np > DP_MSG {
        rt_fatal(70);
        return 0;
    }
    dp_p = np;
    return 0;
}

fn dp_w8(v: u64) -> u64 {
    if dp_p >= DP_MSG {
        rt_fatal(70);
        return 0;
    }
    dp_mb[dp_p] = v & 255;
    return dp_adv(1);
}

fn dp_wu64(v: u64) -> u64 {
    return dp_adv(rlp_put_u64_s(dp_mb, DP_MSG, dp_p, v));
}

fn dp_wbytes(src: u64, n: u64) -> u64 {
    return dp_adv(rlp_put_bytes_s(dp_mb, DP_MSG, dp_p, src, n));
}

// The list header in front of its payload in dp_mb, the whole list copied
// to out; the length.
fn dp_wend(out: u64) -> u64 {
    if dp_p < 4 {
        rt_fatal(70);
        return 0;
    }
    let ln = dp_p - 4;
    let h = rlp_hlen(ln);
    if h > 4 {
        rt_fatal(70);
        return 0;
    }
    rlp_put_hdr_s(dp_mb, DP_MSG, 4 - h, 0xc0, ln);
    rx_cp(out, mem_at(bufaddr(dp_mb), DP_MSG, 4 - h), h + ln);
    return h + ln;
}

fn dp_hello(out: u64, pub: u64) -> u64 {
    dp_p = 4;
    dp_wu64(5);
    dp_wbytes(bufaddr(dp_name), 14);
    // [["eth", 68]]: c6 c5 83 'e' 't' 'h' 44
    dp_w8(0xc6);
    dp_w8(0xc5);
    dp_wbytes(bufaddr(dp_eth), 3);
    dp_wu64(68);
    dp_wu64(0);
    dp_wbytes(pub, 64);
    return dp_wend(out);
}

// Hello with the capabilities eth/68 and tempo/1 (tempo crates/node/src/
// gossip: finalization certificates), so eth's ids start at 0x10 (17 of
// them) and tempo/1's one message, NewFinalization, is 0x21 when both are
// shared (dp_has_tempo).
var dp_tempo: [u8; 8] = "tempo";
const DP_NEW_FIN = 0x21;
fn dp_hello_tempo(out: u64, pub: u64) -> u64 {
    dp_p = 4;
    dp_wu64(5);
    dp_wbytes(bufaddr(dp_name), 14);
    // ce | c5 83 'eth' 44 | c7 85 'tempo' 01
    dp_w8(0xce);
    dp_w8(0xc5);
    dp_wbytes(bufaddr(dp_eth), 3);
    dp_wu64(68);
    dp_w8(0xc7);
    dp_wbytes(bufaddr(dp_tempo), 5);
    dp_wu64(1);
    dp_wu64(0);
    dp_wbytes(pub, 64);
    return dp_wend(out);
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
    let e = dp_lim(msg, n);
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
    let it = 0;
    while cq < ce && it < 1024 fuel 1024 {
        it = it + 1;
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
        if nml == 3 {
            if mem_ld8(nm, 3, 0) == 'e' && mem_ld8(nm, 3, 1) == 't' && mem_ld8(nm, 3, 2) == 'h' && rd_val == 68 {
                dp_has68 = 1;
            }
        }
        if nml == 5 {
            if mem_ld8(nm, 5, 0) == 't' && mem_ld8(nm, 5, 1) == 'e' && mem_ld8(nm, 5, 2) == 'm' && mem_ld8(nm, 5, 3) == 'p' && mem_ld8(nm, 5, 4) == 'o' && rd_val == 1 {
                dp_has_tempo = 1;
            }
        }
        cq = nx;
    }
    if cq < ce {
        // past 1024 capabilities the old loop ran out of fuel (trapped)
        rt_fatal(70);
        return 0;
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

// The fork id [hash as 4 bytes, next] at f (at most 15 bytes); next is
// encoded in dp_fb and copied.
var dp_fb: [u8; 16];
fn dp_forkid(f: u64, fhash: u64, fnext: u64) -> u64 {
    mem_st8(f, 16, 1, 0x84);
    mem_st8(f, 16, 2, (fhash >> 24) & 255);
    mem_st8(f, 16, 3, (fhash >> 16) & 255);
    mem_st8(f, 16, 4, (fhash >> 8) & 255);
    mem_st8(f, 16, 5, fhash & 255);
    let w = rlp_put_u64_s(dp_fb, 16, 0, fnext);
    if w > 9 {
        rt_fatal(70);
        return 0;
    }
    rx_cp(mem_at(f, 16, 6), bufaddr(dp_fb), w);
    let fl = 5 + w;
    mem_st8(f, 16, 0, 0xc0 + fl);
    return 1 + fl;
}

fn dp_status(out: u64, net: u64, head: u64, genesis: u64, fhash: u64, fnext: u64) -> u64 {
    dp_p = 4;
    dp_wu64(68);
    dp_wu64(net);
    dp_wu64(0);
    dp_wbytes(head, 32);
    dp_wbytes(genesis, 32);
    if dp_p > DP_MSG - 16 {
        rt_fatal(70);
        return 0;
    }
    dp_adv(dp_forkid(mem_at(bufaddr(dp_mb), DP_MSG, dp_p), fhash, fnext));
    return dp_wend(out);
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
    if rlp_list(msg, dp_lim(msg, n)) != 0 {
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
    let fh = rd_off;
    dp_fhash = ((mem_ld8(fh, 4, 0) & 255) << 24) | ((mem_ld8(fh, 4, 1) & 255) << 16) | ((mem_ld8(fh, 4, 2) & 255) << 8) | mem_ld8(fh, 4, 3);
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
    let e = dp_lim(msg, n);
    if rlp_list(msg, e) == 0 {
        let le = rd_end;
        if rd_len == 0 {
            return 0;
        }
        if rlp_u64(rd_off, le) == 0 {
            return rd_val;
        }
        return 255;
    }
    if rlp_u64(msg, e) == 0 {
        return rd_val;
    }
    return 255;
}

