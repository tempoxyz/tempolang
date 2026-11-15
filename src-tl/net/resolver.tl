// Tempo's block resolver: commonware-resolver 2026.10.0 p2p over the marshal
// channel (4, not epoch-muxed), with commonware-consensus marshal's keys.
// Fetches blocks the validator is missing and serves the blocks it holds.
// Build after net/peers.tl, net/bstore.tl, rlp.tl, crypto/keccak.tl and
// store/mpt.tl.
// Names rv_.
//
// Wire (commonware_resolver::p2p::wire):
//   Message = id: u64 big-endian || payload
//   payload = 0x00 key (Request) | 0x01 varint_u32(len) || bytes (Response)
//           | 0x02 (Error: the peer does not have it)
//   key (marshal::resolver::handler::Key) = 0x00 digest[32] (Block)
//           | 0x01 varint(height) (Finalized) | 0x02 varint(epoch)
//             varint(view) (Notarized)
// A Block response is the block's encoding: the RLP execution block, whose
// hash keccak256(rlp(header)) must equal the requested digest. A Finalized
// response is (Finalization, Block) and a Notarized one (Notarization,
// Block), each the concatenation of the two encodings (commonware codec
// tuples), Finalization and Notarization = Proposal (epoch, view, parent
// view varints, payload 32) || vote signature 48 || seed signature 48: a
// channel-1 Certificate without its tag byte. Commonware marshal answers
// them from its finalizations by height and its notarizations by round
// (marshal/core/actor.rs, handle_produce); nothing when it has none, which
// the resolver sends as Error.
//
// Served from: the ring of the last RV_NS blocks received (rv_store), the
// block store (net/bstore.tl, rv_open: finalized blocks with their
// finalization certificates, persisted across restarts), and the last RV_NN
// notarizations by view. A verified finalization (rv_cert) whose block is
// held is appended to the store with its certificate, and so are the held
// ancestors it finalizes that the store lacks (without one: they serve
// Block, not Finalized); a finalization whose block is not held yet waits
// (RV_NF) for rv_store.
//
//   rv_init(now)                 state and buffers
//   rv_want(d, at)               fetch Block(d) from a peer from time at on
//                                (kept at the earlier time when wanted);
//                                a block the store holds is not fetched but
//                                queued for rv_local
//   rv_local() -> 1              the next block rv_want found in the store:
//                                rv_lblk, rv_llen its bytes (kept in the
//                                ring too), rv_got_dig its digest; the
//                                caller feeds it as a fetched block, at
//                                most RV_LOCAL_TICK per turn of its loop
//                                (feeding one can queue its parent)
//   rv_have(d)                   d arrived by other means: stop fetching it
//   rv_want_notar(ep, v, at)     fetch Notarized(ep, v): the notarization
//                                of a round and its block (a proposal's
//                                parent the voter holds no notarization
//                                for); rv_cert of that notarization stops it
//   rv_store(d, b, n)            keep block b (n bytes) to serve as d (and
//                                store it when a finalization of it waits)
//   rv_open(path)                open the block store at path ".blocks"
//                                (path: the validator's journal; prints
//                                "resolver: block store N/BYTES cut C ms
//                                T" on stderr); without it only the ring
//                                and notarizations serve
//   rv_cert(ok, m, n)            a verified channel-1 certificate (tag and
//                                body): notarizations are kept by view,
//                                finalizations stored with their block
//   rv_tick(now)                 time out requests (another peer is asked
//                                next) and send due ones, earliest first, at
//                                most RV_INF in flight, each to one
//                                connected member
//   rv_answer(m) -> k            the answer to the request rv_decode just
//                                read from m, in rv_tx (k bytes): the
//                                response, or Error when nothing holds it;
//                                counted per key in rv_kin / rv_kok
//   rv_on_msg(from, m, n, now)   a channel-4 message: answers a peer's
//                                request (rv_answer),
//                                takes a response to one of our requests
//                                (or a late one, after its timeout, when it
//                                is a wanted block);
//                                2 when it is the wanted block (rv_off,
//                                rv_len: its bytes in m; rv_got_dig its
//                                digest), 3 when it is a wanted
//                                notarization with its block (rv_ncl bytes
//                                of notarization, unverified, at rv_off,
//                                then the block, hash-checked against its
//                                payload), else 0
//   rv_decode(m, n) -> 1 ok      rv_id, rv_kind (0 request, 1 response,
//                                2 error); a request's rv_ksub (0 block,
//                                1 finalized, 2 notarized), rv_kdig (offset
//                                of the digest), rv_kh, rv_kep, rv_kview; a
//                                response's rv_off, rv_len
//   rv_req_block(out, id, d) / rv_resp(out, id, b, n) / rv_err(out, id)
//                                encoders; their lengths
//   rv_block_hash(b, n, out) -> 1 when b is an RLP block (its hash at out)
// Backfill: heights below the store's highest one that it lacks (finalized
// while the validator was down, or before it joined), or holds without a
// certificate (an ancestor: it answers Block, not Finalized; the response's
// block must then be the stored one, and rv_bf_cert counts the
// certificates added), are asked for with Finalized{h}, one at a time, highest first, never while a block or
// notarization fetch is in flight or due, and at most one request per
// RV_BF_GAP ms. A response is taken only when its block hashes to the
// finalization's payload, is at height h, and links to the stored
// neighbours (its parent hash is the digest stored at h - 1, and the block
// stored at h + 1 names it as parent); rv_on_msg then returns 4 (rv_ncl
// bytes of finalization at rv_off, then the block) and the caller checks
// the certificate (BLS, against the epoch's identity) and calls
// rv_bf_store(m) or rv_bf_reject(now). An Error, a timeout or a rejection
// asks the next peer; once every peer was asked the height is skipped
// until the next pass (a pass runs when the highest height grows past a
// gap, and every RV_BF_FULL ms over the whole indexed range).
//   rv_bf_next_req(now) -> k     the next backfill request in rv_tx (k
//                                bytes, id rv_nid), 0 when none is due
//                                (rv_tick sends it to one member)
// rv_trace = 1 prints each channel-4 message: "Q > PEER HEX" sent, "Q < PEER
// HEX" received (the format of tests/net/resolver_p2p.txt).

const RV_CH = 4;
const RV_W = 16;
const RV_INF = 3;
const RV_TMO = 2000;
const RV_RETRY = 100;
const RV_AGE = 30000;
const RV_NS = 64;
const RV_BMAX = 131072;
// certificate bytes kept (without the tag): 3 varints, 32, 96
const RV_CMAX = 256;
const RV_NN = 1024;
const RV_NF = 64;
const RV_SCAP = 262144;
const RV_HEAD = 2048;

var rv_st: [u64; RV_W];
var rv_at: [u64; RV_W];
var rv_born: [u64; RV_W];
var rv_rid: [u64; RV_W];
var rv_peer: [u64; RV_W];
var rv_dl: [u64; RV_W];
var rv_tried: [u64; RV_W];
var rv_dig: u64;
// 0: Block(rv_dig); 2: Notarized(rv_wep, rv_wview)
var rv_wkind: [u64; RV_W];
var rv_wep: [u64; RV_W];
var rv_wview: [u64; RV_W];
var rv_ncl: u64;
var rv_nwant: u64;
var rv_ngot: u64;
var rv_nid: u64;
var rv_rr: u64;
var rv_tx: u64;

var rv_sdig: u64;
var rv_sbuf: u64;
var rv_slen: [u64; RV_NS];
var rv_snext: u64;

var rv_id: u64;
var rv_kind: u64;
var rv_ksub: u64;
var rv_kdig: u64;
var rv_kh: u64;
var rv_kep: u64;
var rv_kview: u64;
var rv_off: u64;
var rv_len: u64;
var rv_got_dig: u64;
var rv_trace: u64;

var rv_reqs: u64;
var rv_resps: u64;
var rv_errs: u64;
var rv_tmos: u64;
var rv_bad: u64;
var rv_got: u64;
var rv_inreq: u64;
var rv_served: u64;
var rv_serr: u64;
var rv_late: u64;
var rv_txb: u64;
var rv_kin: [u64; 3];
var rv_kok: [u64; 3];
var rv_fstored: u64;
var rv_astored: u64;
var rv_open_ms: u64;
// blocks rv_want found in the store (entry indexes), for rv_local
const RV_NL = 16;
const RV_LOCAL_TICK = 16;
var rv_lq: [u64; RV_NL];
var rv_lqh: u64;
var rv_lqt: u64;
var rv_lbuf: u64;
var rv_lblk: u64;
var rv_llen: u64;
var rv_lhit: u64;
// backfill
const RV_BF_GAP = 20;
const RV_BF_SCAN = 512;
const RV_BF_FULL = 120000;
var rv_bf_top: u64;
var rv_bf_cur: u64;
var rv_bf_floor: u64;
var rv_bf_plo: u64;
var rv_bf_phi: u64;
var rv_bf_lastfull: u64;
var rv_bf_h: u64;
var rv_bf_st: u64;
var rv_bf_next: u64;
var rv_bf_tried: u64;
var rv_bf_peer: u64;
var rv_bf_rid: u64;
var rv_bf_dl: u64;
var rv_bf_req: u64;
var rv_bf_got: u64;
var rv_bf_bad: u64;
var rv_bf_err: u64;
var rv_bf_skip: u64;
var rv_bf_cert: u64;
var rv_bf_dig: u64;
var rv_m_bf: [u8; 32] = " backfill req/got/bad/err/skip ";
var rv_m_lh: [u8; 16] = " store hits ";

// notarizations by view (cert bytes without the tag; the payload at rv_ndig)
var rv_nep: [u64; RV_NN];
var rv_nview: [u64; RV_NN];
var rv_nlen: [u64; RV_NN];
var rv_ndig: [u64; RV_NN];
var rv_nbuf: u64;
// finalizations waiting for their block
var rv_flen: [u64; RV_NF];
var rv_fdig: u64;
var rv_fbuf: u64;
var rv_fnext: u64;
// rv_binfo results
var rv_bh: u64;
var rv_bpar: u64;
var rv_apar: u64;
var rv_m_hist: [u8; 32] = " hist in/ok b/f/n ";
var rv_m_store: [u8; 16] = " store ";
var rv_m_nw: [u8; 24] = " notar want/got ";
var rv_m_ext: [u8; 8] = ".blocks";
var rv_m_open: [u8; 32] = "resolver: block store ";
var rv_m_cut: [u8; 16] = " cut ";
var rv_m_ms: [u8; 8] = " ms ";
var rv_hexd: [u8; 16] = "0123456789abcdef";

