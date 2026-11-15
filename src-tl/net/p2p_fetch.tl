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
@range(31) var pf_cur: u64;   // < PF_MAXP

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
@range(1024) var pf_batch: u64;  // PF_BMAX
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

// Arithmetic on addresses, lengths, counters and times: each trapped on
// overflow before; each halts there now (rt_fatal(70)).
fn pf_add(a: u64, b: u64) -> u64 {
    let s = wadd(a, b);
    if s >= a {
        return s;
    }
    rt_fatal(70);
    return a;
}

fn pf_inc(v: u64) -> u64 {
    if v < U64_ALL {
        return v + 1;
    }
    rt_fatal(70);
    return v;
}

fn pf_sub(a: u64, b: u64) -> u64 {
    if b <= a {
        return a - b;
    }
    rt_fatal(70);
    return 0;
}

fn pf_mul(a: u64, b: u64) -> u64 {
    if mulhi(a, b) == 0 {
        return wmul(a, b);
    }
    rt_fatal(70);
    return 0;
}

// Calls into files the checker does not prove yet (net/devp2p.tl,
// net/rlpx.tl, net/sock.tl, net/forkid.tl, rlp.tl's writers) and the raw
// leaves of this tool (argv, exit, arena allocation): each is one call.
@trusted("call into net/devp2p.tl: frames and sends message id (n bytes at m) on the session") fn pf_send(id: u64, m: u64, n: u64) -> u64 {
    return dp_send(pf_c, pf_fd, id, m, n);
}

@trusted("call into net/devp2p.tl: the next message of the session into dp_id/dp_msg/dp_n, waiting up to ms") fn pf_recv(ms: u64) -> u64 {
    return dp_recv(pf_c, pf_fd, ms);
}

@trusted("call into net/devp2p.tl: the RLPx handshake of the session, its nonce at rnd") fn pf_handshake(rnd: u64) -> u64 {
    return dp_dial(pf_c, pf_fd, rnd);
}

@trusted("call into net/devp2p.tl: our Hello into b, its length") fn pf_hello(b: u64) -> u64 {
    return dp_hello_tempo(b, pf_c + RX_PUB);
}

@trusted("call into net/devp2p.tl: reads the received Hello") fn pf_read_hello() -> u64 {
    return dp_read_hello(dp_msg, dp_n);
}

@trusted("call into net/devp2p.tl: our Status into b, its length") fn pf_status_msg(b: u64, fh: u64, fnx: u64) -> u64 {
    return dp_status(b, pf_net, bufaddr(pf_gen), bufaddr(pf_gen), fh, fnx);
}

@trusted("call into net/devp2p.tl: reads the received Status") fn pf_read_status() -> u64 {
    return dp_read_status(dp_msg, dp_n);
}

@trusted("call into net/rlpx.tl: a session from our keys (512 bytes at keys) to the peer's 64-byte key at rpub") fn pf_session(keys: u64, rpub: u64) -> u64 {
    let c = rx_new(keys, rpub);
    rx_set_eph(c, keys + 32, keys + 64);
    return c;
}

@trusted("raw store of the rlpx session's snappy flag") fn pf_snappy_on() -> u64 {
    store64(pf_c + RX_SNAPPY, 1);
    return 0;
}

@trusted("call into net/sock.tl: a TCP connection, its fd or U64_ALL") fn pf_connect(ip: u64, port: u64) -> u64 {
    return sk_connect(ip, port);
}

@trusted("call into net/sock.tl: n random bytes at b") fn pf_random(b: u64, n: u64) -> u64 {
    return sk_random(b, n);
}

@trusted("call into net/sock.tl: sleeps ms") fn pf_sleep(ms: u64) -> u64 {
    return sk_sleep_ms(ms);
}

@trusted("call into net/forkid.tl: a fork at time v") fn pf_fork_time(v: u64) -> u64 {
    return fi_add_time(v);
}

@trusted("call into net/forkid.tl: a fork at block v") fn pf_fork_block(v: u64) -> u64 {
    return fi_add_block(v);
}

