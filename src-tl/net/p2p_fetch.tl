// p2p_fetch: finalized Tempo blocks and their finalization certificates
// from Tempo's devp2p network, with no RPC, as node/fetch.sh vector lines
// for drivers/node_follow.tl (scripts/node-follow/p2p.sh pipes one into
// the other).
//
// Every tempo node (v1.17 and later, validators and followers) offers two
// RLPx capabilities: eth/68, which serves headers and bodies, and tempo/1
// (tempo crates/node/src/gossip), whose one message NewFinalization carries
// a commonware simplex Finalization (the bytes of consensus_getFinalization's
// certificate). A peer sends the newest certificate it holds when the
// session comes up and each newer one as consensus finalizes it. Hello
// offers [eth/68, tempo/1], so eth's ids start at 0x10 (17 of them) and
// NewFinalization is 0x21.
//
// A certificate names its block by hash (the proposal's payload), not by
// number: the tip's header is asked by hash (GetBlockHeaders, amount 1),
// then the blocks from FIRST up to the tip by number in batches
// (GetBlockHeaders) and their bodies by hash (GetBlockBodies). A header's
// hash is keccak(its RLP); a batch is taken only when each header has the
// next number and its parent hash is the hash of the block before it (the
// last one emitted, for the first). Nothing past a certified tip is
// emitted, so every block written is final: one without a certificate of
// its own is finalized by the follower through the next one with one
// (fin=desc), over the same parent-hash chain. A block's raw RLP is
// [header, transactions, ommers, withdrawals] (the body's items after the
// header). Per block:
//   B <number> <hash> 0
//   Z <certificate hex>        when a peer gossiped this block's
//   R <raw block hex>
// A peer that fails, stalls (10 s a request) or does not hold the range
// is dropped and the next one dialed, round robin. A peer's requests for
// headers, bodies, receipts or pooled transactions get empty replies, its
// Pings Pongs. Notes and a stats line every 10 s go to stderr.
//
//   p2p_fetch GENESISHEX NETID FORKS FIRST PEERS [SECS [COUNT [BATCH]]]
// GENESISHEX "-": the first peer's. FORKS: "-" or bN / tN activations (as rlpx_dial). PEERS: comma-separated
// enode://<128 hex>@<ipv4>:<port>. SECS: stop after that many seconds (0:
// never); COUNT: after that many blocks, at the first with its own
// certificate (0: never); BATCH: blocks a
// request (default 256, at most 1024). Exits 0 at SECS or COUNT, 1 on bad
// arguments.

const PF_MAXP = 32;
const PF_RING = 256;          // certificates kept, by block hash
const PF_CERT = 1024;         // tempo/1's MAX_FRAME_BYTES
const PF_REQ_MS = 10000;
const PF_BMAX = 1024;

var pf_gen: [u8; 32];
var pf_anygen: u64;
var pf_net: u64;
var pf_fk: [u8; 4096];
var pf_pa: [u8; 4096];
@capacity(PF_MAXP, drop) var pf_np: u64;
var pf_pkey: [u8; 2048];      // PF_MAXP * 64
var pf_pip: [u64; PF_MAXP];
var pf_pport: [u64; PF_MAXP];
var pf_cur: u64;

var pf_c: u64;
var pf_fd: u64;
var pf_tempo: u64;            // the peer offers tempo/1
var pf_rid: u64;              // the last request id
var pf_last_ping: u64;

var pf_rh: [u8; 8192];        // PF_RING * 32: certified block hashes
var pf_rc: u64;               // PF_RING * PF_CERT: their certificates
var pf_rn: [u64; PF_RING];
var pf_rpos: u64;
var pf_tip: [u8; 32];         // the block of the highest round seen
var pf_tip_ep: u64;
var pf_tip_view: u64;
var pf_have_tip: u64;
var pf_tip_num: u64;          // its number once its header came (0: not yet)
var pf_tip_asked: u64;

var pf_next: u64;
var pf_last: [u8; 32];        // hash of the block before pf_next
var pf_have_last: u64;

var pf_hb: u64;
var pf_hoff: u64;
var pf_hlen: u64;
var pf_hh: u64;
var pf_bb: u64;
var pf_boff: u64;
var pf_blen: u64;
var pf_nb: u64;
var pf_raw: u64;
var pf_msg: u64;
var pf_tmpb: u64;