fn rv_init(now: u64) -> u64 {
    mpt_init();
    rv_dig = arena_alloc(32 * RV_W);
    rv_got_dig = arena_alloc(32);
    rv_txb = arena_alloc(RV_HEAD + RV_BMAX + RV_CMAX + 64);
    rv_tx = rv_txb + RV_HEAD;
    rv_nbuf = arena_alloc(RV_CMAX * RV_NN);
    rv_fdig = arena_alloc(32 * RV_NF);
    rv_fbuf = arena_alloc(RV_CMAX * RV_NF);
    rv_bpar = arena_alloc(32);
    rv_apar = arena_alloc(32);
    rv_sdig = arena_alloc(32 * RV_NS);
    rv_sbuf = arena_alloc(RV_BMAX * RV_NS);
    rv_lbuf = arena_alloc(BS_HDR + BS_CMAX + BS_BMAX);
    rv_bf_dig = arena_alloc(32);
    rv_nid = (now & 1099511627775) << 16;
    return 0;
}

fn rv_eq(a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn rv_cpy(dst: u64, src: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4294967296 {
        store8(dst + i, load8(src + i));
        i = i + 1;
    }
    return n;
}

// --- codec --------------------------------------------------------------------

fn rv_put_id(out: u64, id: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        store8(out + i, (id >> (56 - 8 * i)) & 255);
        i = i + 1;
    }
    return 8;
}

fn rv_req_block(out: u64, id: u64, d: u64) -> u64 {
    rv_put_id(out, id);
    store8(out + 8, 0);
    store8(out + 9, 0);
    rv_cpy(out + 10, d, 32);
    return 42;
}

fn rv_resp(out: u64, id: u64, b: u64, n: u64) -> u64 {
    rv_put_id(out, id);
    store8(out + 8, 1);
    let k = 9 + pp_put_varint(out + 9, n);
    rv_cpy(out + k, b, n);
    return k + n;
}

fn rv_err(out: u64, id: u64) -> u64 {
    rv_put_id(out, id);
    store8(out + 8, 2);
    return 9;
}

// 1 when m[0..n) is exactly one resolver message.
fn rv_decode(m: u64, n: u64) -> u64 {
    if n < 9 {
        return 0;
    }
    let id = 0;
    let i = 0;
    while i < 8 fuel 8 {
        id = (id << 8) | load8(m + i);
        i = i + 1;
    }
    rv_id = id;
    rv_kind = load8(m + 8);
    if rv_kind == 2 {
        return n == 9;
    }
    if rv_kind == 1 {
        pp_pos = 9;
        let len = pp_varint(m, n, 32);
        if pp_err == 1 || pp_pos + len != n {
            return 0;
        }
        rv_off = pp_pos;
        rv_len = len;
        return 1;
    }
    if rv_kind != 0 || n < 10 {
        return 0;
    }
    rv_ksub = load8(m + 9);
    if rv_ksub == 0 {
        rv_kdig = 10;
        return n == 42;
    }
    pp_pos = 10;
    if rv_ksub == 1 {
        rv_kh = pp_varint(m, n, 64);
        return pp_err == 0 && pp_pos == n;
    }
    if rv_ksub == 2 {
        rv_kep = pp_varint(m, n, 64);
        if pp_err == 1 {
            return 0;
        }
        rv_kview = pp_varint(m, n, 64);
        return pp_err == 0 && pp_pos == n;
    }
    return 0;
}

fn rv_block_hash(b: u64, n: u64, out: u64) -> u64 {
    if rlp_list(b, b + n) != 0 || rd_end != b + n {
        return 0;
    }
    let hs = rd_off;
    if rlp_list(hs, b + n) != 0 {
        return 0;
    }
    keccak256(hs, rd_end - hs, out);
    return 1;
}

// --- body commitments -------------------------------------------------------------
// The digest covers only the header, so a peer can change the rest of a
// block (its transactions) and keep the hash. rv_body_ok checks, as
// reth's validate_body_against_header does before execution, that the
// body is what the header commits to: the transactions' ordered-trie root
// (keys rlp(index), values their EIP-2718 bytes: a typed transaction's
// string payload, a legacy one's list) is the transactions root,
// keccak(rlp(ommers)) the ommers hash, and, when the header has a
// withdrawals root, the body carries the withdrawals with that root (and
// none without one); nothing follows. Roots through store/mpt.tl (built
// before this file; mpt_init on first use). Every block taken from a peer
// passes it (rv_block_hash, then rv_body_ok); a failure counts in rv_body_bad and refuses the
// answer as a wrong hash does (another peer is asked, the sender shunned in
// the catch-up window).
//   rv_body_ok(b, n) -> BodyOk   the body matches the header (1, else 0)
// A BodyOk comes only from rv_body_ok (tl0c/units.tl), and a block is
// taken only by rv_take, rv_sy_keep or rv_ncl_ok, which each want one: no
// path takes a peer's block without the body check.
const RV_MAXTX = 65536;
const RV_MAXTX1 = 65537;
var rv_body_bad: u64;
var rv_bk: [u8; 16];
var rv_broot: [u8; 32];
var rv_m_body: [u8; 16] = " body bad ";

// Root of the RLP list at p (ending by lim) as an ordered trie into out;
// is_tx: items are transactions (a string item's payload is the value,
// a list item its whole encoding), else every item is a list (its whole
// encoding). 1 ok.
fn rv_list_root(p: u64, lim: u64, is_tx: u64, out: u64) -> u64 {
    if rlp_list(p, lim) != 0 {
        return 0;
    }
    let q = rd_off;
    let e = rd_end;
    // rv_init made the trie; a run path never allocates it
    if mpt_ready != 1 {
        return 0;
    }
    let m = mpt_mark();
    let k = 0;
    while q < e fuel RV_MAXTX1 {
        if k == RV_MAXTX || rlp_hdr(q, e) != 0 {
            mpt_truncate(m);
            return 0;
        }
        let v = q;
        let vl = rd_end - q;
        if rd_list == 0 {
            // a typed transaction: its type byte, then its payload
            if is_tx == 0 || rd_len == 0 || load8(rd_off) >= 0x80 {
                mpt_truncate(m);
                return 0;
            }
            v = rd_off;
            vl = rd_len;
        }
        let nq = rd_end;
        let kl = rlp_put_u64(bufaddr(rv_bk), k);
        mpt_put(bufaddr(rv_bk), kl, v, vl);
        k = k + 1;
        q = nq;
    }
    mpt_root(m, out);
    mpt_truncate(m);
    return 1;
}

// 1 when the 32-byte string item at f equals the 32 bytes at x.
fn rv_root_eq(f: u64, x: u64) -> u64 {
    if f == 0 || load8(f) != 0xa0 {
        return 0;
    }
    return rv_eq(f + 1, x);
}

sealed BodyOk = rv_body_ok;

fn rv_body_ok(b: u64, n: u64) -> BodyOk {
    let be = b + n;
    if rlp_list(b, be) != 0 || rd_end != be {
        return 0;
    }
    if rlp_list(rd_off, be) != 0 {
        return 0;
    }
    let he = rd_end;
    let p = rd_off;
    let f = 0;
    while f < 3 fuel 3 {
        if rlp_hdr(p, he) != 0 || rd_list == 1 {
            return 0;
        }
        p = rd_end;
        f = f + 1;
    }
    if rlp_list(p, he) != 0 {
        return 0;
    }
    let ie = rd_end;
    p = rd_off;
    // the inner header's ommers hash (1), transactions root (4) and
    // withdrawals root (16), each a 32-byte string
    let om = 0;
    let txr = 0;
    let wdr = 0;
    f = 0;
    while p < ie fuel 64 {
        if rlp_hdr(p, ie) != 0 {
            return 0;
        }
        if f == 1 || f == 4 || f == 16 {
            if rd_list == 1 || rd_len != 32 || rd_off != p + 1 {
                return 0;
            }
            if f == 1 {
                om = p;
            } else if f == 4 {
                txr = p;
            } else {
                wdr = p;
            }
        }
        p = rd_end;
        f = f + 1;
    }
    if om == 0 || txr == 0 {
        return 0;
    }
    // body: transactions, ommers, then the withdrawals when committed to
    if rlp_list(he, be) != 0 {
        return 0;
    }
    let te = rd_end;
    if rlp_list(te, be) != 0 {
        return 0;
    }
    let oe = rd_end;
    keccak256(te, oe - te, bufaddr(rv_broot));
    if rv_root_eq(om, bufaddr(rv_broot)) == 0 {
        return 0;
    }
    if wdr == 0 {
        if oe != be {
            return 0;
        }
    } else {
        if oe == be || rlp_list(oe, be) != 0 || rd_end != be {
            return 0;
        }
        if rv_list_root(oe, be, 0, bufaddr(rv_broot)) == 0 || rv_root_eq(wdr, bufaddr(rv_broot)) == 0 {
            return 0;
        }
    }
    if rv_list_root(he, te, 1, bufaddr(rv_broot)) == 0 || rv_root_eq(txr, bufaddr(rv_broot)) == 0 {
        return 0;
    }
    return 1;
}

// A checked block's finalization length (what rv_fin_split and
// rv_split_notar hand on).
// rv_fs_ok: the BodyOk of the last such split that returned non-zero.
var rv_fs_ok: BodyOk;

@total fn rv_ncl_ok(ok: BodyOk, ncl: u64) -> u64 {
    rv_fs_ok = ok;
    return ncl;
}

// A wanted block (entry e) arrived and passed its checks.
fn rv_take(ok: BodyOk, e: u64) -> u64 {
    rv_got = rv_got + 1;
    rv_st[e] = 0;
    return 2;
}