@trusted("call into net/forkid.tl: our fork hash at time secs (fi_next its next fork)") fn pf_fork_hash(secs: u64) -> u64 {
    return fi_compute(bufaddr(pf_gen), 0, 0, secs);
}

@trusted("call into net/forkid.tl: checks the peer's fork id") fn pf_fork_check(secs: u64) -> u64 {
    return fi_validate(bufaddr(pf_gen), 0, 0, secs, dp_fhash, dp_fnext);
}

@trusted("call into rlp.tl's writer: v at out, its length") fn pf_put_u64(out: u64, v: u64) -> u64 {
    return rlp_put_u64(out, v);
}

@trusted("call into rlp.tl's writer: the string of n bytes at src at out, its length") fn pf_put_bytes(out: u64, src: u64, n: u64) -> u64 {
    return rlp_put_bytes(out, src, n);
}

@trusted("call into rlp.tl's writer: a header for len bytes at out, its length") fn pf_put_hdr(out: u64, base: u64, len: u64) -> u64 {
    return rlp_put_hdr(out, base, len);
}

@trusted("call into rlp.tl's writer: the length of a header for len bytes") fn pf_put_hdr_len(len: u64) -> u64 {
    return rlp_put_hdr_len(len);
}

@trusted("argv: copies argument i into pf_fk[0..4095), its length") fn pf_arg_fk(i: u64) -> u64 {
    return argv(i, pf_fk, 0, 4095);
}

@trusted("argv: copies argument i into pf_pa[0..4095), its length") fn pf_arg_pa(i: u64) -> u64 {
    return argv(i, pf_pa, 0, 4095);
}

@trusted("exits the process with code") fn pf_exit(code: u64) -> u64 {
    exit(code);
    return 0;
}

@trusted("arena allocation of n bytes for this tool's buffers") fn pf_alloc(n: u64) -> u64 {
    return arena_alloc(n);
}