var pf_n_blocks: u64;
var pf_n_certs: u64;
var pf_n_z: u64;
var pf_n_dial: u64;
var pf_n_drop: u64;
var pf_n_req: u64;
var pf_n_bytes: u64;
var pf_t0: u64;
var pf_tstat: u64;
var pf_secs: u64;
var pf_count: u64;
var pf_batch: u64;
var pf_hx: [u8; 16] = "0123456789abcdef";
var pf_s_tempo: [u8; 8] = "tempo";
var pf_s_stat: [u8; 16] = "p2p: next=";
var pf_s_drop: [u8; 16] = "p2p: drop peer=";
var pf_s_up: [u8; 16] = "p2p: up peer=";
var pf_k_tip: [u8; 8] = "tip";
var pf_k_blocks: [u8; 8] = "blocks";
var pf_k_certs: [u8; 8] = "certs";
var pf_k_z: [u8; 8] = "own";
var pf_k_dial: [u8; 8] = "dials";
var pf_k_drops: [u8; 8] = "drops";
var pf_k_req: [u8; 8] = "reqs";
var pf_k_kb: [u8; 8] = "kB";
var pf_k_ms: [u8; 8] = "ms";
var pf_k_why: [u8; 8] = "why";

fn pf_hex(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        put(pf_hx[load8(a + i) >> 4]);
        put(pf_hx[load8(a + i) & 15]);
        i = i + 1;
    }
    return 0;
}

fn pf_ekv(s: u64, v: u64) -> u64 {
    na_eput(' ');
    na_eputs(s);
    na_eput('=');
    na_enum(v);
    return 0;
}

fn pf_stat() -> u64 {
    na_eputs(bufaddr(pf_s_stat));
    na_enum(pf_next);
    pf_ekv(bufaddr(pf_k_tip), pf_tip_num);
    pf_ekv(bufaddr(pf_k_blocks), pf_n_blocks);
    pf_ekv(bufaddr(pf_k_certs), pf_n_certs);
    pf_ekv(bufaddr(pf_k_z), pf_n_z);
    pf_ekv(bufaddr(pf_k_dial), pf_n_dial);
    pf_ekv(bufaddr(pf_k_drops), pf_n_drop);
    pf_ekv(bufaddr(pf_k_req), pf_n_req);
    pf_ekv(bufaddr(pf_k_kb), pf_n_bytes / 1000);
    pf_ekv(bufaddr(pf_k_ms), sk_now_ms() - pf_t0);
    na_eput(10);
    na_eflush();
    return 0;
}