fn rv_print(dir: u64, peer: u64, m: u64, n: u64) -> u64 {
    if rv_trace == 0 {
        return 0;
    }
    put('Q');
    put(' ');
    put(dir);
    put(' ');
    put_num(peer);
    put(' ');
    let i = 0;
    while i < n fuel 4294967296 {
        put(rv_hexd[load8(m + i) >> 4]);
        put(rv_hexd[load8(m + i) & 15]);
        i = i + 1;
    }
    put(10);
    flush();
    return 0;
}

fn rv_send(peer: u64, m: u64, n: u64) -> u64 {
    rv_print('>', peer, m, n);
    return np_send(peer, RV_CH, 0, m, n);
}

// --- the block store (served to peers) -----------------------------------------

fn rv_sfind(d: u64) -> u64 {
    let e = 0;
    while e < RV_NS fuel RV_NS {
        if rv_slen[e] != 0 && rv_eq(rv_sdig + 32 * e, d) == 1 {
            return e;
        }
        e = e + 1;
    }
    return U64_ALL;
}

fn rv_store(d: u64, b: u64, n: u64) -> u64 {
    if n == 0 || n > RV_BMAX || rv_sfind(d) != U64_ALL {
        return 0;
    }
    let e = rv_snext % RV_NS;
    rv_snext = rv_snext + 1;
    rv_cpy(rv_sdig + 32 * e, d, 32);
    rv_cpy(rv_sbuf + RV_BMAX * e, b, n);
    rv_slen[e] = n;
    // a finalization that waited for this block
    let f = 0;
    while f < RV_NF fuel RV_NF {
        if rv_flen[f] != 0 && rv_eq(rv_fdig + 32 * f, d) == 1 {
            let cl = rv_flen[f];
            rv_flen[f] = 0;
            rv_persist(d, rv_sbuf + RV_BMAX * e, n, rv_fbuf + RV_CMAX * f, cl);
        }
        f = f + 1;
    }
    return 1;
}

// --- the persistent store: finalized blocks ---------------------------------------

fn rv_open(path: u64) -> u64 {
    let n = 0;
    while load8(path + n) != 0 fuel 4096 {
        n = n + 1;
    }
    let p = arena_alloc(n + 8);
    rv_cpy(p, path, n);
    rv_cpy(p + n, bufaddr(rv_m_ext), 8);
    let t0 = sk_now_ms();
    let ok = bs_open(p, RV_SCAP);
    rv_open_ms = sk_now_ms() - t0;
    na_eputs(bufaddr(rv_m_open));
    na_enum(bs_n);
    na_eput(47);
    na_enum(bs_size);
    na_eputs(bufaddr(rv_m_cut));
    na_enum(bs_trunc);
    na_eputs(bufaddr(rv_m_ms));
    na_enum(rv_open_ms);
    na_eput(10);
    na_eflush();
    let e = 0;
    while e < bs_n fuel 4294967296 {
        if bs_eh(e) > rv_bf_top {
            rv_bf_top = bs_eh(e);
        }
        e = e + 1;
    }
    rv_bf_pass(1, rv_bf_top);
    return ok;
}

// --- backfill ----------------------------------------------------------------------

// The lowest height a pass looks at: the index keeps bs_cap entries.
fn rv_bf_lo() -> u64 {
    let lo = 1;
    if rv_bf_top > bs_cap / 2 + 1 {
        lo = rv_bf_top - bs_cap / 2;
    }
    return lo;
}

// Start a pass over heights lo .. hi - 1 (highest first), or queue it while
// one runs.
fn rv_bf_pass(lo: u64, hi: u64) -> u64 {
    if lo < rv_bf_lo() {
        lo = rv_bf_lo();
    }
    if hi <= lo {
        return 0;
    }
    if rv_bf_cur >= rv_bf_floor && rv_bf_cur != 0 {
        if rv_bf_phi == 0 || lo < rv_bf_plo {
            rv_bf_plo = lo;
        }
        if hi > rv_bf_phi {
            rv_bf_phi = hi;
        }
        return 0;
    }
    rv_bf_cur = hi - 1;
    rv_bf_floor = lo;
    return 1;
}

// A height was stored: the highest one grows (a gap below it starts a pass).
fn rv_bf_stored(h: u64) -> u64 {
    if h > rv_bf_top {
        if h > rv_bf_top + 1 {
            rv_bf_pass(rv_bf_top + 1, h);
        }
        rv_bf_top = h;
    }
    return 0;
}

@total fn rv_bf_busy(now: u64) -> u64 {
    if rv_sy_on == 1 {
        return 1;
    }
    let e = 0;
    while e < RV_W fuel RV_W {
        if rv_st[e] == 2 || (rv_st[e] == 1 && now >= rv_at[e]) {
            return 1;
        }
        e = e + 1;
    }
    return 0;
}

// The height in flight failed with peer rv_bf_peer: the next peer, or skip.
fn rv_bf_fail(now: u64) -> u64 {
    rv_bf_st = 1;
    rv_bf_next = now + RV_BF_GAP;
    let all = 1;
    let i = 0;
    while i < np_n fuel NP_MAX {
        if i != np_me && np_fd[i] != U64_ALL && ((rv_bf_tried >> i) & 1) == 0 {
            all = 0;
        }
        i = i + 1;
    }
    if all == 1 {
        rv_bf_skip = rv_bf_skip + 1;
        rv_bf_st = 0;
        rv_bf_cur = rv_bf_h - 1;
    }
    return 0;
}

fn rv_req_fin(out: u64, id: u64, h: u64) -> u64 {
    rv_put_id(out, id);
    store8(out + 8, 0);
    store8(out + 9, 1);
    return 10 + pp_put_varint(out + 10, h);
}

fn rv_bf_next_req(now: u64) -> u64 {
    if bs_cap == 0 || now < rv_bf_next || rv_bf_busy(now) == 1 {
        return 0;
    }
    if rv_bf_st == 2 {
        if now < rv_bf_dl {
            return 0;
        }
        rv_tmos = rv_tmos + 1;
        rv_bf_fail(now);
        return 0;
    }
    if rv_bf_st == 0 {
        // the next height the store lacks
        let n = 0;
        while n < RV_BF_SCAN fuel RV_BF_SCAN {
            if rv_bf_cur < rv_bf_floor || rv_bf_cur == 0 {
                rv_bf_cur = 0;
                if rv_bf_phi != 0 {
                    let lo = rv_bf_plo;
                    let hi = rv_bf_phi;
                    rv_bf_phi = 0;
                    rv_bf_pass(lo, hi);
                } else if now >= rv_bf_lastfull + RV_BF_FULL {
                    rv_bf_lastfull = now;
                    rv_bf_pass(1, rv_bf_top);
                }
                if rv_bf_cur == 0 {
                    return 0;
                }
            }
            let se = bs_by_height(rv_bf_cur);
            if se == U64_ALL || bs_ecl(se) == 0 {
                rv_bf_h = rv_bf_cur;
                rv_bf_st = 1;
                rv_bf_tried = 0;
                break;
            }
            rv_bf_cur = rv_bf_cur - 1;
            n = n + 1;
        }
        if rv_bf_st == 0 {
            return 0;
        }
    }
    rv_nid = rv_nid + 1;
    rv_bf_rid = rv_nid;
    rv_bf_next = now + RV_BF_GAP;
    return rv_req_fin(rv_tx, rv_nid, rv_bf_h);
}

// Send the next backfill request to one member not asked yet for it.
fn rv_bf_tick(now: u64) -> u64 {
    let k = rv_bf_next_req(now);
    if k == 0 {
        return 0;
    }
    let p = U64_ALL;
    let j = 0;
    while j < np_n fuel NP_MAX {
        let i = (rv_rr + j) % np_n;
        if i != np_me && np_fd[i] != U64_ALL && ((rv_bf_tried >> i) & 1) == 0 {
            p = i;
            break;
        }
        j = j + 1;
    }
    if p == U64_ALL {
        return 0;
    }
    rv_rr = p + 1;
    rv_bf_tried = rv_bf_tried | (1 << p);
    if rv_send(p, rv_tx, k) == 1 {
        rv_sy_spend(p, now);
        rv_bf_req = rv_bf_req + 1;
        rv_bf_st = 2;
        rv_bf_peer = p;
        rv_bf_dl = now + RV_TMO;
    }
    return 0;
}

// A Finalized response to the backfill request at m + rv_off: (Finalization,
// Block) for height rv_bf_h, the block hashing to the payload and linking to
// the stored neighbours. 1 ok (rv_ncl, rv_bf_dig).
fn rv_bf_check(m: u64) -> u64 {
    let ncl = rv_fin_split(m, rv_bf_h, rv_bf_dig);
    if ncl == 0 {
        return 0;
    }
    // a height stored without its certificate: the same block
    let e = bs_by_height(rv_bf_h);
    if e != U64_ALL && rv_eq(bs_edig + 32 * e, rv_bf_dig) == 0 {
        return 0;
    }
    e = bs_by_height(rv_bf_h - 1);
    if e != U64_ALL && rv_eq(bs_edig + 32 * e, rv_bpar) == 0 {
        return 0;
    }
    e = bs_by_height(rv_bf_h + 1);
    if e != U64_ALL {
        let r = rv_lbuf;
        if bs_read(e, r) == 0 || rv_binfo(r + BS_HDR + bs_cl, bs_bl) == 0 || rv_eq(rv_bpar, rv_bf_dig) == 0 {
            return 0;
        }
    }
    rv_ncl = ncl;
    return 1;
}

// A Finalized response at m + rv_off (rv_len bytes): (Finalization, Block)
// whose block hashes to the finalization's payload (its digest into dig)
// and is at height h (rv_bh, rv_bpar). The finalization's length, 0 when
// not.
fn rv_fin_split(m: u64, h: u64, dig: u64) -> u64 {
    let end = rv_off + rv_len;
    pp_pos = rv_off;
    let f = 0;
    while f < 3 fuel 3 {
        pp_varint(m, end, 64);
        if pp_err == 1 {
            return 0;
        }
        f = f + 1;
    }
    let dg = pp_pos;
    if dg + 32 + 96 >= end {
        return 0;
    }
    let ncl = dg + 32 + 96 - rv_off;
    let b = m + rv_off + ncl;
    let bl = rv_len - ncl;
    if bl > BS_BMAX || ncl > BS_CMAX {
        return 0;
    }
    if rv_block_hash(b, bl, dig) == 0 || rv_eq(dig, m + dg) == 0 {
        return 0;
    }
    if rv_binfo(b, bl) == 0 || rv_bh != h {
        return 0;
    }
    let ok = rv_body_ok(b, bl);
    if ok == 0 {
        rv_body_bad = rv_body_bad + 1;
        return 0;
    }
    return rv_ncl_ok(ok, ncl);
}