fn pf_hex(a: u64, n: u64) -> u64 {
    if n > 1099511627776 {
        // the old loop's fuel ran out
        rt_fatal(70);
        return 0;
    }
    let i = 0;
    while i < n fuel 1099511627776 {
        let c = mem_ld8(a, n, i);
        put(pf_hx[(c >> 4) & 15]);
        put(pf_hx[c & 15]);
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
    pf_ekv(bufaddr(pf_k_ms), pf_sub(sk_now_ms(), pf_t0));
    na_eput(10);
    na_eflush();
    return 0;
}

fn pf_cp(d: u64, s: u64, n: u64) -> u64 {
    let w = n / 8;
    if w > 1099511627776 {
        // the old loop's fuel ran out
        rt_fatal(70);
        return 0;
    }
    let i = 0;
    while i < w fuel 1099511627776 {
        mem_st64(d, w, i, mem_ld64(s, w, i));
        i = i + 1;
    }
    let r = n & 7;
    let td = pf_add(d, w * 8);
    let ts = pf_add(s, w * 8);
    let j = 0;
    while j < r fuel 8 {
        mem_st8(td, r, j, mem_ld8(ts, r, j) & 255);
        j = j + 1;
    }
    return 0;
}

// 1 when the 32 bytes at a and b are equal
fn pf_eq(a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        if mem_ld8(a, 32, i) != mem_ld8(b, 32, i) {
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

// Byte i of PEERS (pf_pa): pf_peers reads only below its length, < 4096.
fn pf_pc(i: u64) -> u64 {
    if i < 4096 {
        return pf_pa[i];
    }
    rt_fatal(70);
    return 0;
}

// PEERS (n bytes in pf_pa) -> pf_pkey / pf_pip / pf_pport; 1 when malformed.
fn pf_peers(n: u64) -> u64 {
    let i = 0;
    let c = 0;
    while c < PF_MAXP fuel PF_MAXP {
        let np = pf_np;
        if i >= n || np >= PF_MAXP {
            return 0;
        }
        if pf_add(i, 8 + 128 + 1) > n {
            return 1;
        }
        i = i + 8;
        let k = 0;
        while k < 64 fuel 64 {
            let h = pf_nib(pf_pc(i));
            let l = pf_nib(pf_pc(pf_inc(i)));
            if h <= 15 && l <= 15 {
                pf_pkey[np * 64 + k] = h * 16 + l;
            } else {
                return 1;
            }
            i = pf_add(i, 2);
            k = k + 1;
        }
        if pf_pc(i) != '@' {
            return 1;
        }
        i = pf_inc(i);
        let ip = 0;
        let oct = 0;
        let v = 0;
        let s = 0;
        while s < 16 fuel 16 {
            if i >= n || pf_pc(i) == ':' {
                break;
            }
            let ch = pf_pc(i);
            if ch == '.' {
                ip = (ip << 8) | v;
                v = 0;
                oct = pf_inc(oct);
            } else {
                v = pf_sub(pf_add(pf_mul(v, 10), ch), '0');
            }
            i = pf_inc(i);
            s = s + 1;
        }
        if s == 16 && i < n && pf_pc(i) != ':' {
            // the old loop's fuel ran out
            rt_fatal(70);
        }
        ip = (ip << 8) | v;
        if oct != 3 || i >= n {
            return 1;
        }
        i = pf_inc(i);
        let port = 0;
        s = 0;
        while s < 8 fuel 8 {
            if i >= n || pf_pc(i) == ',' {
                break;
            }
            port = pf_sub(pf_add(pf_mul(port, 10), pf_pc(i)), '0');
            i = pf_inc(i);
            s = s + 1;
        }
        if s == 8 && i < n && pf_pc(i) != ',' {
            // the old loop's fuel ran out
            rt_fatal(70);
        }
        i = pf_inc(i);
        pf_pip[np] = ip;
        pf_pport[np] = port;
        pf_np = np + 1;
        c = c + 1;
    }
    return 0;
}

fn pf_forks() -> u64 {
    fi_reset();
    let n = pf_arg_fk(3);
    if n > 4095 {
        rt_fatal(70);
        return 0;
    }
    if n == 1 && pf_fk[0] == '-' {
        return 0;
    }
    let i = 0;
    let c = 0;
    while c < 4096 fuel 4096 {
        if i >= n {
            return 0;
        }
        let kind = pf_fk[i];
        i = i + 1;
        let v = 0;
        let s = 0;
        while s < 32 fuel 32 {
            if i >= n || pf_fk[i] == ',' {
                break;
            }
            v = pf_sub(pf_add(pf_mul(v, 10), pf_fk[i]), 48);
            i = i + 1;
            s = s + 1;
        }
        if s == 32 && i < n && pf_fk[i] != ',' {
            // the old loop's fuel ran out
            rt_fatal(70);
        }
        i = pf_inc(i);
        if kind == 't' {
            pf_fork_time(v);
        } else {
            pf_fork_block(v);
        }
        c = c + 1;
    }
    if i < n {
        // the old loop's fuel ran out
        rt_fatal(70);
    }
    return 0;
}

@trusted("arena allocation of the 64 KiB scratch buffer on first use") fn pf_tmp() -> u64 {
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
    pf_n_drop = pf_inc(pf_n_drop);
    pf_close();
    let np = pf_np;
    if np != 0 {
        pf_cur = pf_inc(pf_cur) % np;
    } else {
        // the old % divided by zero
        rt_fatal(70);
    }
    return 0;
}

// LEB128 (commonware's varint) at offset pf_vo of the n bytes at m, which
// advances (to n + 1 when it runs out).
var pf_vo: u64;
fn pf_varint(m: u64, n: u64) -> u64 {
    let v = 0;
    let c = 0;
    while c < 10 fuel 10 {
        let o = pf_vo;
        if o >= n {
            pf_vo = pf_inc(n);
            return 0;
        }
        let b = mem_ld8(m, n, o) & 255;
        pf_vo = o + 1;
        v = v | ((b & 127) << (c * 7));
        if b < 128 {
            return v;
        }
        c = c + 1;
    }
    pf_vo = pf_inc(n);
    return 0;
}

// NewFinalization: kept by block hash; the highest round is the tip.
fn pf_cert(m: u64, n: u64) -> u64 {
    if n > PF_CERT || n < 40 {
        return 1;
    }
    pf_vo = 0;
    let ep = pf_varint(m, n);
    let view = pf_varint(m, n);
    pf_varint(m, n);
    let vo = pf_vo;
    if vo >= n || n - vo < 32 {
        return 1;
    }
    let h = pf_add(m, vo);
    pf_n_certs = pf_inc(pf_n_certs);
    let k = pf_rpos % PF_RING;
    pf_cp(mem_at(bufaddr(pf_rh), 8192, k * 32), h, 32);
    pf_cp(mem_at(pf_rc, PF_RING * PF_CERT, k * PF_CERT), m, n);
    pf_rn[k] = n;
    pf_rpos = pf_inc(pf_rpos);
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
        if pf_rn[k] != 0 && pf_eq(mem_at(bufaddr(pf_rh), 8192, k * 32), h) == 1 {
            return k + 1;
        }
        k = k + 1;
    }
    return 0;
}

var pf_empty: [u8; 64];
// [request id, []]
fn pf_empty_reply(id: u64) -> u64 {
    if rlp_list(dp_msg, pf_add(dp_msg, dp_n)) != 0 || rlp_u64(rd_off, rd_end) != 0 {
        return 1;
    }
    let rid = rd_val;
    let b = bufaddr(pf_empty);
    let k = pf_put_u64(mem_at(b, 64, 2), rid);
    if k > 9 {
        // an RLP u64 is at most 9 bytes
        rt_fatal(70);
        return 1;
    }
    pf_empty[2 + k] = 0xc0;
    pf_empty[1] = 0xc0 + k + 1;
    return pf_send(id, mem_at(b, 64, 1), k + 2);
}

var pf_pong: [u8; 8];
// a message that is not a reply waited for
fn pf_other(id: u64) -> u64 {
    if id == 2 {
        pf_pong[0] = 0xc0;
        return pf_send(3, bufaddr(pf_pong), 1);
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
    let c = 0;
    while c < 64 fuel 64 {
        if pf_recv(10000) != 0 || dp_id == 1 {
            return 1;
        }
        if dp_id == 0x10 {
            if pf_read_status() != 0 {
                return 1;
            }
            return 0;
        }
        pf_other(dp_id);
        c = c + 1;
    }
    // the old loop's fuel ran out
    rt_fatal(70);
    return 1;
}

// Dial peer i: handshake, Hello, Status. 0 when live.
@pre(i < PF_MAXP) fn pf_dial(i: u64, keys: u64) -> u64 {
    pf_n_dial = pf_inc(pf_n_dial);
    pf_fd = pf_connect(pf_pip[i], pf_pport[i]);
    if pf_fd == U64_ALL {
        return 1;
    }
    pf_random(keys, 512);
    mem_st8(keys, 512, 0, mem_ld8(keys, 512, 0) & 127);
    mem_st8(keys, 512, 32, mem_ld8(keys, 512, 32) & 127);
    mem_st8(keys, 512, 96, mem_ld8(keys, 512, 96) & 127);
    pf_c = pf_session(keys, mem_at(bufaddr(pf_pkey), 2048, i * 64));
    if pf_handshake(mem_at(keys, 512, 96)) != 0 {
        return 2;
    }
    let b = pf_tmp();
    let n = pf_hello(b);
    if pf_send(0, b, n) != 0 {
        return 3;
    }
    if pf_recv(10000) != 0 || dp_id != 0 {
        return 4;
    }
    if pf_read_hello() != 0 || dp_has68 == 0 {
        return 5;
    }
    pf_tempo = dp_has_tempo;
    if dp_pver >= 5 {
        pf_snappy_on();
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
    let fh = pf_fork_hash(now / 1000);
    let fnx = fi_next;
    n = pf_status_msg(b, fh, fnx);
    if pf_send(0x10, b, n) != 0 {
        return 6;
    }
    if early == 0 && pf_status_in() != 0 {
        return 7;
    }
    // (dp_sgen points into the receive buffer, which our send reused)
    if (early == 0 && pf_eq(dp_sgen, bufaddr(pf_gen)) == 0) || dp_snet != pf_net {
        return 9;
    }
    if pf_fork_check(now / 1000) != 0 {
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
    let end = pf_add(sk_now_ms(), ms);
    let it = 0;
    while it < 1099511627776 fuel 1099511627776 {
        if sk_now_ms() >= end {
            if want == 0 {
                return 0;
            }
            return 1;
        }
        let now = sk_now_ms();
        if now >= pf_add(pf_last_ping, 15000) {
            pf_pong[0] = 0xc0;
            if pf_send(2, bufaddr(pf_pong), 1) != 0 {
                return 2;
            }
            pf_last_ping = now;
        }
        let w = pf_sub(end, now);
        if w > 1000 {
            w = 1000;
        }
        let r = pf_recv(w);
        if r == DP_TIMEOUT {
            if want == 0 {
                return 0;
            }
        } else if r != 0 {
            return 3;
        } else if dp_id == 1 {
            return 4;
        } else if want != 0 && dp_id == want {
            pf_n_bytes = pf_add(pf_n_bytes, dp_n);
            if rlp_list(dp_msg, pf_add(dp_msg, dp_n)) != 0 || rlp_u64(rd_off, rd_end) != 0 {
                return 5;
            }
            if rd_val == pf_rid {
                let q = pf_sub(rd_end, dp_msg);
                let n = dp_n;
                pf_cp(pf_msg, dp_msg, n);
                if rlp_list(pf_add(pf_msg, q), pf_add(pf_msg, n)) != 0 {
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
        it = it + 1;
    }
    // the old loop's fuel ran out
    rt_fatal(70);
    return 1;
}

// GetBlockHeaders [rid, [origin, amount, 0, 0]]: origin the 32-byte hash
// at oh, or (oh 0) the number on.
var pf_rq: [u8; 256];
fn pf_get_headers(oh: u64, on: u64, amount: u64) -> u64 {
    pf_rid = pf_inc(pf_rid);
    pf_n_req = pf_inc(pf_n_req);
    let b = bufaddr(pf_rq);
    let q = mem_at(b, 256, 8);
    let p = q;
    if oh != 0 {
        p = pf_add(p, pf_put_bytes(p, oh, 32));
    } else {
        p = pf_add(p, pf_put_u64(p, on));
    }
    p = pf_add(p, pf_put_u64(p, amount));
    p = pf_add(p, pf_put_u64(p, 0));
    p = pf_add(p, pf_put_u64(p, 0));
    let inner = pf_sub(p, q);
    let o = mem_at(b, 256, 96);
    let k = pf_put_u64(o, pf_rid);
    let ih = pf_put_hdr(pf_add(o, k), 0xc0, inner);
    pf_cp(pf_add(pf_add(o, k), ih), q, inner);
    let all = pf_add(pf_add(k, ih), inner);
    let x = mem_at(b, 256, 176);
    let xh = pf_put_hdr(x, 0xc0, all);
    pf_cp(pf_add(x, xh), o, all);
    if pf_send(0x13, x, pf_add(xh, all)) != 0 {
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
    keccak256(p, pf_sub(rd_end, p), out);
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
    if pf_header(pf_mp, pf_me, bufaddr(pf_th)) != 0 || pf_eq(bufaddr(pf_th), bufaddr(pf_tip)) == 0 {
        return 1;
    }
    pf_tip_num = pf_hnum;
    return 0;
}

// One batch from pf_next up to the tip: 0, or why it failed.
fn pf_batch_run() -> u64 {
    let bt = pf_batch;
    let d = pf_sub(pf_inc(pf_tip_num), pf_next);
    let want = bt;
    if d < bt {
        want = d;
    }
    if want > PF_BMAX {
        // pf_batch is at most PF_BMAX
        rt_fatal(70);
        return 0;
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
        let len = pf_sub(rd_end, q);
        if pf_add(used, len) > 8388608 {
            return 12;
        }
        let hp = pf_add(pf_hb, used);
        pf_cp(hp, q, len);
        mem_st64(pf_hoff, PF_BMAX + 1, n, used);
        mem_st64(pf_hlen, PF_BMAX + 1, n, len);
        q = pf_add(q, len);
        let hh = mem_at(pf_hh, (PF_BMAX + 1) * 32, n * 32);
        if pf_header(hp, pf_add(hp, len), hh) != 0 {
            return 13;
        }
        if pf_hnum != pf_add(pf_next, n) {
            return 14;
        }
        let prev = bufaddr(pf_last);
        if n > 0 {
            prev = mem_at(pf_hh, (PF_BMAX + 1) * 32, (n - 1) * 32);
        }
        if (n > 0 || pf_have_last == 1) && pf_eq(pf_hpar, prev) == 0 {
            return 15;
        }
        used = pf_add(used, len);
        n = n + 1;
    }
    if n == 0 {
        return 16;
    }
    if n > PF_BMAX {
        // the loop stopped at want <= PF_BMAX
        rt_fatal(70);
        return 0;
    }
    // bodies, asked again from the first missing one until all came
    let nb = 0;
    pf_nb = 0;
    let bused = 0;
    let tries = 0;
    while nb < n && tries < 16 fuel 64 {
        tries = tries + 1;
        pf_rid = pf_inc(pf_rid);
        pf_n_req = pf_inc(pf_n_req);
        let o = pf_tmp();
        let o8 = mem_at(o, 65536, 8);
        let k = pf_put_u64(o8, pf_rid);
        let m = n - nb;
        let hl = m * 33;
        let lh = pf_put_hdr_len(hl);
        pf_put_hdr(pf_add(o8, k), 0xc0, hl);
        let lb = pf_add(pf_add(o8, k), lh);
        let j = 0;
        while j < m fuel 1025 {
            pf_put_bytes(pf_add(lb, j * 33), pf_add(pf_hh, (nb + j) * 32), 32);
            j = j + 1;
        }
        let all = pf_add(pf_add(k, lh), hl);
        let ah = pf_put_hdr_len(all);
        let ob = pf_sub(o8, ah);
        pf_put_hdr(ob, 0xc0, all);
        if pf_send(0x15, ob, pf_add(ah, all)) != 0 {
            return 17;
        }
        if pf_pump(0x16, PF_REQ_MS) != 0 {
            return 18;
        }
        let bq = pf_mp;
        let be = pf_me;
        let got = 0;
        while bq < be && nb < n fuel 1025 {
            if rlp_list(bq, be) != 0 {
                return 19;
            }
            let bl = pf_sub(rd_end, bq);
            if pf_add(bused, bl) > 67108864 {
                return 19;
            }
            pf_cp(pf_add(pf_bb, bused), bq, bl);
            mem_st64(pf_boff, PF_BMAX + 1, nb, bused);
            mem_st64(pf_blen, PF_BMAX + 1, nb, bl);
            bused = pf_add(bused, bl);
            bq = pf_add(bq, bl);
            nb = nb + 1;
            pf_nb = nb;
            got = 1;
        }
        if got == 0 {
            return 20;
        }
    }
    if nb < n {
        return 21;
    }
    let i = 0;
    while i < n fuel 1025 {
        let hp = pf_add(pf_hb, mem_ld64(pf_hoff, PF_BMAX + 1, i));
        let hl2 = mem_ld64(pf_hlen, PF_BMAX + 1, i);
        let bp = pf_add(pf_bb, mem_ld64(pf_boff, PF_BMAX + 1, i));
        let bl2 = mem_ld64(pf_blen, PF_BMAX + 1, i);
        rlp_list(bp, pf_add(bp, bl2));
        let bin = rd_off;
        let binl = pf_sub(rd_end, rd_off);
        let tot = pf_add(hl2, binl);
        if pf_add(tot, 16) > 8388608 {
            return 22;
        }
        let rh = pf_put_hdr(pf_raw, 0xc0, tot);
        pf_cp(pf_add(pf_raw, rh), hp, hl2);
        pf_cp(pf_add(pf_add(pf_raw, rh), hl2), bin, binl);
        let hh = mem_at(pf_hh, (PF_BMAX + 1) * 32, i * 32);
        put('B');
        put(' ');
        put_num(pf_next);
        put(' ');
        put('0');
        put('x');
        pf_hex(hh, 32);
        put(' ');
        put('0');
        put(10);
        let z = pf_find(hh);
        if z > PF_RING {
            // pf_find answers a ring slot + 1
            rt_fatal(70);
            return 0;
        }
        if z != 0 {
            put('Z');
            put(' ');
            pf_hex(mem_at(pf_rc, PF_RING * PF_CERT, (z - 1) * PF_CERT), pf_rn[z - 1]);
            put(10);
            pf_n_z = pf_inc(pf_n_z);
        }
        put('R');
        put(' ');
        put('0');
        put('x');
        pf_hex(pf_raw, pf_add(rh, tot));
        put(10);
        pf_cp(bufaddr(pf_last), hh, 32);
        pf_have_last = 1;
        pf_next = pf_inc(pf_next);
        pf_n_blocks = pf_inc(pf_n_blocks);
        i = i + 1;
        // COUNT: stop at the first certified block from then on, so the
        // follower holds nothing unproven at the end
        if pf_count != 0 && pf_n_blocks >= pf_count && z != 0 {
            flush();
            pf_stat();
            pf_exit(0);
        }
    }
    flush();
    return 0;
}

fn main() -> u64 {
    if argc() < 6 {
        pf_exit(1);
    }
    let gl = pf_arg_fk(1);
    if gl == 1 && pf_fk[0] == '-' {
        pf_anygen = 1;
    } else {
        na_hex(1, bufaddr(pf_gen));
    }
    pf_net = na_num(2);
    pf_forks();
    pf_next = na_num(4);
    let pn = pf_arg_pa(5);
    if pn > 4095 {
        rt_fatal(70);
    }
    if pf_peers(pn) != 0 || pf_np == 0 {
        pf_exit(1);
    }
    if argc() > 6 {
        pf_secs = na_num(6);
    }
    if argc() > 7 {
        pf_count = na_num(7);
    }
    let bt = 256;
    if argc() > 8 {
        bt = na_num(8);
    }
    if bt >= 1 && bt <= PF_BMAX {
        pf_batch = bt;
    } else {
        pf_batch = 256;
    }
    pf_rc = pf_alloc(PF_RING * PF_CERT);
    pf_hb = pf_alloc(8388608);
    pf_hoff = pf_alloc((PF_BMAX + 1) * 8);
    pf_hlen = pf_alloc((PF_BMAX + 1) * 8);
    pf_hh = pf_alloc((PF_BMAX + 1) * 32);
    pf_bb = pf_alloc(67108864);
    pf_boff = pf_alloc((PF_BMAX + 1) * 8);
    pf_blen = pf_alloc((PF_BMAX + 1) * 8);
    pf_raw = pf_alloc(8388608);
    pf_msg = pf_alloc(4194432);
    let keys = pf_alloc(512);
    pf_fd = U64_ALL;
    pf_t0 = sk_now_ms();
    pf_tstat = pf_t0;
    let it = 0;
    while it < 1099511627776 fuel 1099511627776 {
        let now = sk_now_ms();
        if pf_secs != 0 && now >= pf_add(pf_t0, pf_mul(pf_secs, 1000)) {
            pf_stat();
            pf_exit(0);
        }
        if now >= pf_add(pf_tstat, 10000) {
            pf_stat();
            pf_tstat = now;
        }
        if pf_fd == U64_ALL {
            let r = pf_dial(pf_cur, keys);
            if r != 0 {
                pf_drop(pf_add(100, r));
                pf_sleep(500);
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
        it = it + 1;
    }
    // the old loop's fuel ran out
    rt_fatal(70);
    return 0;
}