fn pf_cp(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i + 8 <= n fuel 1099511627776 {
        store64(d + i, load64(s + i));
        i = i + 8;
    }
    while i < n fuel 8 {
        store8(d + i, load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn pf_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn pf_nib(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    if c >= 'A' && c <= 'F' {
        return c - 'A' + 10;
    }
    return 16;
}

// PEERS -> pf_pkey / pf_pip / pf_pport; 1 when malformed.
fn pf_peers(s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n && pf_np < PF_MAXP fuel 33 {
        if i + 8 + 128 + 1 > n {
            return 1;
        }
        i = i + 8;
        let k = 0;
        while k < 64 fuel 64 {
            let h = pf_nib(load8(s + i));
            let l = pf_nib(load8(s + i + 1));
            if h > 15 || l > 15 {
                return 1;
            }
            store8(bufaddr(pf_pkey) + pf_np * 64 + k, h * 16 + l);
            i = i + 2;
            k = k + 1;
        }
        if load8(s + i) != '@' {
            return 1;
        }
        i = i + 1;
        let ip = 0;
        let oct = 0;
        let v = 0;
        while i < n && load8(s + i) != ':' fuel 16 {
            let ch = load8(s + i);
            if ch == '.' {
                ip = (ip << 8) | v;
                v = 0;
                oct = oct + 1;
            } else {
                v = v * 10 + ch - '0';
            }
            i = i + 1;
        }
        ip = (ip << 8) | v;
        if oct != 3 || i >= n {
            return 1;
        }
        i = i + 1;
        let port = 0;
        while i < n && load8(s + i) != ',' fuel 8 {
            port = port * 10 + load8(s + i) - '0';
            i = i + 1;
        }
        i = i + 1;
        pf_pip[pf_np] = ip;
        pf_pport[pf_np] = port;
        pf_np = pf_np + 1;
    }
    return 0;
}

fn pf_forks() -> u64 {
    fi_reset();
    let n = argv(3, pf_fk, 0, 4095);
    if n == 1 && pf_fk[0] == '-' {
        return 0;
    }
    let i = 0;
    while i < n fuel 4096 {
        let kind = pf_fk[i];
        i = i + 1;
        let v = 0;
        while i < n && pf_fk[i] != ',' fuel 32 {
            v = v * 10 + pf_fk[i] - 48;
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

fn pf_tmp() -> u64 {
    if pf_tmpb == 0 {
        pf_tmpb = arena_alloc(65536);
    }
    return pf_tmpb;
}

fn pf_close() -> u64 {
    if pf_fd != U64_ALL {
        sys_close(pf_fd);
    }
    pf_fd = U64_ALL;
    return 0;
}

fn pf_drop(why: u64) -> u64 {
    na_eputs(bufaddr(pf_s_drop));
    na_enum(pf_cur);
    pf_ekv(bufaddr(pf_k_why), why);
    na_eput(10);
    na_eflush();
    pf_n_drop = pf_n_drop + 1;
    pf_close();
    pf_cur = (pf_cur + 1) % pf_np;
    return 0;
}

// LEB128 (commonware's varint) at pf_vp, which advances.
var pf_vp: u64;
fn pf_varint(e: u64) -> u64 {
    let v = 0;
    let sh = 0;
    while pf_vp < e && sh < 64 fuel 10 {
        let b = load8(pf_vp);
        pf_vp = pf_vp + 1;
        v = v | ((b & 127) << sh);
        if b < 128 {
            return v;
        }
        sh = sh + 7;
    }
    pf_vp = e + 1;
    return 0;
}

// NewFinalization: kept by block hash; the highest round is the tip.
fn pf_cert(m: u64, n: u64) -> u64 {
    if n > PF_CERT || n < 40 {
        return 1;
    }
    pf_vp = m;
    let ep = pf_varint(m + n);
    let view = pf_varint(m + n);
    pf_varint(m + n);
    if pf_vp + 32 > m + n {
        return 1;
    }
    let h = pf_vp;
    pf_n_certs = pf_n_certs + 1;
    let k = pf_rpos % PF_RING;
    pf_cp(bufaddr(pf_rh) + k * 32, h, 32);
    pf_cp(pf_rc + k * PF_CERT, m, n);
    pf_rn[k] = n;
    pf_rpos = pf_rpos + 1;
    if pf_have_tip == 0 || ep > pf_tip_ep || (ep == pf_tip_ep && view > pf_tip_view) {
        pf_cp(bufaddr(pf_tip), h, 32);
        pf_tip_ep = ep;
        pf_tip_view = view;
        pf_have_tip = 1;
        pf_tip_asked = 0;
    }
    return 0;
}

// the ring slot + 1 of a certificate for this block hash, else 0
fn pf_find(h: u64) -> u64 {
    let k = 0;
    while k < PF_RING fuel PF_RING {
        if pf_rn[k] != 0 && pf_eq(bufaddr(pf_rh) + k * 32, h, 32) == 1 {
            return k + 1;
        }
        k = k + 1;
    }
    return 0;
}

var pf_empty: [u8; 64];
// [request id, []]
fn pf_empty_reply(id: u64) -> u64 {
    if rlp_list(dp_msg, dp_msg + dp_n) != 0 || rlp_u64(rd_off, rd_end) != 0 {
        return 1;
    }
    let rid = rd_val;
    let b = bufaddr(pf_empty);
    let k = rlp_put_u64(b + 2, rid);
    store8(b + 2 + k, 0xc0);
    store8(b + 1, 0xc0 + k + 1);
    return dp_send(pf_c, pf_fd, id, b + 1, k + 2);
}

var pf_pong: [u8; 8];
// a message that is not a reply waited for
fn pf_other(id: u64) -> u64 {
    if id == 2 {
        pf_pong[0] = 0xc0;
        return dp_send(pf_c, pf_fd, 3, bufaddr(pf_pong), 1);
    }
    if id == DP_NEW_FIN {
        pf_cert(dp_msg, dp_n);
        return 0;
    }
    if id == 0x13 {
        return pf_empty_reply(0x14);
    }
    if id == 0x15 {
        return pf_empty_reply(0x16);
    }
    if id == 0x19 {
        return pf_empty_reply(0x1a);
    }
    if id == 0x1f {
        return pf_empty_reply(0x20);
    }
    return 0;
}

// The peer's Status (other messages before it handled): 0 when read.
fn pf_status_in() -> u64 {
    let got = 0;
    while got == 0 fuel 64 {
        if dp_recv(pf_c, pf_fd, 10000) != 0 || dp_id == 1 {
            return 1;
        }
        if dp_id == 0x10 {
            got = 1;
        } else {
            pf_other(dp_id);
        }
    }
    if dp_read_status(dp_msg, dp_n) != 0 {
        return 1;
    }
    return 0;
}

// Dial peer i: handshake, Hello, Status. 0 when live.
fn pf_dial(i: u64, keys: u64) -> u64 {
    pf_n_dial = pf_n_dial + 1;
    pf_fd = sk_connect(pf_pip[i], pf_pport[i]);
    if pf_fd == U64_ALL {
        return 1;
    }
    sk_random(keys, 512);
    store8(keys, load8(keys) & 127);
    store8(keys + 32, load8(keys + 32) & 127);
    store8(keys + 96, load8(keys + 96) & 127);
    pf_c = rx_new(keys, bufaddr(pf_pkey) + i * 64);
    rx_set_eph(pf_c, keys + 32, keys + 64);
    if dp_dial(pf_c, pf_fd, keys + 96) != 0 {
        return 2;
    }
    let b = pf_tmp();
    let n = dp_hello_tempo(b, pf_c + RX_PUB);
    if dp_send(pf_c, pf_fd, 0, b, n) != 0 {
        return 3;
    }
    if dp_recv(pf_c, pf_fd, 10000) != 0 || dp_id != 0 {
        return 4;
    }
    if dp_read_hello(dp_msg, dp_n) != 0 || dp_has68 == 0 {
        return 5;
    }
    pf_tempo = dp_has_tempo;
    if dp_pver >= 5 {
        store64(pf_c + RX_SNAPPY, 1);
    }
    let now = sk_now_ms();
    // GENESISHEX "-": the first peer's genesis is taken (its Status read
    // before ours is sent); the follower checks block 0 against the alloc
    let early = pf_anygen;
    if early == 1 {
        if pf_status_in() != 0 {
            return 7;
        }
        pf_cp(bufaddr(pf_gen), dp_sgen, 32);
        pf_anygen = 0;
    }
    let fh = fi_compute(bufaddr(pf_gen), 0, 0, now / 1000);
    let fnx = fi_next;
    n = dp_status(b, pf_net, bufaddr(pf_gen), bufaddr(pf_gen), fh, fnx);
    if dp_send(pf_c, pf_fd, 0x10, b, n) != 0 {
        return 6;
    }
    if early == 0 && pf_status_in() != 0 {
        return 7;
    }
    // (dp_sgen points into the receive buffer, which our send reused)
    if (early == 0 && pf_eq(dp_sgen, bufaddr(pf_gen), 32) == 0) || dp_snet != pf_net {
        return 9;
    }
    if fi_validate(bufaddr(pf_gen), 0, 0, now / 1000, dp_fhash, dp_fnext) != 0 {
        return 10;
    }
    pf_last_ping = now;
    na_eputs(bufaddr(pf_s_up));
    na_enum(i);
    pf_ekv(bufaddr(pf_s_tempo), pf_tempo);
    na_eput(10);
    na_eflush();
    return 0;
}

// Pump the session for up to ms. With want != 0, return 0 once a reply
// with that id and request id pf_rid came (copied to pf_msg; pf_mp..pf_me
// is its list after the request id), else 1 at the deadline; > 1 on a
// failure.
var pf_mp: u64;
var pf_me: u64;
fn pf_pump(want: u64, ms: u64) -> u64 {
    let end = sk_now_ms() + ms;
    while sk_now_ms() < end fuel 1099511627776 {
        let now = sk_now_ms();
        if now >= pf_last_ping + 15000 {
            pf_pong[0] = 0xc0;
            if dp_send(pf_c, pf_fd, 2, bufaddr(pf_pong), 1) != 0 {
                return 2;
            }
            pf_last_ping = now;
        }
        let w = end - now;
        if w > 1000 {
            w = 1000;
        }
        let r = dp_recv(pf_c, pf_fd, w);
        if r == DP_TIMEOUT {
            if want == 0 {
                return 0;
            }
        } else if r != 0 {
            return 3;
        } else if dp_id == 1 {
            return 4;
        } else if want != 0 && dp_id == want {
            pf_n_bytes = pf_n_bytes + dp_n;
            if rlp_list(dp_msg, dp_msg + dp_n) != 0 || rlp_u64(rd_off, rd_end) != 0 {
                return 5;
            }
            if rd_val == pf_rid {
                let q = rd_end - dp_msg;
                let n = dp_n;
                pf_cp(pf_msg, dp_msg, n);
                if rlp_list(pf_msg + q, pf_msg + n) != 0 {
                    return 5;
                }
                pf_mp = rd_off;
                pf_me = rd_end;
                return 0;
            }
        } else {
            if pf_other(dp_id) != 0 {
                return 6;
            }
        }
    }
    if want == 0 {
        return 0;
    }
    return 1;
}

// GetBlockHeaders [rid, [origin, amount, 0, 0]]: origin the 32-byte hash
// at oh, or (oh 0) the number on.
var pf_rq: [u8; 256];
fn pf_get_headers(oh: u64, on: u64, amount: u64) -> u64 {
    pf_rid = pf_rid + 1;
    pf_n_req = pf_n_req + 1;
    let b = bufaddr(pf_rq);
    let q = b + 8;
    let p = q;
    if oh != 0 {
        p = p + rlp_put_bytes(p, oh, 32);
    } else {
        p = p + rlp_put_u64(p, on);
    }
    p = p + rlp_put_u64(p, amount);
    p = p + rlp_put_u64(p, 0);
    p = p + rlp_put_u64(p, 0);
    let inner = p - q;
    let o = b + 96;
    let k = rlp_put_u64(o, pf_rid);
    let ih = rlp_put_hdr(o + k, 0xc0, inner);
    pf_cp(o + k + ih, q, inner);
    let all = k + ih + inner;
    let x = b + 176;
    let xh = rlp_put_hdr(x, 0xc0, all);
    pf_cp(x + xh, o, all);
    if dp_send(pf_c, pf_fd, 0x13, x, xh + all) != 0 {
        return 2;
    }
    return pf_pump(0x14, PF_REQ_MS);
}

// The header item at p..e: its hash to out, number to pf_hnum, parent
// hash's address to pf_hpar. Tempo's header is [general gas limit, shared
// gas limit, timestamp millis part, [the Ethereum header], ...].
var pf_hnum: u64;
var pf_hpar: u64;
fn pf_header(p: u64, e: u64, out: u64) -> u64 {
    if rlp_list(p, e) != 0 {
        return 1;
    }
    keccak256(p, rd_end - p, out);
    let le = rd_end;
    let q = rd_off;
    let k = 0;
    while k < 3 fuel 3 {
        if rlp_hdr(q, le) != 0 {
            return 1;
        }
        q = rd_end;
        k = k + 1;
    }
    if rlp_list(q, le) != 0 {
        return 1;
    }
    let ie = rd_end;
    q = rd_off;
    if rlp_fixed(q, ie, 32) != 0 {
        return 1;
    }
    pf_hpar = rd_off;
    k = 0;
    while k < 8 fuel 8 {
        if rlp_hdr(q, ie) != 0 {
            return 1;
        }
        q = rd_end;
        k = k + 1;
    }
    if rlp_u64(q, ie) != 0 {
        return 1;
    }
    pf_hnum = rd_val;
    return 0;
}

var pf_th: [u8; 32];
// The tip's number, from its header: 0, 1 (no reply: drop the peer) or 2
// (the peer does not hold it yet).
fn pf_tip_number() -> u64 {
    pf_tip_asked = 1;
    if pf_get_headers(bufaddr(pf_tip), 0, 1) != 0 {
        return 1;
    }
    if pf_mp >= pf_me {
        return 2;
    }
    if pf_header(pf_mp, pf_me, bufaddr(pf_th)) != 0 || pf_eq(bufaddr(pf_th), bufaddr(pf_tip), 32) == 0 {
        return 1;
    }
    pf_tip_num = pf_hnum;
    return 0;
}

// One batch from pf_next up to the tip: 0, or why it failed.
fn pf_batch_run() -> u64 {
    let want = pf_tip_num + 1 - pf_next;
    if want > pf_batch {
        want = pf_batch;
    }
    if pf_get_headers(0, pf_next, want) != 0 {
        return 11;
    }
    let q = pf_mp;
    let e = pf_me;
    let used = 0;
    let n = 0;
    while q < e && n < want fuel 1025 {
        if rlp_list(q, e) != 0 {
            return 12;
        }
        let len = rd_end - q;
        if used + len > 8388608 {
            return 12;
        }
        pf_cp(pf_hb + used, q, len);
        store64(pf_hoff + n * 8, used);
        store64(pf_hlen + n * 8, len);
        q = q + len;
        if pf_header(pf_hb + used, pf_hb + used + len, pf_hh + n * 32) != 0 {
            return 13;
        }
        if pf_hnum != pf_next + n {
            return 14;
        }
        let prev = bufaddr(pf_last);
        if n > 0 {
            prev = pf_hh + (n - 1) * 32;
        }
        if (n > 0 || pf_have_last == 1) && pf_eq(pf_hpar, prev, 32) == 0 {
            return 15;
        }
        used = used + len;
        n = n + 1;
    }
    if n == 0 {
        return 16;
    }
    // bodies, asked again from the first missing one until all came
    pf_nb = 0;
    let bused = 0;
    let tries = 0;
    while pf_nb < n && tries < 16 fuel 64 {
        tries = tries + 1;
        pf_rid = pf_rid + 1;
        pf_n_req = pf_n_req + 1;
        let o = pf_tmp();
        let k = rlp_put_u64(o + 8, pf_rid);
        let m = n - pf_nb;
        let hl = m * 33;
        let lh = rlp_put_hdr_len(hl);
        rlp_put_hdr(o + 8 + k, 0xc0, hl);
        let j = 0;
        while j < m fuel 1025 {
            rlp_put_bytes(o + 8 + k + lh + j * 33, pf_hh + (pf_nb + j) * 32, 32);
            j = j + 1;
        }
        let all = k + lh + hl;
        let ah = rlp_put_hdr_len(all);
        rlp_put_hdr(o + 8 - ah, 0xc0, all);
        if dp_send(pf_c, pf_fd, 0x15, o + 8 - ah, ah + all) != 0 {
            return 17;
        }
        if pf_pump(0x16, PF_REQ_MS) != 0 {
            return 18;
        }
        let bq = pf_mp;
        let be = pf_me;
        let got = 0;
        while bq < be && pf_nb < n fuel 1025 {
            if rlp_list(bq, be) != 0 {
                return 19;
            }
            let bl = rd_end - bq;
            if bused + bl > 67108864 {
                return 19;
            }
            pf_cp(pf_bb + bused, bq, bl);
            store64(pf_boff + pf_nb * 8, bused);
            store64(pf_blen + pf_nb * 8, bl);
            bused = bused + bl;
            bq = bq + bl;
            pf_nb = pf_nb + 1;
            got = got + 1;
        }
        if got == 0 {
            return 20;
        }
    }
    if pf_nb < n {
        return 21;
    }
    let i = 0;
    while i < n fuel 1025 {
        let hp = pf_hb + load64(pf_hoff + i * 8);
        let hl2 = load64(pf_hlen + i * 8);
        let bp = pf_bb + load64(pf_boff + i * 8);
        let bl2 = load64(pf_blen + i * 8);
        rlp_list(bp, bp + bl2);
        let bin = rd_off;
        let binl = rd_end - rd_off;
        let tot = hl2 + binl;
        if tot + 16 > 8388608 {
            return 22;
        }
        let rh = rlp_put_hdr(pf_raw, 0xc0, tot);
        pf_cp(pf_raw + rh, hp, hl2);
        pf_cp(pf_raw + rh + hl2, bin, binl);
        put('B');
        put(' ');
        put_num(pf_next);
        put(' ');
        put('0');
        put('x');
        pf_hex(pf_hh + i * 32, 32);
        put(' ');
        put('0');
        put(10);
        let z = pf_find(pf_hh + i * 32);
        if z != 0 {
            put('Z');
            put(' ');
            pf_hex(pf_rc + (z - 1) * PF_CERT, pf_rn[z - 1]);
            put(10);
            pf_n_z = pf_n_z + 1;
        }
        put('R');
        put(' ');
        put('0');
        put('x');
        pf_hex(pf_raw, rh + tot);
        put(10);
        pf_cp(bufaddr(pf_last), pf_hh + i * 32, 32);
        pf_have_last = 1;
        pf_next = pf_next + 1;
        pf_n_blocks = pf_n_blocks + 1;
        i = i + 1;
        // COUNT: stop at the first certified block from then on, so the
        // follower holds nothing unproven at the end
        if pf_count != 0 && pf_n_blocks >= pf_count && z != 0 {
            flush();
            pf_stat();
            exit(0);
        }
    }
    flush();
    return 0;
}

fn main() -> u64 {
    if argc() < 6 {
        exit(1);
    }
    let gl = argv(1, pf_fk, 0, 4095);
    if gl == 1 && pf_fk[0] == '-' {
        pf_anygen = 1;
    } else {
        na_hex(1, bufaddr(pf_gen));
    }
    pf_net = na_num(2);
    pf_forks();
    pf_next = na_num(4);
    let pn = argv(5, pf_pa, 0, 4095);
    if pf_peers(bufaddr(pf_pa), pn) != 0 || pf_np == 0 {
        exit(1);
    }
    if argc() > 6 {
        pf_secs = na_num(6);
    }
    if argc() > 7 {
        pf_count = na_num(7);
    }
    pf_batch = 256;
    if argc() > 8 {
        pf_batch = na_num(8);
    }
    if pf_batch == 0 || pf_batch > PF_BMAX {
        pf_batch = 256;
    }
    pf_rc = arena_alloc(PF_RING * PF_CERT);
    pf_hb = arena_alloc(8388608);
    pf_hoff = arena_alloc((PF_BMAX + 1) * 8);
    pf_hlen = arena_alloc((PF_BMAX + 1) * 8);
    pf_hh = arena_alloc((PF_BMAX + 1) * 32);
    pf_bb = arena_alloc(67108864);
    pf_boff = arena_alloc((PF_BMAX + 1) * 8);
    pf_blen = arena_alloc((PF_BMAX + 1) * 8);
    pf_raw = arena_alloc(8388608);
    pf_msg = arena_alloc(4194432);
    let keys = arena_alloc(512);
    pf_fd = U64_ALL;
    pf_t0 = sk_now_ms();
    pf_tstat = pf_t0;
    while 1 fuel 1099511627776 {
        let now = sk_now_ms();
        if pf_secs != 0 && now >= pf_t0 + pf_secs * 1000 {
            pf_stat();
            exit(0);
        }
        if now >= pf_tstat + 10000 {
            pf_stat();
            pf_tstat = now;
        }
        if pf_fd == U64_ALL {
            let r = pf_dial(pf_cur, keys);
            if r != 0 {
                pf_drop(100 + r);
                sk_sleep_ms(500);
            }
        } else if pf_have_tip == 1 && pf_tip_asked == 0 {
            let r = pf_tip_number();
            if r == 1 {
                pf_drop(201);
            }
        } else if pf_tip_num != 0 && pf_tip_num >= pf_next {
            let r = pf_batch_run();
            if r != 0 {
                pf_drop(r);
            }
        } else {
            if pf_pump(0, 500) > 1 {
                pf_drop(300);
            }
        }
    }
    return 0;
}
@legacy;