// The response rv_on_msg returned 4 for passed the certificate check: store
// it (m: the message).
fn rv_bf_store(m: u64) -> u64 {
    if rv_bf_st != 3 {
        return 0;
    }
    let had = bs_by_height(rv_bf_h) != U64_ALL;
    let ok = bs_put(rv_bf_h, rv_bf_dig, m + rv_off, rv_ncl, m + rv_off + rv_ncl, rv_len - rv_ncl);
    rv_bf_st = 0;
    rv_bf_cur = rv_bf_h - 1;
    if ok == 1 {
        rv_bf_got = rv_bf_got + 1;
        rv_bf_cert = rv_bf_cert + had;
        rv_fstored = rv_fstored + 1;
    }
    return ok;
}

// The certificate of the response rv_on_msg returned 4 for failed.
fn rv_bf_reject(now: u64) -> u64 {
    if rv_bf_st != 3 {
        return 0;
    }
    rv_bf_bad = rv_bf_bad + 1;
    rv_bf_fail(now);
    return 0;
}

// --- blocks found in the store ----------------------------------------------------

fn rv_local() -> u64 {
    while rv_lqt < rv_lqh fuel RV_NL {
        let e = rv_lq[rv_lqt % RV_NL];
        rv_lqt = rv_lqt + 1;
        if e < bs_n && bs_read(e, rv_lbuf) == 1 {
            rv_lblk = rv_lbuf + BS_HDR + bs_cl;
            rv_llen = bs_bl;
            rv_cpy(rv_got_dig, rv_lbuf + 24, 32);
            rv_store(rv_got_dig, rv_lblk, rv_llen);
            return 1;
        }
    }
    return 0;
}

// Height and parent hash (rv_bh, rv_bpar) of RLP block b: the TempoHeader
// (general gas limit, shared gas limit, timestamp millis, the Ethereum
// header, ...), whose inner header holds the parent hash first and the
// number ninth. 1 ok.
fn rv_binfo(b: u64, n: u64) -> u64 {
    if rlp_list(b, b + n) != 0 || rd_end != b + n {
        return 0;
    }
    if rlp_list(rd_off, b + n) != 0 {
        return 0;
    }
    let he = rd_end;
    let p = rd_off;
    let f = 0;
    while f < 3 fuel 3 {
        if rlp_uint(p, he, 32) != 0 {
            return 0;
        }
        p = rd_end;
        f = f + 1;
    }
    if rlp_list(p, he) != 0 {
        return 0;
    }
    let ie = rd_end;
    if rlp_fixed(rd_off, ie, 32) != 0 {
        return 0;
    }
    rv_cpy(rv_bpar, rd_off, 32);
    p = rd_end;
    // ommers hash, beneficiary, state, transactions and receipts roots,
    // logs bloom, difficulty
    f = 0;
    while f < 7 fuel 7 {
        if rlp_hdr(p, ie) != 0 || rd_list == 1 {
            return 0;
        }
        p = rd_end;
        f = f + 1;
    }
    if rlp_u64(p, ie) != 0 {
        return 0;
    }
    rv_bh = rd_val;
    return 1;
}

// Store finalized block b (digest d) with certificate c (cl bytes, 0 none),
// then the held ancestors the store lacks (they are finalized with it).
fn rv_persist(d: u64, b: u64, n: u64, c: u64, cl: u64) -> u64 {
    if rv_binfo(b, n) == 0 {
        return 0;
    }
    if bs_put(rv_bh, d, c, cl, b, n) == 1 && cl != 0 {
        rv_fstored = rv_fstored + 1;
    }
    rv_bf_stored(rv_bh);
    rv_cpy(rv_apar, rv_bpar, 32);
    let k = 0;
    while k < RV_NS fuel RV_NS {
        if bs_by_dig(rv_apar) != U64_ALL {
            return 0;
        }
        let s = rv_sfind(rv_apar);
        if s == U64_ALL || rv_binfo(rv_sbuf + RV_BMAX * s, rv_slen[s]) == 0 {
            return 0;
        }
        if bs_put(rv_bh, rv_apar, 0, 0, rv_sbuf + RV_BMAX * s, rv_slen[s]) == 1 {
            rv_astored = rv_astored + 1;
        }
        rv_cpy(rv_apar, rv_bpar, 32);
        k = k + 1;
    }
    return 0;
}

// A verified certificate, as channel 1 carries it (tag, then the body):
// its CertOk comes only from consensus/verify.tl (cwv_cert, cwv_known).
fn rv_cert(ok: CertOk, m: u64, n: u64) -> u64 {
    if n < 2 {
        return 0;
    }
    let tag = load8(m);
    if tag != 0 && tag != 2 {
        return 0;
    }
    pp_pos = 1;
    let ep = pp_varint(m, n, 64);
    if pp_err == 1 {
        return 0;
    }
    let v = pp_varint(m, n, 64);
    if pp_err == 1 {
        return 0;
    }
    pp_varint(m, n, 64);
    if pp_err == 1 {
        return 0;
    }
    let dg = pp_pos;
    if dg + 32 + 96 != n || n - 1 > RV_CMAX {
        return 0;
    }
    if tag == 0 {
        let e = v % RV_NN;
        rv_nep[e] = ep;
        rv_nview[e] = v;
        rv_nlen[e] = n - 1;
        rv_ndig[e] = dg - 1;
        rv_cpy(rv_nbuf + RV_CMAX * e, m + 1, n - 1);
        rv_have_notar(ep, v);
        return 1;
    }
    let d = m + dg;
    let e = bs_by_dig(d);
    if e != U64_ALL && bs_ecl(e) != 0 {
        return 0;
    }
    let s = rv_sfind(d);
    if s != U64_ALL {
        rv_persist(d, rv_sbuf + RV_BMAX * s, rv_slen[s], m + 1, n - 1);
        return 1;
    }
    if e != U64_ALL {
        // stored without its certificate (an ancestor): add it
        let r = rv_txb + RV_HEAD + RV_CMAX;
        if bs_read(e, r) == 1 {
            bs_put(bs_eh(e), d, m + 1, n - 1, r + BS_HDR + bs_cl, bs_bl);
            rv_fstored = rv_fstored + 1;
        }
        return 1;
    }
    // wait for the block (replacing one that waits for the same digest)
    let f = 0;
    while f < RV_NF fuel RV_NF {
        if rv_flen[f] != 0 && rv_eq(rv_fdig + 32 * f, d) == 1 {
            break;
        }
        f = f + 1;
    }
    if f == RV_NF {
        f = rv_fnext % RV_NF;
        rv_fnext = rv_fnext + 1;
    }
    rv_cpy(rv_fdig + 32 * f, d, 32);
    rv_cpy(rv_fbuf + RV_CMAX * f, m + 1, n - 1);
    rv_flen[f] = n - 1;
    return 1;
}

// --- fetching ------------------------------------------------------------------

fn rv_find(d: u64) -> u64 {
    let e = 0;
    while e < RV_W fuel RV_W {
        if rv_st[e] != 0 && rv_wkind[e] == 0 && rv_eq(rv_dig + 32 * e, d) == 1 {
            return e;
        }
        e = e + 1;
    }
    return U64_ALL;
}

@total fn rv_nfind(ep: u64, v: u64) -> u64 {
    let e = 0;
    while e < RV_W fuel RV_W {
        if rv_st[e] != 0 && rv_wkind[e] == 2 && rv_wep[e] == ep && rv_wview[e] == v {
            return e;
        }
        e = e + 1;
    }
    return U64_ALL;
}

// A free entry, else the oldest waiting one, set to wait from at; U64_ALL
// when every entry is in flight.
fn rv_alloc(at: u64) -> u64 {
    let old = U64_ALL;
    let e = 0;
    while e < RV_W fuel RV_W {
        if rv_st[e] == 0 {
            break;
        }
        if rv_st[e] == 1 && (old == U64_ALL || rv_born[e] < rv_born[old]) {
            old = e;
        }
        e = e + 1;
    }
    if e == RV_W {
        if old == U64_ALL {
            return U64_ALL;
        }
        e = old;
    }
    rv_st[e] = 1;
    rv_at[e] = at;
    rv_born[e] = at;
    rv_tried[e] = 0;
    rv_wkind[e] = 0;
    return e;
}

// Fetch the notarization of (ep, v) with its block (Notarized key) from a
// peer from time at on; rv_on_msg returns 3 when it arrives.
fn rv_want_notar(ep: u64, v: u64, at: u64) -> u64 {
    let e = rv_nfind(ep, v);
    if e != U64_ALL {
        if rv_st[e] == 1 && at < rv_at[e] {
            rv_at[e] = at;
        }
        return 0;
    }
    e = rv_alloc(at);
    if e == U64_ALL {
        return 0;
    }
    rv_wkind[e] = 2;
    rv_wep[e] = ep;
    rv_wview[e] = v;
    rv_nwant = rv_nwant + 1;
    return 1;
}

// The notarization of (ep, v) arrived by other means.
fn rv_have_notar(ep: u64, v: u64) -> u64 {
    let e = rv_nfind(ep, v);
    if e != U64_ALL {
        rv_st[e] = 0;
    }
    return 0;
}

fn rv_req_notar(out: u64, id: u64, ep: u64, v: u64) -> u64 {
    rv_put_id(out, id);
    store8(out + 8, 0);
    store8(out + 9, 2);
    let k = 10 + pp_put_varint(out + 10, ep);
    return k + pp_put_varint(out + k, v);
}

fn rv_want(d: u64, at: u64) -> u64 {
    if rv_sfind(d) != U64_ALL {
        return 0;
    }
    let se = bs_by_dig(d);
    if se != U64_ALL {
        let q = rv_lqt;
        while q < rv_lqh fuel RV_NL {
            if rv_lq[q % RV_NL] == se {
                return 0;
            }
            q = q + 1;
        }
        if rv_lqh - rv_lqt < RV_NL {
            rv_lq[rv_lqh % RV_NL] = se;
            rv_lqh = rv_lqh + 1;
            rv_lhit = rv_lhit + 1;
            rv_have(d);
            return 0;
        }
    }
    let e = rv_find(d);
    if e != U64_ALL {
        if rv_st[e] == 1 && at < rv_at[e] {
            rv_at[e] = at;
        }
        return 0;
    }
    e = rv_alloc(at);
    if e == U64_ALL {
        return 0;
    }
    rv_cpy(rv_dig + 32 * e, d, 32);
    return 1;
}

fn rv_have(d: u64) -> u64 {
    let e = rv_find(d);
    if e != U64_ALL {
        rv_st[e] = 0;
    }
    return 0;
}

// The next connected member not yet asked for entry e (all asked: start over).
fn rv_pick(e: u64) -> u64 {
    let pass = 0;
    while pass < 2 fuel 2 {
        let j = 0;
        while j < np_n fuel NP_MAX {
            let i = (rv_rr + j) % np_n;
            if i != np_me && np_fd[i] != U64_ALL && ((rv_tried[e] >> i) & 1) == 0 {
                rv_rr = i + 1;
                return i;
            }
            j = j + 1;
        }
        rv_tried[e] = 0;
        pass = pass + 1;
    }
    return U64_ALL;
}

// A request that failed (timeout, error, bad block): ask another peer.
fn rv_retry(e: u64, now: u64) -> u64 {
    rv_st[e] = 1;
    rv_at[e] = now + RV_RETRY;
    return 0;
}

fn rv_tick(now: u64) -> u64 {
    let fl = 0;
    let e = 0;
    while e < RV_W fuel RV_W {
        if rv_st[e] == 2 {
            if now >= rv_dl[e] {
                rv_tmos = rv_tmos + 1;
                rv_retry(e, now);
            } else {
                fl = fl + 1;
            }
        }
        if rv_st[e] == 1 && now >= rv_born[e] + RV_AGE {
            rv_st[e] = 0;
        }
        e = e + 1;
    }
    // due requests, earliest first
    while fl < RV_INF fuel RV_INF {
        e = U64_ALL;
        let j = 0;
        while j < RV_W fuel RV_W {
            if rv_st[j] == 1 && now >= rv_at[j] && (e == U64_ALL || rv_at[j] < rv_at[e]) {
                e = j;
            }
            j = j + 1;
        }
        if e == U64_ALL {
            rv_bf_tick(now);
            return 0;
        }
        if 1 == 1 {
            let p = rv_pick(e);
            if p == U64_ALL {
                return 0;
            }
            rv_nid = rv_nid + 1;
            let k = 0;
            if rv_wkind[e] == 2 {
                k = rv_req_notar(rv_tx, rv_nid, rv_wep[e], rv_wview[e]);
            } else {
                k = rv_req_block(rv_tx, rv_nid, rv_dig + 32 * e);
            }
            rv_tried[e] = rv_tried[e] | (1 << p);
            if rv_send(p, rv_tx, k) == 1 {
                rv_sy_spend(p, now);
                rv_reqs = rv_reqs + 1;
                rv_st[e] = 2;
                rv_rid[e] = rv_nid;
                rv_peer[e] = p;
                rv_dl[e] = now + RV_TMO;
                fl = fl + 1;
            } else {
                rv_at[e] = now + RV_RETRY;
                return 0;
            }
        }
    }
    return 0;
}

fn rv_vlen(x: u64) -> u64 {
    let k = 1;
    let v = x;
    while v >= 128 fuel 10 {
        v = v >> 7;
        k = k + 1;
    }
    return k;
}

// The response header (id, 0x01, varint len) in rv_tx; its length.
fn rv_resp_hdr(len: u64) -> u64 {
    rv_put_id(rv_tx, rv_id);
    store8(rv_tx + 8, 1);
    return 9 + pp_put_varint(rv_tx + 9, len);
}

// Response with pre (pl bytes, may be 0) then block digest d from the ring
// or the store; its length, 0 when the block is not held.
fn rv_resp_block(d: u64, pre: u64, pl: u64) -> u64 {
    let s = rv_sfind(d);
    if s != U64_ALL {
        let k = rv_resp_hdr(pl + rv_slen[s]);
        rv_cpy(rv_tx + k, pre, pl);
        rv_cpy(rv_tx + k + pl, rv_sbuf + RV_BMAX * s, rv_slen[s]);
        return k + pl + rv_slen[s];
    }
    let e = bs_by_dig(d);
    if e == U64_ALL {
        return 0;
    }
    let bl = bs_ebl(e);
    let at = 9 + rv_vlen(pl + bl) + pl;
    // the record lands so that its block is at rv_tx + at; header and
    // certificate before it are overwritten once checked
    if bs_read(e, rv_tx + at - BS_HDR - bs_ecl(e)) == 0 {
        return 0;
    }
    let k = rv_resp_hdr(pl + bl);
    rv_cpy(rv_tx + k, pre, pl);
    return at + bl;
}

// The answer to the request rv_decode read from m, in rv_tx; its length.
fn rv_answer(m: u64) -> u64 {
    let sub = rv_ksub;
    if sub > 2 {
        sub = 2;
    }
    rv_kin[sub] = rv_kin[sub] + 1;
    let k = 0;
    if rv_ksub == 0 {
        k = rv_resp_block(m + rv_kdig, 0, 0);
    } else if rv_ksub == 1 {
        let e = bs_by_height(rv_kh);
        if e != U64_ALL && bs_ecl(e) != 0 {
            let len = bs_ecl(e) + bs_ebl(e);
            let at = 9 + rv_vlen(len);
            if bs_read(e, rv_tx + at - BS_HDR) == 1 {
                k = rv_resp_hdr(len) + len;
            }
        }
    } else {
        let e = rv_kview % RV_NN;
        if rv_nlen[e] != 0 && rv_nep[e] == rv_kep && rv_nview[e] == rv_kview {
            let c = rv_nbuf + RV_CMAX * e;
            k = rv_resp_block(c + rv_ndig[e], c, rv_nlen[e]);
        }
    }
    if k == 0 {
        rv_serr = rv_serr + 1;
        return rv_err(rv_tx, rv_id);
    }
    rv_kok[sub] = rv_kok[sub] + 1;
    rv_served = rv_served + 1;
    return k;
}

// Answer a peer's request: the response, else Error (as commonware does
// when its marshal has nothing to produce).
fn rv_serve(from: u64, m: u64) -> u64 {
    rv_inreq = rv_inreq + 1;
    let k = rv_answer(m);
    rv_send(from, rv_tx, k);
    return 0;
}

// " hist in/ok b/f/n I/O I/O I/O store N/BYTES notar want/got W/G" on
// stderr (net/args.tl).
fn rv_stats() -> u64 {
    na_eputs(bufaddr(rv_m_hist));
    let i = 0;
    while i < 3 fuel 3 {
        if i > 0 {
            na_eput(32);
        }
        na_enum(rv_kin[i]);
        na_eput(58);
        na_enum(rv_kok[i]);
        i = i + 1;
    }
    na_eputs(bufaddr(rv_m_store));
    na_enum(bs_n);
    na_eput(47);
    na_enum(bs_size);
    na_eputs(bufaddr(rv_m_nw));
    na_enum(rv_nwant);
    na_eput(47);
    na_enum(rv_ngot);
    na_eputs(bufaddr(rv_m_bf));
    na_enum(rv_bf_req);
    na_eput(47);
    na_enum(rv_bf_got);
    na_eput(47);
    na_enum(rv_bf_bad);
    na_eput(47);
    na_enum(rv_bf_err);
    na_eput(47);
    na_enum(rv_bf_skip);
    na_eputs(bufaddr(rv_m_lh));
    na_enum(rv_lhit);
    if rv_body_bad != 0 {
        na_eputs(bufaddr(rv_m_body));
        na_enum(rv_body_bad);
    }
    if rv_sy_req != 0 {
        na_eputs(bufaddr(rv_m_sy));
        na_enum(rv_sy_req);
        na_eput(47);
        na_enum(rv_sy_got);
        na_eput(47);
        na_enum(rv_sy_err);
        na_eput(47);
        na_enum(rv_sy_tmo);
        na_eput(47);
        na_enum(rv_sy_bad);
        na_eput(47);
        na_enum(rv_sy_app);
        if rv_sy_gap != 0 {
            na_eputs(bufaddr(rv_m_sygap));
            na_enum(rv_sy_gap);
        }
    }
    return 0;
}

// A Notarized response for entry e at m + rv_off (rv_len bytes): the
// notarization of the wanted round, then the block it names. 1 ok (rv_ncl
// the notarization's length; rv_got_dig the block's digest).
fn rv_split_notar(m: u64, e: u64) -> u64 {
    let end = rv_off + rv_len;
    pp_pos = rv_off;
    let ep = pp_varint(m, end, 64);
    if pp_err == 1 {
        return 0;
    }
    let v = pp_varint(m, end, 64);
    if pp_err == 1 {
        return 0;
    }
    pp_varint(m, end, 64);
    if pp_err == 1 {
        return 0;
    }
    let dg = pp_pos;
    if ep != rv_wep[e] || v != rv_wview[e] || dg + 32 + 96 >= end {
        return 0;
    }
    let ncl = dg + 32 + 96 - rv_off;
    if rv_block_hash(m + rv_off + ncl, rv_len - ncl, rv_got_dig) == 0 {
        return 0;
    }
    let ok = rv_body_ok(m + rv_off + ncl, rv_len - ncl);
    if ok == 0 {
        rv_body_bad = rv_body_bad + 1;
        return 0;
    }
    if rv_eq(rv_got_dig, m + dg) == 0 {
        return 0;
    }
    rv_ncl = rv_ncl_ok(ok, ncl);
    return 1;
}

@run fn rv_on_msg(from: u64, m: u64, n: u64, now: u64) -> u64 {
    rv_print('<', from, m, n);
    if rv_decode(m, n) == 0 {
        return 0;
    }
    if rv_kind == 0 {
        rv_serve(from, m);
        return 0;
    }
    if rv_sy_on == 1 && rv_sy_resp(from, m, now) == 1 {
        return 0;
    }
    if rv_bf_st == 2 && rv_bf_rid == rv_id && rv_bf_peer == from {
        if rv_kind == 2 {
            rv_bf_err = rv_bf_err + 1;
            rv_bf_fail(now);
            return 0;
        }
        rv_resps = rv_resps + 1;
        if rv_bf_check(m) == 0 {
            rv_bf_bad = rv_bf_bad + 1;
            rv_bf_fail(now);
            return 0;
        }
        rv_bf_st = 3;
        return 4;
    }
    let e = 0;
    while e < RV_W fuel RV_W {
        if rv_st[e] == 2 && rv_rid[e] == rv_id && rv_peer[e] == from {
            break;
        }
        e = e + 1;
    }
    if e == RV_W {
        // a late answer (after its timeout): still taken when it is a
        // wanted block, which its hash decides
        if rv_kind != 1 || rv_block_hash(m + rv_off, rv_len, rv_got_dig) == 0 {
            return 0;
        }
        e = rv_find(rv_got_dig);
        if e == U64_ALL {
            return 0;
        }
        let ok = rv_body_ok(m + rv_off, rv_len);
        if ok == 0 {
            rv_body_bad = rv_body_bad + 1;
            return 0;
        }
        rv_late = rv_late + 1;
        return rv_take(ok, e);
    }
    if rv_kind == 2 {
        rv_errs = rv_errs + 1;
        rv_retry(e, now);
        return 0;
    }
    rv_resps = rv_resps + 1;
    if rv_wkind[e] == 2 {
        if rv_split_notar(m, e) == 0 {
            rv_bad = rv_bad + 1;
            rv_retry(e, now);
            return 0;
        }
        rv_ngot = rv_ngot + 1;
        rv_st[e] = 0;
        return 3;
    }
    if rv_block_hash(m + rv_off, rv_len, rv_got_dig) == 0 || rv_eq(rv_got_dig, rv_dig + 32 * e) == 0 {
        rv_bad = rv_bad + 1;
        rv_retry(e, now);
        return 0;
    }
    let ok = rv_body_ok(m + rv_off, rv_len);
    if ok == 0 {
        rv_body_bad = rv_body_bad + 1;
        rv_bad = rv_bad + 1;
        rv_retry(e, now);
        return 0;
    }
    return rv_take(ok, e);
}


// --- catch-up: Finalized{h} over a window ---------------------------------------

// rv_sy_set(base, tip) names the next height the node applies and the
// digest of the block below it (base 0: not behind, nothing asked). Every
// height base .. base + RV_SY_W - 1 is asked for with Finalized{h}, lowest
// first, each from one connected member (the one with the fewest in
// flight, at most RV_SY_PINF each), another after an Error, a bad answer
// or RV_TMO; a height every member answered Error for (not finalized yet)
// waits RV_SY_BACK ms. Members are paced (rv_sy_room): Tempo's marshal
// channel quota (8 messages per second to each peer) drops what a Rust
// validator would send past it, so each member starts at RV_SY_RATE per
// second and doubles every RV_SY_RAMP ms until one is dropped (a timeout,
// or a later request answered first), then stays at RV_SY_RATE. A member that sent a bad answer (a block that does not
// hash or link, a finalization the caller refused) is not asked again
// while another one is not. A response is kept when its block hashes to the
// finalization's payload and is at the height; rv_sy_ready hands out the
// one at base once its parent is tip; the caller checks the certificate
// (BLS, payload) and applies the block, then rv_sy_done(ok, now): ok
// stores it with its finalization (the store then answers Finalized for
// it) and moves base up, else it is asked of another member.
//   rv_sy_ready(now) -> 1        rv_sy_c (rv_sy_cl bytes: the finalization
//                                without its tag), rv_sy_b (rv_sy_bl bytes:
//                                the block), rv_sy_d its digest, for height
//                                rv_sy_base
//   rv_sy_run(now, max) -> k     k held heights from base on that link up
//                                (their finalizations checked as one batch,
//                                cwv_batch_*); 0 while a run shorter than
//                                max waits for answers in flight (at most
//                                RV_SY_HOLD ms after base arrived);
//                                rv_sy_pick_at(i) points rv_sy_c .. rv_sy_d
//                                at base + i
// Counters: rv_sy_req, rv_sy_got, rv_sy_err, rv_sy_tmo, rv_sy_bad,
// rv_sy_app (applied).
//
// A height no member holds a finalization for (finalized only as an
// ancestor of a later finalized block, so no finalization of it exists:
// every member answers Error) while the height above it is held: its
// digest is the parent hash of that block, so the slot asks for the block
// by digest (Block key) instead, and a block that hashes to the digest at
// the height is held without a finalization (rv_sy_scl 0). The caller
// commits it only inside a run whose top finalization it checks, as it
// commits every block below a run's top (counter rv_sy_gap).

const RV_SY_W = 64;
const RV_SY_PINF = 16;
const RV_SY_RATE = 7;
const RV_SY_BURST = 6;
const RV_SY_BACK = 500;
const RV_SY_SLOT = 132096;

var rv_sy_on: u64;
var rv_sy_base: u64;
var rv_sy_tip: u64;
var rv_sy_buf: u64;
var rv_sy_dig: u64;
var rv_sy_h: [u64; RV_SY_W];
var rv_sy_st: [u64; RV_SY_W];
var rv_sy_at: [u64; RV_SY_W];
var rv_sy_rid: [u64; RV_SY_W];
var rv_sy_peer: [u64; RV_SY_W];
var rv_sy_dl: [u64; RV_SY_W];
var rv_sy_tried: [u64; RV_SY_W];
var rv_sy_scl: [u64; RV_SY_W];
var rv_sy_sbl: [u64; RV_SY_W];
var rv_sy_pin: [u64; NP_MAX];
var rv_sy_lim: [u64; NP_MAX];
var rv_sy_tok: [u64; NP_MAX];
var rv_sy_tt: [u64; NP_MAX];
var rv_sy_shun: [u64; NP_MAX];
var rv_sy_rate: [u64; NP_MAX];
var rv_sy_since: [u64; NP_MAX];
const RV_SY_RAMP = 500;
const RV_SY_FREE = 448;
const RV_SY_LATE = 300;
var rv_sy_hat: [u64; RV_SY_W];
var rv_sy_bd: [u64; RV_SY_W];      // 1: asked by digest (rv_sy_dig), no finalization
var rv_sy_round: [u64; RV_SY_W];   // times every member was asked
var rv_sy_gap: u64;
var rv_sy_hb: u64;                 // 32: a gap block's hash
var rv_m_sygap: [u8; 16] = " sync gap ";
const RV_SY_HOLD = 50;
var rv_sy_c: u64;
var rv_sy_cl: u64;
var rv_sy_b: u64;
var rv_sy_bl: u64;
var rv_sy_d: u64;
var rv_sy_req: u64;
var rv_sy_got: u64;
var rv_sy_err: u64;
var rv_sy_tmo: u64;
var rv_sy_bad: u64;
var rv_sy_app: u64;
var rv_m_sy: [u8; 48] = " sync req/got/err/tmo/bad/applied ";

fn rv_sy_set(base: u64, tip: u64) -> u64 {
    if base == 0 {
        if rv_sy_on == 1 {
            let s = 0;
            while s < RV_SY_W fuel RV_SY_W {
                rv_sy_st[s] = 0;
                s = s + 1;
            }
            let i = 0;
            while i < NP_MAX fuel NP_MAX {
                rv_sy_pin[i] = 0;
                i = i + 1;
            }
        }
        rv_sy_on = 0;
        return 0;
    }
    if rv_sy_buf == 0 {
        rv_sy_buf = arena_alloc(RV_SY_SLOT * RV_SY_W);
        rv_sy_dig = arena_alloc(32 * RV_SY_W);
        rv_sy_tip = arena_alloc(32);
        rv_sy_hb = arena_alloc(32);
    }
    rv_sy_on = 1;
    rv_sy_base = base;
    rv_cpy(rv_sy_tip, tip, 32);
    return 1;
}

// Member i's pacing: 1 when a request may go to it now. A member starts
// at RV_SY_RATE requests per second (burst RV_SY_BURST), doubled every
// RV_SY_RAMP ms until RV_SY_FREE (then only RV_SY_PINF in flight bounds
// it); one that dropped a request (rv_sy_drop) stays at RV_SY_RATE.
fn rv_sy_room(i: u64, now: u64) -> u64 {
    if rv_sy_pin[i] >= RV_SY_PINF {
        return 0;
    }
    if rv_sy_rate[i] == 0 {
        rv_sy_rate[i] = RV_SY_RATE;
        rv_sy_since[i] = now;
        rv_sy_tok[i] = 1000 * RV_SY_BURST;
        rv_sy_tt[i] = now;
    }
    if rv_sy_lim[i] == 0 && rv_sy_rate[i] < RV_SY_FREE && now >= rv_sy_since[i] + RV_SY_RAMP {
        rv_sy_rate[i] = 2 * rv_sy_rate[i];
        rv_sy_since[i] = now;
    }
    if rv_sy_rate[i] >= RV_SY_FREE {
        return 1;
    }
    // tokens in thousandths
    let burst = rv_sy_rate[i] / 4;
    if burst < RV_SY_BURST {
        burst = RV_SY_BURST;
    }
    let t = rv_sy_tok[i] + (now - rv_sy_tt[i]) * rv_sy_rate[i];
    if t > 1000 * burst {
        t = 1000 * burst;
    }
    rv_sy_tok[i] = t;
    rv_sy_tt[i] = now;
    return t >= 1000;
}

// Slot s's request was dropped (timed out, or a later one to the same
// member was answered RV_SY_LATE ms after it was sent): its member is paced
// at RV_SY_RATE from now on; another member is asked.
fn rv_sy_drop(s: u64, now: u64) -> u64 {
    rv_sy_tmo = rv_sy_tmo + 1;
    let p = rv_sy_peer[s];
    if rv_sy_pin[p] > 0 {
        rv_sy_pin[p] = rv_sy_pin[p] - 1;
    }
    if rv_sy_lim[p] == 0 || rv_sy_rate[p] != RV_SY_RATE {
        rv_sy_lim[p] = 1;
        rv_sy_rate[p] = RV_SY_RATE;
        rv_sy_tok[p] = 0;
        rv_sy_tt[p] = now;
    }
    rv_sy_fail(s, now);
    return 0;
}

// A request went to member i (any key: they share its quota).
fn rv_sy_spend(i: u64, now: u64) -> u64 {
    if i >= NP_MAX || rv_sy_rate[i] == 0 || rv_sy_rate[i] >= RV_SY_FREE {
        return 0;
    }
    rv_sy_room(i, now);
    if rv_sy_tok[i] >= 1000 {
        rv_sy_tok[i] = rv_sy_tok[i] - 1000;
    } else {
        rv_sy_tok[i] = 0;
    }
    return 0;
}

// The member slot s asks next: connected, not asked yet for it, with room,
// the fewest in flight. U64_ALL none now; every connected member asked:
// the height waits RV_SY_BACK ms.
fn rv_sy_pick(s: u64, now: u64) -> u64 {
    let best = U64_ALL;
    let open = 0;
    let i = 0;
    while i < np_n fuel NP_MAX {
        if i != np_me && np_fd[i] != U64_ALL && ((rv_sy_tried[s] >> i) & 1) == 0 && rv_sy_shun[i] == 0 {
            open = open + 1;
            if rv_sy_room(i, now) == 1 && (best == U64_ALL || rv_sy_pin[i] < rv_sy_pin[best]) {
                best = i;
            }
        }
        i = i + 1;
    }
    if open == 0 {
        rv_sy_tried[s] = 0;
        rv_sy_at[s] = now + RV_SY_BACK;
        rv_sy_round[s] = rv_sy_round[s] + 1;
    }
    return best;
}

// The member that answered slot s sent a bad finalization or block: not
// asked again while another connected member is not shunned.
fn rv_sy_shun_peer(s: u64) -> u64 {
    rv_sy_shun[rv_sy_peer[s]] = 1;
    let i = 0;
    while i < np_n fuel NP_MAX {
        if i != np_me && np_fd[i] != U64_ALL && rv_sy_shun[i] == 0 {
            return 0;
        }
        i = i + 1;
    }
    i = 0;
    while i < NP_MAX fuel NP_MAX {
        rv_sy_shun[i] = 0;
        i = i + 1;
    }
    return 0;
}

fn rv_sy_fail(s: u64, now: u64) -> u64 {
    rv_sy_tried[s] = rv_sy_tried[s] | (1 << rv_sy_peer[s]);
    rv_sy_st[s] = 1;
    rv_sy_at[s] = now;
    return 0;
}

@run fn rv_sy_tick(now: u64) -> u64 {
    if rv_sy_on == 0 {
        return 0;
    }
    let k = 0;
    while k < RV_SY_W fuel RV_SY_W {
        let h = rv_sy_base + k;
        let s = h % RV_SY_W;
        if rv_sy_st[s] == 2 && rv_sy_h[s] == h && now >= rv_sy_dl[s] {
            rv_sy_drop(s, now);
        }
        if rv_sy_h[s] != h || rv_sy_st[s] == 0 {
            if rv_sy_st[s] == 2 && rv_sy_pin[rv_sy_peer[s]] > 0 {
                rv_sy_pin[rv_sy_peer[s]] = rv_sy_pin[rv_sy_peer[s]] - 1;
            }
            rv_sy_h[s] = h;
            rv_sy_st[s] = 1;
            rv_sy_at[s] = now;
            rv_sy_tried[s] = 0;
            rv_sy_bd[s] = 0;
            rv_sy_round[s] = 0;
        }
        // a height no member has a finalization for, the height above it
        // held: ask for its block by digest (a run of such heights fills
        // from the top down)
        if k + 1 < RV_SY_W && rv_sy_st[s] == 1 && rv_sy_bd[s] == 0 && rv_sy_round[s] > 0 {
            let s1 = (h + 1) % RV_SY_W;
            let p1 = rv_sy_buf + RV_SY_SLOT * s1;
            if rv_sy_st[s1] == 3 && rv_sy_h[s1] == h + 1 && rv_binfo(p1 + rv_sy_scl[s1], rv_sy_sbl[s1]) == 1 && rv_bh == h + 1 {
                rv_cpy(rv_sy_dig + 32 * s, rv_bpar, 32);
                rv_sy_bd[s] = 1;
                rv_sy_tried[s] = 0;
                rv_sy_at[s] = now;
            }
        }
        if rv_sy_st[s] == 1 && now >= rv_sy_at[s] {
            let p = rv_sy_pick(s, now);
            if p != U64_ALL {
                rv_nid = rv_nid + 1;
                let n = 0;
                if rv_sy_bd[s] == 1 {
                    n = rv_req_block(rv_tx, rv_nid, rv_sy_dig + 32 * s);
                } else {
                    n = rv_req_fin(rv_tx, rv_nid, h);
                }
                if rv_send(p, rv_tx, n) == 1 {
                    rv_sy_spend(p, now);
                    rv_sy_req = rv_sy_req + 1;
                    rv_sy_st[s] = 2;
                    rv_sy_rid[s] = rv_nid;
                    rv_sy_peer[s] = p;
                    rv_sy_dl[s] = now + RV_TMO;
                    rv_sy_pin[p] = rv_sy_pin[p] + 1;
                } else {
                    rv_sy_at[s] = now + RV_RETRY;
                }
            }
        }
        k = k + 1;
    }
    return 0;
}

// A channel-4 answer (rv_decode'd) to one of the window's requests: 1 when
// it was one (taken or refused), else 0. Taken late, after its timeout,
// while the height still waits.
@run fn rv_sy_resp(from: u64, m: u64, now: u64) -> u64 {
    let s = 0;
    while s < RV_SY_W fuel RV_SY_W {
        if (rv_sy_st[s] == 2 || rv_sy_st[s] == 1) && rv_sy_rid[s] == rv_id && rv_sy_peer[s] == from && rv_sy_h[s] >= rv_sy_base {
            break;
        }
        s = s + 1;
    }
    if s == RV_SY_W {
        return 0;
    }
    if rv_sy_st[s] == 2 {
        rv_sy_pin[from] = rv_sy_pin[from] - 1;
    }
    // earlier requests to the same member still unanswered: dropped
    let o = 0;
    while o < RV_SY_W fuel RV_SY_W {
        if o != s && rv_sy_st[o] == 2 && rv_sy_peer[o] == from && rv_sy_rid[o] < rv_id && now + RV_TMO >= rv_sy_dl[o] + RV_SY_LATE {
            rv_sy_drop(o, now);
        }
        o = o + 1;
    }
    if rv_kind == 2 {
        rv_sy_err = rv_sy_err + 1;
        rv_sy_fail(s, now);
        return 1;
    }
    let d = rv_sy_dig + 32 * s;
    if rv_sy_bd[s] == 1 {
        // a block by digest: it hashes to the digest and is at the height
        let b = m + rv_off;
        if rv_kind != 1 || rv_len > RV_BMAX || rv_block_hash(b, rv_len, rv_sy_hb) == 0 || rv_eq(rv_sy_hb, d) == 0 || rv_binfo(b, rv_len) == 0 || rv_bh != rv_sy_h[s] {
            rv_sy_bad = rv_sy_bad + 1;
            rv_sy_shun_peer(s);
            rv_sy_fail(s, now);
            return 1;
        }
        let ok = rv_body_ok(b, rv_len);
        if ok == 0 {
            rv_body_bad = rv_body_bad + 1;
            rv_sy_bad = rv_sy_bad + 1;
            rv_sy_shun_peer(s);
            rv_sy_fail(s, now);
            return 1;
        }
        return rv_sy_keep(ok, s, b, rv_len, now);
    }
    let ncl = rv_fin_split(m, rv_sy_h[s], d);
    if ncl == 0 || ncl > RV_CMAX || rv_len - ncl > RV_BMAX {
        rv_sy_bad = rv_sy_bad + 1;
        rv_sy_shun_peer(s);
        rv_sy_fail(s, now);
        return 1;
    }
    let bok = rv_fs_ok;
    if bok == 0 {
        rv_sy_bad = rv_sy_bad + 1;
        rv_sy_shun_peer(s);
        rv_sy_fail(s, now);
        return 1;
    }
    return rv_sy_keep_fin(bok, s, m + rv_off, ncl, rv_len, now);
}

// A finalization and its block (ncl and n - ncl bytes at m) for slot s,
// the block checked against its header (rv_fin_split).
fn rv_sy_keep_fin(ok: BodyOk, s: u64, m: u64, ncl: u64, n: u64, now: u64) -> u64 {
    rv_cpy(rv_sy_buf + RV_SY_SLOT * s, m, n);
    rv_sy_bok[s] = ok;
    rv_sy_scl[s] = ncl;
    rv_sy_sbl[s] = n - ncl;
    rv_sy_st[s] = 3;
    rv_sy_hat[s] = now;
    rv_sy_got = rv_sy_got + 1;
    return 1;
}

// A block by digest (slot s) that passed its checks, into its slot.
// Each slot's BodyOk, written with its state 3 (a block that passed), so a
// slot in state 3 holds the token of the block in it.
var rv_sy_bok: [BodyOk; RV_SY_W];

fn rv_sy_keep(ok: BodyOk, s: u64, b: u64, n: u64, now: u64) -> u64 {
    rv_cpy(rv_sy_buf + RV_SY_SLOT * s, b, n);
    rv_sy_bok[s] = ok;
    rv_sy_scl[s] = 0;
    rv_sy_sbl[s] = n;
    rv_sy_st[s] = 3;
    rv_sy_hat[s] = now;
    rv_sy_got = rv_sy_got + 1;
    rv_sy_gap = rv_sy_gap + 1;
    return 1;
}

fn rv_sy_ready(now: u64) -> u64 {
    if rv_sy_on == 0 {
        return 0;
    }
    let s = rv_sy_base % RV_SY_W;
    if rv_sy_st[s] != 3 || rv_sy_h[s] != rv_sy_base {
        return 0;
    }
    let p = rv_sy_buf + RV_SY_SLOT * s;
    rv_sy_c = p;
    rv_sy_cl = rv_sy_scl[s];
    rv_sy_b = p + rv_sy_cl;
    rv_sy_bl = rv_sy_sbl[s];
    rv_sy_d = rv_sy_dig + 32 * s;
    // its parent is the tip (a block finalized at the height links)
    if rv_binfo(rv_sy_b, rv_sy_bl) == 0 || rv_eq(rv_bpar, rv_sy_tip) == 0 {
        rv_sy_bad = rv_sy_bad + 1;
        rv_sy_shun_peer(s);
        rv_sy_fail(s, now);
        return 0;
    }
    return 1;
}

// The held heights from base on, each linking to the one below (base to
// the tip), at most max: a run whose finalizations can be checked as one
// batch. rv_sy_pick_at(k) then points rv_sy_c .. rv_sy_d at base + k.
@run fn rv_sy_run(now: u64, max: u64) -> u64 {
    if rv_sy_ready(now) == 0 {
        return 0;
    }
    let k = 1;
    while k < max && k < RV_SY_W fuel RV_SY_W {
        let h = rv_sy_base + k;
        let s = h % RV_SY_W;
        if rv_sy_st[s] != 3 || rv_sy_h[s] != h {
            break;
        }
        let p = rv_sy_buf + RV_SY_SLOT * s;
        if rv_binfo(p + rv_sy_scl[s], rv_sy_sbl[s]) == 0 || rv_eq(rv_bpar, rv_sy_dig + 32 * ((h - 1) % RV_SY_W)) == 0 {
            break;
        }
        k = k + 1;
    }
    // a short run waits (up to RV_SY_HOLD ms) while answers are in flight
    if k < max && now < rv_sy_hat[rv_sy_base % RV_SY_W] + RV_SY_HOLD {
        let s = 0;
        while s < RV_SY_W fuel RV_SY_W {
            if rv_sy_st[s] == 2 {
                return 0;
            }
            s = s + 1;
        }
    }
    return k;
}

fn rv_sy_pick_at(k: u64) -> u64 {
    let s = (rv_sy_base + k) % RV_SY_W;
    let p = rv_sy_buf + RV_SY_SLOT * s;
    rv_sy_c = p;
    rv_sy_cl = rv_sy_scl[s];
    rv_sy_b = p + rv_sy_cl;
    rv_sy_bl = rv_sy_sbl[s];
    rv_sy_d = rv_sy_dig + 32 * s;
    return s;
}

// The run of k held heights from the base cut after its last
// finalization: gap blocks (rv_sy_scl 0) are committed only below a
// finalization whose check vouches for them. The new length, 0 when the
// run holds none; rv_sy_rgap 1 when the cut run holds a gap block.
var rv_sy_rgap: u64;
@run @bound(1000) fn rv_sy_trim(k: u64) -> u64 {
    let last = 0;
    let j = 0;
    while j < k fuel RV_SY_W {
        if rv_sy_scl[(rv_sy_base + j) % RV_SY_W] != 0 {
            last = j + 1;
        }
        j = j + 1;
    }
    rv_sy_rgap = 0;
    j = 0;
    while j < last fuel RV_SY_W {
        if rv_sy_scl[(rv_sy_base + j) % RV_SY_W] == 0 {
            rv_sy_rgap = 1;
        }
        j = j + 1;
    }
    return last;
}

// The held height base + k answered badly (its finalization fails): its
// peer is shunned and the height asked again. 1 when it was held.
@run @bound(200) fn rv_sy_fail_at(k: u64, now: u64) -> u64 {
    let s = (rv_sy_base + k) % RV_SY_W;
    if rv_sy_on == 0 || k >= RV_SY_W || rv_sy_st[s] != 3 || rv_sy_h[s] != rv_sy_base + k {
        return 0;
    }
    rv_sy_bad = rv_sy_bad + 1;
    rv_sy_shun_peer(s);
    rv_sy_fail(s, now);
    return 1;
}

// The block at base (slot s) into the store, with cl bytes of its
// finalization (0: as an ancestor); only a block that passed its body
// check (a BodyOk) is stored on the catch-up path.
@run fn rv_sy_store(ok: BodyOk, s: u64, cl: u64) -> u64 {
    let p = rv_sy_buf + RV_SY_SLOT * s;
    return bs_put(rv_sy_base, rv_sy_dig + 32 * s, p, cl, p + rv_sy_scl[s], rv_sy_sbl[s]);
}

@run fn rv_sy_done(ok: u64, now: u64) -> u64 {
    let s = rv_sy_base % RV_SY_W;
    if rv_sy_on == 0 || rv_sy_st[s] != 3 {
        return 0;
    }
    if ok == 0 {
        rv_sy_bad = rv_sy_bad + 1;
        rv_sy_shun_peer(s);
        rv_sy_fail(s, now);
        return 0;
    }
    let bok = rv_sy_bok[s];
    if bok == 0 {
        rv_sy_fail(s, now);
        return 0;
    }
    if rv_sy_store(bok, s, rv_sy_scl[s]) == 1 {
        rv_fstored = rv_fstored + 1;
    }
    rv_bf_stored(rv_sy_base);
    rv_cpy(rv_sy_tip, rv_sy_dig + 32 * s, 32);
    rv_sy_st[s] = 0;
    rv_sy_base = rv_sy_base + 1;
    rv_sy_app = rv_sy_app + 1;
    return 1;
}


// --- deferred finalizations --------------------------------------------------------

// rv_sy_done_anc(now) applies the block at base as rv_sy_done(1) does but
// stores it as an ancestor (it answers Block, not Finalized) and keeps its
// finalization here, unchecked: a run's top finalization finalizes the
// blocks below it (they link by hash), so the caller BLS-checks only the
// top one while catching up and these later, as one batch, when it has
// time. RV_DV_N are kept, the oldest dropped past that (the store then
// holds them without a certificate).
//   rv_dv_count()                finalizations waiting
//   rv_dv_at(i) -> d             the i-th oldest: rv_dv_c (rv_dv_ccl
//                                bytes, without its tag), its height
//                                rv_dv_hh; d the digest stored at that
//                                height (the payload it must name), 0 when
//                                the store lost it
//   rv_dv_store(i) -> 1          stores the i-th with its finalization
//                                (checked by the caller)
//   rv_dv_pop(k)                 drops the k oldest
const RV_DV_N = 256;
const RV_DV_CL = 256;
var rv_dv_buf: u64;
var rv_dv_h: [u64; RV_DV_N];
var rv_dv_cl: [u64; RV_DV_N];
var rv_dv_head: u64;
var rv_dv_tail: u64;
var rv_dv_drop: u64;
var rv_dv_c: u64;
var rv_dv_ccl: u64;
var rv_dv_hh: u64;

fn rv_sy_done_anc(now: u64) -> u64 {
    let s = rv_sy_base % RV_SY_W;
    if rv_sy_on == 0 || rv_sy_st[s] != 3 {
        return 0;
    }
    let p = rv_sy_buf + RV_SY_SLOT * s;
    let bok = rv_sy_bok[s];
    if bok == 0 {
        rv_sy_fail(s, now);
        return 0;
    }
    rv_sy_store(bok, s, 0);
    if rv_sy_scl[s] == 0 {
        // a gap block: no finalization to check later
    } else if rv_sy_scl[s] <= RV_DV_CL {
        if rv_dv_buf == 0 {
            rv_dv_buf = arena_alloc(RV_DV_CL * RV_DV_N);
        }
        if rv_dv_head - rv_dv_tail == RV_DV_N {
            rv_dv_tail = rv_dv_tail + 1;
            rv_dv_drop = rv_dv_drop + 1;
        }
        let j = rv_dv_head % RV_DV_N;
        rv_cpy(rv_dv_buf + RV_DV_CL * j, p, rv_sy_scl[s]);
        rv_dv_cl[j] = rv_sy_scl[s];
        rv_dv_h[j] = rv_sy_base;
        rv_dv_head = rv_dv_head + 1;
    } else {
        rv_dv_drop = rv_dv_drop + 1;
    }
    rv_bf_stored(rv_sy_base);
    rv_cpy(rv_sy_tip, rv_sy_dig + 32 * s, 32);
    rv_sy_st[s] = 0;
    rv_sy_base = rv_sy_base + 1;
    rv_sy_app = rv_sy_app + 1;
    return 1;
}

fn rv_dv_count() -> u64 {
    return rv_dv_head - rv_dv_tail;
}

fn rv_dv_at(i: u64) -> u64 {
    let j = (rv_dv_tail + i) % RV_DV_N;
    rv_dv_c = rv_dv_buf + RV_DV_CL * j;
    rv_dv_ccl = rv_dv_cl[j];
    rv_dv_hh = rv_dv_h[j];
    let e = bs_by_height(rv_dv_hh);
    if e == U64_ALL {
        return 0;
    }
    return bs_edig + 32 * e;
}

fn rv_dv_store(i: u64) -> u64 {
    let d = rv_dv_at(i);
    if d == 0 {
        return 0;
    }
    let e = bs_by_height(rv_dv_hh);
    if bs_read(e, rv_lbuf) == 0 {
        return 0;
    }
    if bs_put(rv_dv_hh, rv_lbuf + 24, rv_dv_c, rv_dv_ccl, rv_lbuf + BS_HDR + bs_cl, bs_bl) == 1 {
        rv_fstored = rv_fstored + 1;
        return 1;
    }
    return 0;
}

fn rv_dv_pop(k: u64) -> u64 {
    if k > rv_dv_head - rv_dv_tail {
        k = rv_dv_head - rv_dv_tail;
    }
    rv_dv_tail = rv_dv_tail + k;
    return 0;
}

@legacy;
