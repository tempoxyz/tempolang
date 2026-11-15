// net/bstore.tl and net/resolver.tl serving history: the three marshal keys
// answered from the ring, the block store and the notarizations.
//
//   net_bstore DIR [CAPTURE]
//     builds a chain of TB_N synthetic Tempo blocks (TempoHeader around an
//     Ethereum header: parent hash, number, padding of varying length),
//     delivers each with its finalization (cw_encode_cert) the way the
//     validator does (block then certificate, certificate then block, some
//     heights without one: stored as ancestors), the last ones with their
//     notarizations, into a store at DIR/bstore-test.blocks; then:
//       history   500 Finalized{h}, 500 Block(d) and 300 Notarized{e, v}
//                 requests over the whole chain: every one answered with
//                 the exact bytes (Finalization || Block, decoded again with
//                 cw_decode_cert and rv_block_hash), Error only for heights
//                 stored without a certificate and views not kept
//       unknown   Block of an unknown digest, Finalized past the tip,
//                 Notarized of another epoch or an old view: Error
//       restart   the store reopened (ring emptied): re-indexed, the same
//                 answers, now all from the file
//       torn      a junk tail, a short body, a whole record with a bad
//                 checksum: each cut off at the next open, then a new
//                 record appended and found after another reopen
//       bounded   reopened with room for 256 entries: the newest are
//                 indexed and answer, the oldest are not
//       backfill  a second store holding heights 1..1000 and 1101..1200:
//                 the gap 1001..1100 is asked for with Finalized{h},
//                 highest first, one at a time, not while a block fetch
//                 is due; a forged certificate (rejected by the caller's
//                 check), a block that is not the payload, a block whose
//                 parent link breaks, an answer for another height and an
//                 Error are each refused and asked of the next peer; then
//                 every gap height answers Finalized exactly, and a wanted
//                 block the store holds comes from it (rv_local), not a
//                 fetch, and a walk back of 40 such blocks (each wanting
//                 its parent) drains 16 per turn, in order, across turns;
//                 then heights stored as ancestors (no
//                 certificate: Error for Finalized) are asked for again,
//                 a forged certificate and another block at the height
//                 refused, and every one answers Finalized exactly
//     CAPTURE (tests/net/resolver_p2p.txt): rv_binfo reads the height and
//     parent of every real Tempo block a Rust validator sent, and the
//     heights chain by parent hash.
// Counts on stdout; the reopen times on stderr.
//
//   net_bstore big DIR
//     blocks past the old 128 KiB limit (a tl proposer's block of some 1,300
//     load transactions, one near its 4 MiB cap): heights 1..TB_BIG, 2 and 5
//     over 128 KiB and 4 of 4,000,000 bytes, delivered block then
//     finalization (4: finalization first; 5: none, an ancestor 6
//     finalizes), 2 and 4 notarized; every Block(d), Finalized{h} (Error
//     for 5) and Notarized answered with the exact bytes, from the ring and
//     again from the store after a reopen with the ring emptied. Before the
//     limits rose, the ring and the store refused them and every key of
//     such a block answered Error (tempo's marshal could never backfill
//     it).
//
//   net_bstore dump JOURNAL
//     opens a validator's store (JOURNAL.blocks) and answers Finalized{h}
//     for every height from 0 up to the highest indexed: prints "h CERT
//     DIGEST" (the Finalization part of the response in hex, the block's
//     hash) or "h -" (Error), to compare with what a Rust node holds
//     (consensus_getFinalization's certificate is hex(Finalization)).

const TB_N = 2000;
const TB_BCAP = 2048;
const TB_CCAP = 160;
const TB_NOTAR = 400;

var tb_off: [u64; TB_N + 2];
var tb_len: [u64; TB_N + 2];
var tb_clen: [u64; TB_N + 2];
var tb_has: [u64; TB_N + 2];
var tb_blk: u64;
var tb_dig: u64;
var tb_cert: u64;
var tb_ncert: u64;
var tb_nclen: [u64; TB_N + 2];
var tb_tmp: u64;
var tb_tmp2: u64;
var tb_req: u64;
var tb_dec: u64;
var tb_path: u64;
var tb_full: u64;
var tb_pass: u64;
var tb_fail: u64;
var tb_rng: u64;
var tb_name: [u8; 32] = "/bstore-test";
var tb_m_big: [u8; 8] = "big";
var tb_ext: [u8; 16] = ".blocks";

var tb_m_fin: [u8; 32] = "finalized answered";
var tb_m_fine: [u8; 32] = "finalized error (no cert)";
var tb_m_blk: [u8; 32] = "block answered";
var tb_m_not: [u8; 32] = "notarized answered";
var tb_m_note: [u8; 32] = "notarized error (old view)";
var tb_m_exact: [u8; 32] = "exact";
var tb_m_store: [u8; 32] = "stored records";
var tb_m_fstored: [u8; 32] = "stored with finalization";
var tb_m_anc: [u8; 32] = "stored as ancestors";
var tb_m_unk: [u8; 32] = "unknown keys answered error";
var tb_m_rest: [u8; 32] = "restart indexed";
var tb_m_rans: [u8; 32] = "restart answered exact";
var tb_m_torn: [u8; 32] = "torn tails cut";
var tb_m_nf: [u8; 32] = "notarized fetch checks";
var tb_m_bnd: [u8; 32] = "bounded indexed";
var tb_m_real: [u8; 32] = "real blocks read";
var tb_m_chain: [u8; 32] = "real blocks chained";
var tb_m_ms: [u8; 32] = "net_bstore: reopen ms ";
var tb_m_size: [u8; 16] = " bytes ";
var tb_m_rec: [u8; 16] = " records ";


// The test's certificates are synthetic (no signatures), so it stands in
// for consensus/verify.tl, the only file that makes a CertOk in a node.
sealed CertOk;

fn tb_cert_ok() -> CertOk {
    return 1;
}

fn tb_give_cert(m: u64, n: u64) -> u64 {
    let ok = tb_cert_ok();
    if ok == 1 {
        return rv_cert(ok, m, n);
    }
    return 0;
}

fn tb_check(ok: u64, id: u64) -> u64 {
    if ok != 0 {
        tb_pass = tb_pass + 1;
        return 0;
    }
    tb_fail = tb_fail + 1;
    put('F');
    put(' ');
    put_num(id);
    put(10);
    flush();
    return 0;
}

fn tb_word(s: u64, v: u64) -> u64 {
    let i = 0;
    while load8(s + i) != 0 fuel 64 {
        put(load8(s + i));
        i = i + 1;
    }
    put(' ');
    put_num(v);
    put(10);
    return 0;
}

fn tb_next() -> u64 {
    tb_rng = wadd(wmul(tb_rng, 6364136223846793005), 1442695040888963407);
    return tb_rng >> 33;
}

// --- the chain ------------------------------------------------------------------

// The extra data's length when not 0 (net_bstore big), else 20..619.
var tb_padover: u64;

// Block h (parent: block h - 1's digest, zero for 1) at tb_blk + tb_off[h].
fn tb_mkblock(h: u64, at: u64) -> u64 {
    let p = tb_tmp;
    let k = 0;
    // parent hash
    if h == 1 {
        store8(p, 0xa0);
        let i = 0;
        while i < 32 fuel 32 {
            store8(p + 1 + i, 0);
            i = i + 1;
        }
        k = 33;
    } else {
        k = rlp_put_bytes_s(p, 32 + 9, 0, tb_dig + 32 * (h - 1), 32);
    }
    // ommers hash, beneficiary, state, transactions, receipts roots
    let f = 0;
    while f < 5 fuel 5 {
        let w = 32;
        if f == 1 {
            w = 20;
        }
        store8(p + k, 0x80 + w);
        let i = 0;
        while i < w fuel 32 {
            store8(p + k + 1 + i, (h * 7 + f * 31 + i) & 255);
            i = i + 1;
        }
        // an empty body's ommers hash and transactions root (rv_body_ok)
        if f == 0 || f == 3 {
            store8(tb_tmp2, 0xc0 - (f / 3) * 0x40);
            keccak256(tb_tmp2, 1, p + k + 1);
        }
        k = k + 1 + w;
        f = f + 1;
    }
    // logs bloom (256 bytes), difficulty 0, number h
    store8(p + k, 0xb9);
    store8(p + k + 1, 1);
    store8(p + k + 2, 0);
    let i = 0;
    while i < 256 fuel 256 {
        store8(p + k + 3 + i, 0);
        i = i + 1;
    }
    k = k + 259;
    store8(p + k, 0x80);
    k = k + 1;
    k = k + rlp_put_u64_s(p + k, 9, 0, h);
    // gas limit, then extra data of varying length
    k = k + rlp_put_u64_s(p + k, 9, 0, 30000000);
    let pad = 20 + (h * 37) % 600;
    if tb_padover != 0 {
        pad = tb_padover;
    }
    let q = tb_tmp2;
    i = 0;
    while i < pad fuel 8388608 {
        store8(q + i, (h + i) & 255);
        i = i + 1;
    }
    k = k + rlp_put_bytes_s(p + k, pad + 9, 0, q, pad);
    // inner header list, then TempoHeader [gas, gas, millis, inner]
    let o = tb_tmp2;
    let j = 0;
    j = j + rlp_put_u64_s(o + j, 9, 0, 500000000);
    j = j + rlp_put_u64_s(o + j, 9, 0, 50000000);
    j = j + rlp_put_u64_s(o + j, 9, 0, h % 1000);
    j = j + rlp_put_hdr_s(o + j, 9, 0, 0xc0, k);
    rlp_copy(o + j, p, k);
    j = j + k;
    // block [header, [], []]
    let hl = rlp_put_hdr_len(j);
    let total = hl + j + 2;
    let b = at;
    let m = rlp_put_hdr_s(b, 9, 0, 0xc0, total);
    m = m + rlp_put_hdr_s(b + m, 9, 0, 0xc0, j);
    rlp_copy(b + m, o, j);
    m = m + j;
    store8(b + m, 0xc0);
    store8(b + m + 1, 0xc0);
    m = m + 2;
    return m;
}

fn tb_sig(h: u64, kind: u64, dst: u64) -> u64 {
    let i = 0;
    while i < 96 fuel 96 {
        store8(dst + i, (h * 13 + kind * 101 + i * 3) & 255);
        i = i + 1;
    }
    return 0;
}

fn tb_build() -> u64 {
    let off = 0;
    let h = 1;
    let s = arena_alloc(96);
    while h <= TB_N fuel TB_N {
        tb_off[h] = off;
        tb_len[h] = tb_mkblock(h, tb_blk + off);
        tb_check(rv_block_hash(tb_blk + off, tb_len[h], tb_dig + 32 * h), 1);
        off = off + tb_len[h];
        tb_sig(h, 2, s);
        tb_clen[h] = cw_encode_cert(tb_cert + TB_CCAP * h, VoteKind.Finalize, 0, h + 10, h + 9, tb_dig + 32 * h, s, s + 48);
        tb_sig(h, 0, s);
        tb_nclen[h] = cw_encode_cert(tb_ncert + TB_CCAP * h, VoteKind.Notarize, 0, h + 10, h + 9, tb_dig + 32 * h, s, s + 48);
        h = h + 1;
    }
    return off;
}

// Deliver every block as the validator would.
fn tb_deliver() -> u64 {
    let h = 1;
    while h <= TB_N fuel TB_N {
        let b = tb_blk + tb_off[h];
        let d = tb_dig + 32 * h;
        tb_has[h] = 1;
        if h % 5 == 3 {
            tb_give_cert(tb_cert + TB_CCAP * h, tb_clen[h]);
            rv_store(d, b, tb_len[h]);
        } else {
            rv_store(d, b, tb_len[h]);
            if h % 7 != 0 {
                tb_give_cert(tb_cert + TB_CCAP * h, tb_clen[h]);
            } else {
                tb_has[h] = 0;
            }
        }
        if h > TB_N - TB_NOTAR {
            tb_give_cert(tb_ncert + TB_CCAP * h, tb_nclen[h]);
        }
        h = h + 1;
    }
    return 0;
}

// --- requests -------------------------------------------------------------------

fn tb_req_block(id: u64, h: u64) -> u64 {
    return rv_req_block(tb_req, id, tb_dig + 32 * h);
}

fn tb_req_fin(id: u64, h: u64) -> u64 {
    rv_put_id(tb_req, id);
    store8(tb_req + 8, 0);
    store8(tb_req + 9, 1);
    return 10 + pp_put_varint(tb_req + 10, h);
}

fn tb_req_not(id: u64, ep: u64, v: u64) -> u64 {
    rv_put_id(tb_req, id);
    store8(tb_req + 8, 0);
    store8(tb_req + 9, 2);
    let k = 10 + pp_put_varint(tb_req + 10, ep);
    return k + pp_put_varint(tb_req + k, v);
}

// Answer the request in tb_req (k bytes); 1 response (payload at rv_tx +
// rv_off, rv_len bytes), 2 Error, 0 broken.
fn tb_ask(k: u64, id: u64) -> u64 {
    if rv_decode(tb_req, k) == 0 || rv_kind != 0 {
        return 0;
    }
    let n = rv_answer(tb_req);
    if rv_decode(rv_tx, n) == 0 || rv_id != id {
        return 0;
    }
    if rv_kind == 2 {
        return 2;
    }
    return rv_kind == 1;
}

// The payload is cert (without its tag) || block h, exactly; decoded again.
fn tb_exact_pair(h: u64, c: u64, cl: u64, kind: u64) -> u64 {
    let p = rv_tx + rv_off;
    let n = rv_len;
    if n != cl - 1 + tb_len[h] {
        return 0;
    }
    if ns_eq(p, c + 1, cl - 1) == 0 || ns_eq(p + cl - 1, tb_blk + tb_off[h], tb_len[h]) == 0 {
        return 0;
    }
    // the first part alone is one certificate of the kind, for block h
    store8(tb_dec, kind);
    rv_cpy(tb_dec + 1, p, cl - 1);
    if cw_decode_cert(tb_dec, cl) != 1 || cw_kind != kind || cw_view != h + 10 || cw_parent != h + 9 {
        return 0;
    }
    let dg = arena_tmp32();
    if rv_block_hash(p + cl - 1, n - (cl - 1), dg) == 0 || rv_eq(dg, cw_payload) == 0 || rv_eq(dg, tb_dig + 32 * h) == 0 {
        return 0;
    }
    if rv_binfo(p + cl - 1, n - (cl - 1)) == 0 || rv_bh != h {
        return 0;
    }
    return 1;
}

var tb_t32: u64;
fn arena_tmp32() -> u64 {
    if tb_t32 == 0 {
        tb_t32 = arena_alloc(32);
    }
    return tb_t32;
}

fn tb_exact_block(h: u64) -> u64 {
    return rv_len == tb_len[h] && ns_eq(rv_tx + rv_off, tb_blk + tb_off[h], tb_len[h]) == 1;
}

var tb_fin_ok: u64;
var tb_fin_err: u64;
var tb_blk_ok: u64;
var tb_exact: u64;

// nf Finalized and nb Block requests at random heights; checks each.
fn tb_history(nf: u64, nb: u64, seed: u64) -> u64 {
    tb_rng = seed;
    tb_fin_ok = 0;
    tb_fin_err = 0;
    tb_blk_ok = 0;
    tb_exact = 0;
    let i = 0;
    while i < nf fuel 100000 {
        let h = 1 + tb_next() % TB_N;
        let r = tb_ask(tb_req_fin(1000 + i, h), 1000 + i);
        if r == 1 {
            tb_fin_ok = tb_fin_ok + 1;
            if tb_has[h] == 1 && tb_exact_pair(h, tb_cert + TB_CCAP * h, tb_clen[h], VoteKind.Finalize) == 1 {
                tb_exact = tb_exact + 1;
            }
        } else if r == 2 && tb_has[h] == 0 {
            tb_fin_err = tb_fin_err + 1;
        }
        i = i + 1;
    }
    i = 0;
    while i < nb fuel 100000 {
        let h = 1 + tb_next() % TB_N;
        if tb_ask(tb_req_block(5000 + i, h), 5000 + i) == 1 {
            tb_blk_ok = tb_blk_ok + 1;
            tb_exact = tb_exact + tb_exact_block(h);
        }
        i = i + 1;
    }
    return 0;
}

fn tb_append(m: u64, n: u64) -> u64 {
    // O_WRONLY | O_APPEND
    let fd = syscall6(SYS_OPEN, tb_full, 1025, 420, 0, 0, 0);
    if sk_bad(fd) {
        return 0;
    }
    syscall6(SYS_WRITE, fd, m, n, 0, 0, 0);
    sys_close(fd);
    return 1;
}

fn tb_reopen() -> u64 {
    if bs_fd != 0 {
        sys_close(bs_fd);
        bs_fd = 0;
    }
    return bs_open(tb_full, RV_SCAP);
}

// --- the real blocks of a live capture ----------------------------------------------

fn tb_hexval(c: u64) -> u64 {
    if c >= 97 {
        return c - 87;
    }
    return c - 48;
}

fn tb_real(path: u64) -> u64 {
    let cap = 16777216;
    let f = arena_alloc(cap);
    let fl = sys_read_file(path, f, cap);
    let m = arena_alloc(1048576);
    let hs = arena_alloc(8 * 64);
    let ds = arena_alloc(32 * 64);
    let ps = arena_alloc(32 * 64);
    let nr = 0;
    let p = 0;
    while p < fl fuel 1048576 {
        let e = p;
        while e < fl && load8(f + e) != 10 fuel 16777216 {
            e = e + 1;
        }
        if e - p > 6 && load8(f + p) == 'Q' && load8(f + p + 2) == '<' {
            let q = p + 4;
            while load8(f + q) != ' ' fuel 8 {
                q = q + 1;
            }
            q = q + 1;
            let n = 0;
            while q + 1 < e fuel 16777216 {
                store8(m + n, tb_hexval(load8(f + q)) * 16 + tb_hexval(load8(f + q + 1)));
                n = n + 1;
                q = q + 2;
            }
            if rv_decode(m, n) == 1 && rv_kind == 1 && nr < 64 {
                tb_check(rv_binfo(m + rv_off, rv_len), 60);
                rv_block_hash(m + rv_off, rv_len, ds + 32 * nr);
                store64(hs + 8 * nr, rv_bh);
                rv_cpy(ps + 32 * nr, rv_bpar, 32);
                nr = nr + 1;
            }
        }
        p = e + 1;
    }
    // each block whose parent is also in the capture is one height above it
    let ch = 0;
    let i = 0;
    while i < nr fuel 64 {
        let j = 0;
        while j < nr fuel 64 {
            if rv_eq(ps + 32 * i, ds + 32 * j) == 1 && load64(hs + 8 * i) == load64(hs + 8 * j) + 1 {
                ch = ch + 1;
            }
            j = j + 1;
        }
        i = i + 1;
    }
    tb_word(bufaddr(tb_m_real), nr);
    tb_word(bufaddr(tb_m_chain), ch);
    tb_check(nr > 0 && ch + 1 >= nr / 2, 61);
    return 0;
}

var tb_m_dump: [u8; 8] = "dump";
var tb_gname: [u8; 16] = "/bstore-gap";
var tb_m_bfq: [u8; 32] = "backfill requests";
var tb_m_bfs: [u8; 32] = "backfill heights stored";
var tb_m_bfr: [u8; 32] = "backfill refused";
var tb_m_bfe: [u8; 32] = "backfill errors";
var tb_m_bfa: [u8; 32] = "backfill answered exact";
var tb_m_lh: [u8; 32] = "store hits";
var tb_m_anq: [u8; 32] = "ancestor requests";
var tb_m_anc2: [u8; 48] = "ancestor certificates added";

// The response to the backfill request in flight: id, then cert (cl bytes
// with its tag, which is dropped) and block b (bl bytes); its length.
fn tb_bf_resp(out: u64, c: u64, cl: u64, b: u64, bl: u64) -> u64 {
    rv_put_id(out, rv_bf_rid);
    store8(out + 8, 1);
    let k = 9 + pp_put_varint(out + 9, cl - 1 + bl);
    rv_cpy(out + k, c + 1, cl - 1);
    rv_cpy(out + k + cl - 1, b, bl);
    return k + cl - 1 + bl;
}

// The caller's certificate check: the bytes are height h's finalization.
fn tb_bf_certok(m: u64, h: u64) -> u64 {
    return rv_ncl == tb_clen[h] - 1 && ns_eq(m + rv_off, tb_cert + TB_CCAP * h + 1, rv_ncl) == 1;
}

// Heights 1201..1219 stored as ancestors of 1220 (no certificate: they
// answer Error for Finalized) are asked for again with Finalized{h},
// highest first: a forged certificate (the caller's check) and another
// block at the height (same parent and height, so it links; the certificate
// names it) are refused; then every one answers Finalized exactly.
fn tb_ancestors(t: u64, resp: u64, alt: u64, altc: u64, sig: u64) -> u64 {
    let i = 0;
    while i < RV_NS fuel RV_NS {
        rv_slen[i] = 0;
        i = i + 1;
    }
    let h = 1201;
    while h <= 1220 fuel 20 {
        rv_store(tb_dig + 32 * h, tb_blk + tb_off[h], tb_len[h]);
        h = h + 1;
    }
    tb_give_cert(tb_cert + TB_CCAP * 1220, tb_clen[1220]);
    let e = bs_by_height(1210);
    let noc = e != U64_ALL && bs_ecl(e) == 0 && bs_ecl(bs_by_height(1220)) != 0;
    noc = noc && tb_ask(tb_req_fin(30000, 1210), 30000) == 2;
    tb_check(noc && rv_bf_cur == 1219 && rv_bf_floor == 1201, 76);
    let got0 = rv_bf_got;
    let nreq = 0;
    let refused = 0;
    let order = 1;
    let want = 1219;
    let now = t;
    let steps = 0;
    while steps < 100 fuel 100 {
        steps = steps + 1;
        now = now + 50;
        let k = rv_bf_next_req(now);
        if k == 0 {
            break;
        }
        nreq = nreq + 1;
        if rv_decode(rv_tx, k) != 1 || rv_ksub != 1 || rv_kh != want {
            order = 0;
        }
        h = rv_kh;
        let pr = 1;
        if (rv_bf_tried & 2) != 0 {
            pr = 2;
        }
        rv_bf_tried = rv_bf_tried | (1 << pr);
        rv_bf_st = 2;
        rv_bf_peer = pr;
        rv_bf_dl = now + RV_TMO;
        let b = tb_blk + tb_off[h];
        let bl = tb_len[h];
        let n = 0;
        if pr == 1 && h == 1219 {
            tb_sig(h, 6, sig);
            let cl = cw_encode_cert(altc, VoteKind.Finalize, 0, h + 10, h + 9, tb_dig + 32 * h, sig, sig + 48);
            n = tb_bf_resp(resp, altc, cl, b, bl);
        } else if pr == 1 && h == 1215 {
            // the last extra data byte flipped: same parent and height
            rv_cpy(alt, b, bl);
            store8(alt + bl - 3, load8(alt + bl - 3) ^ 1);
            let ad = arena_tmp32();
            rv_block_hash(alt, bl, ad);
            tb_sig(h, 2, sig);
            let cl = cw_encode_cert(altc, VoteKind.Finalize, 0, h + 10, h + 9, ad, sig, sig + 48);
            n = tb_bf_resp(resp, altc, cl, alt, bl);
        } else {
            n = tb_bf_resp(resp, tb_cert + TB_CCAP * h, tb_clen[h], b, bl);
        }
        let r = rv_on_msg(pr, resp, n, now);
        if r == 4 {
            if tb_bf_certok(resp, h) == 1 {
                rv_bf_store(resp);
                want = want - 1;
            } else {
                rv_bf_reject(now);
                refused = refused + 1;
            }
        } else if r == 0 {
            refused = refused + 1;
        }
    }
    tb_word(bufaddr(tb_m_anq), nreq);
    tb_word(bufaddr(tb_m_anc2), rv_bf_cert);
    tb_word(bufaddr(tb_m_bfr), refused);
    tb_check(order == 1 && nreq == 21 && refused == 2 && rv_bf_got == got0 + 19 && rv_bf_cert == 19, 77);
    let ex = 0;
    h = 1201;
    while h <= 1220 fuel 20 {
        if tb_ask(tb_req_fin(30000 + h, h), 30000 + h) == 1 {
            ex = ex + tb_exact_pair(h, tb_cert + TB_CCAP * h, tb_clen[h], VoteKind.Finalize);
        }
        h = h + 1;
    }
    tb_word(bufaddr(tb_m_bfa), ex);
    tb_check(ex == 20, 78);
    return 0;
}

// A walk back through the store longer than one turn's budget: the
// validator feeds each block rv_local returns, which wants its parent (held
// too). Drained RV_LOCAL_TICK per turn, as the driver's loop does, the
// queue still holds the next parent after a full turn (a loop that drains
// it to empty under fuel RV_LOCAL_TICK traps there), and every block of the
// walk arrives once, in order, over the following turns.
fn tb_local_walk() -> u64 {
    let i = 0;
    while i < RV_NS fuel RV_NS {
        rv_slen[i] = 0;
        i = i + 1;
    }
    let top = 1100;
    let walk = 40;
    rv_want(tb_dig + 32 * top, 0);
    let next = top;
    let got = 0;
    let order = 1;
    let turns = 0;
    let full = 0;
    while turns < walk fuel 64 {
        let nl = 0;
        while nl < RV_LOCAL_TICK fuel RV_LOCAL_TICK {
            if rv_local() == 0 {
                break;
            }
            if ns_eq(rv_got_dig, tb_dig + 32 * next, 32) == 0 || rv_llen != tb_len[next] {
                order = 0;
            }
            got = got + 1;
            if got < walk {
                rv_want(tb_dig + 32 * (next - 1), 0);
            }
            next = next - 1;
            nl = nl + 1;
        }
        turns = turns + 1;
        if nl == RV_LOCAL_TICK && rv_lqt < rv_lqh {
            full = full + 1;
        }
        if nl == 0 {
            break;
        }
    }
    tb_check(order == 1 && got == walk && next == top - walk, 79);
    tb_check(full >= 2 && turns >= 3 && rv_lqt == rv_lqh, 80);
    return 0;
}

fn tb_backfill(dir: u64, dl: u64) -> u64 {
    if bs_fd != 0 {
        sys_close(bs_fd);
        bs_fd = 0;
    }
    let p = arena_alloc(dl + 64);
    rv_cpy(p, dir, dl);
    rv_cpy(p + dl, bufaddr(tb_gname), 11);
    store8(p + dl + 11, 0);
    let full = arena_alloc(dl + 64);
    rv_cpy(full, p, dl + 11);
    rv_cpy(full + dl + 11, bufaddr(tb_ext), 8);
    syscall6(87, full, 0, 0, 0, 0, 0);
    let i = 0;
    while i < RV_NS fuel RV_NS {
        rv_slen[i] = 0;
        i = i + 1;
    }
    rv_bf_top = 0;
    rv_bf_cur = 0;
    rv_bf_phi = 0;
    rv_bf_st = 0;
    tb_check(rv_open(p), 70);
    let h = 1;
    while h <= 1200 fuel 1200 {
        if h <= 1000 || h > 1100 {
            rv_store(tb_dig + 32 * h, tb_blk + tb_off[h], tb_len[h]);
            tb_give_cert(tb_cert + TB_CCAP * h, tb_clen[h]);
        }
        h = h + 1;
    }
    tb_check(bs_n == 1100 && rv_bf_top == 1200 && rv_bf_cur == 1100 && rv_bf_floor == 1001, 71);
    // three members; we are 0
    np_n = 3;
    np_me = 0;
    np_fd[1] = 7;
    np_fd[2] = 7;
    let resp = arena_alloc(8192);
    let alt = arena_alloc(TB_BCAP);
    let altc = arena_alloc(TB_CCAP);
    let sig = arena_alloc(96);
    let now = 1000;
    let nreq = 0;
    let order = 1;
    let refused = 0;
    let errs = 0;
    let want = 1100;
    // a block fetch due holds backfill back
    let x = arena_tmp32();
    i = 0;
    while i < 32 fuel 32 {
        store8(x + i, 3 * i + 5);
        i = i + 1;
    }
    rv_want(x, 0);
    tb_check(rv_bf_next_req(now) == 0, 72);
    rv_have(x);
    let steps = 0;
    while steps < 400 fuel 400 {
        steps = steps + 1;
        now = now + 50;
        let k = rv_bf_next_req(now);
        if k == 0 {
            break;
        }
        nreq = nreq + 1;
        if rv_decode(rv_tx, k) != 1 || rv_ksub != 1 {
            order = 0;
        }
        h = rv_kh;
        if h != want {
            order = 0;
        }
        // not again before the gap, nor while one is in flight
        let pr = 1;
        if (rv_bf_tried & 2) != 0 {
            pr = 2;
        }
        rv_bf_tried = rv_bf_tried | (1 << pr);
        rv_bf_st = 2;
        rv_bf_peer = pr;
        rv_bf_dl = now + RV_TMO;
        if rv_bf_next_req(now + 1) != 0 {
            order = 0;
        }
        let b = tb_blk + tb_off[h];
        let bl = tb_len[h];
        let n = 0;
        let first = pr == 1;
        if first == 1 && h == 1100 {
            // forged certificate: other signature bytes
            tb_sig(h, 5, sig);
            let cl = cw_encode_cert(altc, VoteKind.Finalize, 0, h + 10, h + 9, tb_dig + 32 * h, sig, sig + 48);
            n = tb_bf_resp(resp, altc, cl, b, bl);
        } else if first == 1 && h == 1090 {
            // the block is not the payload
            n = tb_bf_resp(resp, tb_cert + TB_CCAP * h, tb_clen[h], tb_blk + tb_off[h - 1], tb_len[h - 1]);
        } else if first == 1 && h == 1080 {
            // a block at 1080 on another parent: 1081 does not link to it
            let sv = load8(tb_dig + 32 * (h - 1));
            store8(tb_dig + 32 * (h - 1), sv ^ 1);
            let al = tb_mkblock(h, alt);
            store8(tb_dig + 32 * (h - 1), sv);
            let ad = arena_tmp32();
            rv_block_hash(alt, al, ad);
            tb_sig(h, 2, sig);
            let cl = cw_encode_cert(altc, VoteKind.Finalize, 0, h + 10, h + 9, ad, sig, sig + 48);
            n = tb_bf_resp(resp, altc, cl, alt, al);
        } else if first == 1 && h == 1070 {
            // height 1069's finalization and block
            n = tb_bf_resp(resp, tb_cert + TB_CCAP * (h - 1), tb_clen[h - 1], tb_blk + tb_off[h - 1], tb_len[h - 1]);
        } else if first == 1 && h == 1060 {
            n = rv_err(resp, rv_bf_rid);
            errs = errs + 1;
        } else {
            n = tb_bf_resp(resp, tb_cert + TB_CCAP * h, tb_clen[h], b, bl);
        }
        let r = rv_on_msg(pr, resp, n, now);
        if r == 4 {
            if tb_bf_certok(resp, h) == 1 {
                rv_bf_store(resp);
                want = want - 1;
            } else {
                rv_bf_reject(now);
                refused = refused + 1;
            }
        } else if r == 0 && rv_kind != 2 {
            refused = refused + 1;
        }
    }
    tb_word(bufaddr(tb_m_bfq), nreq);
    tb_word(bufaddr(tb_m_bfs), rv_bf_got);
    tb_word(bufaddr(tb_m_bfr), refused);
    tb_word(bufaddr(tb_m_bfe), errs);
    tb_check(order == 1 && rv_bf_got == 100 && nreq == 105 && refused == 4 && rv_bf_bad == 4 && rv_bf_err == 1 && bs_n == 1200, 73);
    // every gap height now answers Finalized exactly
    let ex = 0;
    h = 1001;
    while h <= 1100 fuel 100 {
        if tb_ask(tb_req_fin(20000 + h, h), 20000 + h) == 1 {
            ex = ex + tb_exact_pair(h, tb_cert + TB_CCAP * h, tb_clen[h], VoteKind.Finalize);
        }
        h = h + 1;
    }
    tb_word(bufaddr(tb_m_bfa), ex);
    tb_check(ex == 100, 74);
    // a wanted block the store holds comes from it
    i = 0;
    while i < RV_NS fuel RV_NS {
        rv_slen[i] = 0;
        i = i + 1;
    }
    let reqs0 = rv_reqs;
    rv_want(tb_dig + 32 * 1050, 0);
    let lh = rv_lhit;
    tb_check(rv_find(tb_dig + 32 * 1050) == U64_ALL && rv_local() == 1 && rv_llen == tb_len[1050] && ns_eq(rv_lblk, tb_blk + tb_off[1050], rv_llen) == 1 && rv_local() == 0 && rv_sfind(tb_dig + 32 * 1050) != U64_ALL && rv_reqs == reqs0, 75);
    tb_word(bufaddr(tb_m_lh), lh);
    tb_local_walk();
    tb_ancestors(now, resp, alt, altc, sig);
    np_n = 0;
    syscall6(87, full, 0, 0, 0, 0, 0);
    return 0;
}
var tb_hexd: [u8; 16] = "0123456789abcdef";

fn tb_hex(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        put(tb_hexd[load8(a + i) >> 4]);
        put(tb_hexd[load8(a + i) & 15]);
        i = i + 1;
    }
    return 0;
}

fn tb_dump(j: u64) -> u64 {
    rv_init(0);
    tb_req = arena_alloc(64);
    if rv_open(j) == 0 {
        return 1;
    }
    let top = 0;
    let e = 0;
    while e < bs_n fuel 4294967296 {
        if bs_eh(e) > top {
            top = bs_eh(e);
        }
        e = e + 1;
    }
    let d = arena_alloc(32);
    let h = 0;
    while h <= top fuel 4294967296 {
        put_num(h);
        put(' ');
        if tb_ask(tb_req_fin(h + 1, h), h + 1) == 1 {
            let bl = bs_ebl(bs_by_height(h));
            let cl = rv_len - bl;
            tb_hex(rv_tx + rv_off, cl);
            put(' ');
            rv_block_hash(rv_tx + rv_off + cl, bl, d);
            tb_hex(d, 32);
        } else {
            put('-');
        }
        put(10);
        h = h + 1;
    }
    flush();
    return 0;
}

// --- blocks past the old 128 KiB limit (net_bstore big) ----------------------------

const TB_BIG = 6;
const TB_BIG_CAP = 12582912;
const TB_BIG_TMP = 4202496;
var tb_m_bstored: [u8; 32] = "big stored records";
var tb_m_bover: [u8; 32] = "big blocks over 128 KiB";
var tb_m_bans: [u8; 32] = "big answered exact";
var tb_m_brest: [u8; 32] = "big restart answered exact";

// Every key of heights 1..TB_BIG: Block(d) and Finalized{h} exact (Error
// for a height without a certificate), Notarized exact for 2 and 4; the
// count of right answers (14).
fn tb_big_ask(base: u64) -> u64 {
    let n = 0;
    let h = 1;
    while h <= TB_BIG fuel TB_BIG {
        if tb_ask(tb_req_block(base + h, h), base + h) == 1 && tb_exact_block(h) == 1 {
            n = n + 1;
        }
        let r = tb_ask(tb_req_fin(base + 100 + h, h), base + 100 + h);
        if tb_has[h] == 1 {
            if r == 1 && tb_exact_pair(h, tb_cert + TB_CCAP * h, tb_clen[h], VoteKind.Finalize) == 1 {
                n = n + 1;
            }
        } else if r == 2 {
            n = n + 1;
        }
        h = h + 1;
    }
    if tb_ask(tb_req_not(base + 200, 0, 12), base + 200) == 1 && tb_exact_pair(2, tb_ncert + TB_CCAP * 2, tb_nclen[2], VoteKind.Notarize) == 1 {
        n = n + 1;
    }
    if tb_ask(tb_req_not(base + 201, 0, 14), base + 201) == 1 && tb_exact_pair(4, tb_ncert + TB_CCAP * 4, tb_nclen[4], VoteKind.Notarize) == 1 {
        n = n + 1;
    }
    return n;
}

fn tb_big() -> u64 {
    tb_blk = arena_alloc(TB_BIG_CAP);
    tb_tmp = arena_alloc(TB_BIG_TMP);
    tb_tmp2 = arena_alloc(TB_BIG_TMP);
    tb_check(rv_open(tb_path), 30);
    let s = arena_alloc(96);
    let off = 0;
    let over = 0;
    let h = 1;
    while h <= TB_BIG fuel TB_BIG {
        tb_padover = 0;
        if h == 2 {
            tb_padover = 200000;
        } else if h == 4 {
            tb_padover = 4000000;
        } else if h == 5 {
            tb_padover = 140000;
        }
        tb_off[h] = off;
        tb_len[h] = tb_mkblock(h, tb_blk + off);
        tb_check(rv_block_hash(tb_blk + off, tb_len[h], tb_dig + 32 * h), 31);
        if tb_len[h] > 131072 {
            over = over + 1;
        }
        off = off + tb_len[h];
        tb_sig(h, 2, s);
        tb_clen[h] = cw_encode_cert(tb_cert + TB_CCAP * h, VoteKind.Finalize, 0, h + 10, h + 9, tb_dig + 32 * h, s, s + 48);
        tb_sig(h, 0, s);
        tb_nclen[h] = cw_encode_cert(tb_ncert + TB_CCAP * h, VoteKind.Notarize, 0, h + 10, h + 9, tb_dig + 32 * h, s, s + 48);
        h = h + 1;
    }
    tb_padover = 0;
    h = 1;
    while h <= TB_BIG fuel TB_BIG {
        let b = tb_blk + tb_off[h];
        let d = tb_dig + 32 * h;
        tb_has[h] = 1;
        if h == 4 {
            tb_give_cert(tb_cert + TB_CCAP * h, tb_clen[h]);
            rv_store(d, b, tb_len[h]);
        } else {
            rv_store(d, b, tb_len[h]);
            if h == 5 {
                tb_has[h] = 0;
            } else {
                tb_give_cert(tb_cert + TB_CCAP * h, tb_clen[h]);
            }
        }
        if h == 2 || h == 4 {
            tb_give_cert(tb_ncert + TB_CCAP * h, tb_nclen[h]);
        }
        h = h + 1;
    }
    tb_word(bufaddr(tb_m_bstored), bs_n);
    tb_word(bufaddr(tb_m_bover), over);
    tb_word(bufaddr(tb_m_fstored), rv_fstored);
    tb_word(bufaddr(tb_m_anc), rv_astored);
    tb_check(bs_n == TB_BIG && over == 3 && rv_fstored == 5 && rv_astored == 1, 32);
    let a = tb_big_ask(1000);
    tb_word(bufaddr(tb_m_bans), a);
    tb_check(a == 14, 33);
    // from the store alone: reopened, the ring emptied
    tb_check(tb_reopen(), 34);
    tb_check(bs_n == TB_BIG && bs_trunc == 0, 35);
    let i = 0;
    while i < RV_NS fuel RV_NS {
        rv_slen[i] = 0;
        i = i + 1;
    }
    a = tb_big_ask(2000);
    tb_word(bufaddr(tb_m_brest), a);
    tb_check(a == 14, 36);
    put('n'); put('e'); put('t'); put('_'); put('b'); put('s'); put('t'); put('o'); put('r'); put('e'); put(' ');
    put_num(tb_pass);
    put('/');
    put_num(tb_pass + tb_fail);
    put(10);
    flush();
    syscall6(87, tb_full, 0, 0, 0, 0, 0);
    return tb_fail != 0;
}

fn main() -> u64 {
    if argc() < 2 {
        return 2;
    }
    keccak_init();
    cw_init();
    if argc() > 2 && ns_eq(sys_argv(1), bufaddr(tb_m_dump), 5) == 1 {
        return tb_dump(sys_argv(2));
    }
    let bigrun = argc() > 2 && ns_eq(sys_argv(1), bufaddr(tb_m_big), 4) == 1;
    let dir = sys_argv(1);
    if bigrun {
        dir = sys_argv(2);
    }
    let dl = sys_n;
    tb_path = arena_alloc(dl + 64);
    rv_cpy(tb_path, dir, dl);
    rv_cpy(tb_path + dl, bufaddr(tb_name), 12);
    store8(tb_path + dl + 12, 0);
    let full = arena_alloc(dl + 64);
    rv_cpy(full, tb_path, dl + 12);
    rv_cpy(full + dl + 12, bufaddr(tb_ext), 8);
    tb_full = full;
    // unlink a store a previous run left
    syscall6(87, full, 0, 0, 0, 0, 0);
    tb_blk = arena_alloc(TB_BCAP * (TB_N + 2));
    tb_dig = arena_alloc(32 * (TB_N + 2));
    tb_cert = arena_alloc(TB_CCAP * (TB_N + 2));
    tb_ncert = arena_alloc(TB_CCAP * (TB_N + 2));
    tb_tmp = arena_alloc(4096);
    tb_tmp2 = arena_alloc(4096);
    tb_req = arena_alloc(64);
    tb_dec = arena_alloc(256);
    rv_init(0);
    if bigrun {
        return tb_big();
    }
    tb_check(rv_open(tb_path), 2);
    let bytes = tb_build();
    tb_deliver();
    // every height stored once; with its finalization unless it had none
    tb_word(bufaddr(tb_m_store), bs_n);
    tb_word(bufaddr(tb_m_fstored), rv_fstored);
    tb_word(bufaddr(tb_m_anc), rv_astored);
    tb_check(bs_n == TB_N && bs_puts == TB_N, 3);
    tb_check(bs_size > bytes && bs_size < bytes + TB_N * 200, 4);
    // history
    tb_history(500, 500, 12345);
    tb_word(bufaddr(tb_m_fin), tb_fin_ok);
    tb_word(bufaddr(tb_m_fine), tb_fin_err);
    tb_word(bufaddr(tb_m_blk), tb_blk_ok);
    tb_word(bufaddr(tb_m_exact), tb_exact);
    tb_check(tb_fin_ok + tb_fin_err == 500 && tb_blk_ok == 500 && tb_exact == tb_fin_ok + 500, 5);
    tb_check(rv_kin[0] == 500 && rv_kok[0] == 500 && rv_kin[1] == 500 && rv_kok[1] == tb_fin_ok, 6);
    // notarized: 200 in the notarized range, 100 older views
    let nok = 0;
    let nerr = 0;
    let nex = 0;
    let i = 0;
    while i < 300 fuel 300 {
        let h = TB_N - TB_NOTAR + 1 + tb_next() % TB_NOTAR;
        if i >= 200 {
            h = 1 + tb_next() % (TB_N - TB_NOTAR);
        }
        let r = tb_ask(tb_req_not(9000 + i, 0, h + 10), 9000 + i);
        if r == 1 {
            nok = nok + 1;
            nex = nex + tb_exact_pair(h, tb_ncert + TB_CCAP * h, tb_nclen[h], VoteKind.Notarize);
        } else if r == 2 && i >= 200 {
            nerr = nerr + 1;
        }
        i = i + 1;
    }
    tb_word(bufaddr(tb_m_not), nok);
    tb_word(bufaddr(tb_m_note), nerr);
    tb_word(bufaddr(tb_m_exact), nex);
    tb_check(nok == 200 && nerr == 100 && nex == 200, 7);
    // unknown keys
    let unk = 0;
    let x = arena_tmp32();
    i = 0;
    while i < 32 fuel 32 {
        store8(x + i, 7 * i + 1);
        i = i + 1;
    }
    unk = unk + (tb_ask(rv_req_block(tb_req, 1, x), 1) == 2);
    unk = unk + (tb_ask(tb_req_fin(2, TB_N + 5), 2) == 2);
    unk = unk + (tb_ask(tb_req_fin(3, 0), 3) == 2);
    unk = unk + (tb_ask(tb_req_not(4, 1, TB_N + 10), 4) == 2);
    unk = unk + (tb_ask(tb_req_not(5, 0, TB_N + 11), 5) == 2);
    tb_word(bufaddr(tb_m_unk), unk);
    tb_check(unk == 5, 8);
    // fetching a notarization with its block (Notarized key): the response
    // parsed and the block checked against the notarization's payload
    let nf = 0;
    let h2 = TB_N - 3;
    tb_check(rv_want_notar(0, h2 + 10, 0) == 1 && rv_want_notar(0, h2 + 10, 0) == 0, 20);
    let we = rv_nfind(0, h2 + 10);
    let rq = arena_alloc(64);
    let qk = rv_req_notar(rq, 77, 0, h2 + 10);
    nf = nf + (rv_decode(rq, qk) == 1 && rv_ksub == 2 && rv_kep == 0 && rv_kview == h2 + 10);
    let resp = arena_alloc(8192);
    let pl = tb_nclen[h2] - 1 + tb_len[h2];
    let rk = rv_resp_hdr(pl);
    rv_cpy(resp, rv_tx, rk);
    rv_put_id(resp, 77);
    rv_cpy(resp + rk, tb_ncert + TB_CCAP * h2 + 1, tb_nclen[h2] - 1);
    rv_cpy(resp + rk + tb_nclen[h2] - 1, tb_blk + tb_off[h2], tb_len[h2]);
    rv_st[we] = 2;
    rv_rid[we] = 77;
    rv_peer[we] = 1;
    nf = nf + (rv_on_msg(1, resp, rk + pl, 0) == 3 && rv_ncl == tb_nclen[h2] - 1 && rv_len - rv_ncl == tb_len[h2] && rv_eq(rv_got_dig, tb_dig + 32 * h2) == 1 && rv_st[we] == 0);
    // the wrong block for the notarization: refused, asked again
    rv_want_notar(0, h2 + 10, 0);
    we = rv_nfind(0, h2 + 10);
    rv_cpy(resp + rk + tb_nclen[h2] - 1, tb_blk + tb_off[h2 - 1], tb_len[h2]);
    rv_st[we] = 2;
    rv_rid[we] = 78;
    rv_put_id(resp, 78);
    let bad0 = rv_bad;
    nf = nf + (rv_on_msg(1, resp, rk + pl, 0) == 0 && rv_bad == bad0 + 1 && rv_st[we] == 1);
    // a notarization arriving on channel 1 stops the fetch
    tb_give_cert(tb_ncert + TB_CCAP * h2, tb_nclen[h2]);
    nf = nf + (rv_nfind(0, h2 + 10) == U64_ALL);
    tb_word(bufaddr(tb_m_nf), nf);
    tb_check(nf == 4, 21);
    // restart: reopen and forget the ring
    let fin_ok = tb_fin_ok;
    let t0 = sk_now_ms();
    tb_check(tb_reopen(), 9);
    let ms = sk_now_ms() - t0;
    na_eputs(bufaddr(tb_m_ms));
    na_enum(ms);
    na_eputs(bufaddr(tb_m_rec));
    na_enum(bs_n);
    na_eputs(bufaddr(tb_m_size));
    na_enum(bs_size);
    na_eput(10);
    na_eflush();
    tb_word(bufaddr(tb_m_rest), bs_n);
    tb_check(bs_n == TB_N && bs_trunc == 0, 10);
    i = 0;
    while i < RV_NS fuel RV_NS {
        rv_slen[i] = 0;
        i = i + 1;
    }
    tb_history(500, 500, 12345);
    tb_word(bufaddr(tb_m_rans), tb_exact);
    tb_check(tb_fin_ok == fin_ok && tb_blk_ok == 500 && tb_exact == fin_ok + 500, 11);
    // torn tails
    let size0 = bs_size;
    let cut = 0;
    let junk = arena_alloc(BS_HDR + 1024);
    i = 0;
    while i < BS_HDR + 1024 fuel 2048 {
        store8(junk + i, (i * 11) & 255);
        i = i + 1;
    }
    tb_append(junk, 30);
    tb_reopen();
    cut = cut + (bs_trunc == 30 && bs_n == TB_N && bs_size == size0);
    // a header that promises 900 bytes, then 100
    bs_put32(junk, BS_MAGIC);
    bs_put32(junk + 4, 0);
    bs_put32(junk + 8, 900);
    bs_put32(junk + 12, 0);
    tb_append(junk, BS_HDR + 100);
    tb_reopen();
    cut = cut + (bs_trunc == BS_HDR + 100 && bs_n == TB_N && bs_size == size0);
    // a whole record (a new block) whose body is then damaged
    let b2 = tb_blk + tb_off[TB_N];
    tb_check(bs_put(TB_N + 7, tb_dig + 32 * 1, tb_cert + TB_CCAP * 1 + 1, tb_clen[1] - 1, b2, tb_len[TB_N]), 12);
    let len2 = bs_size - size0;
    store8(junk, 255);
    syscall6(18, bs_fd, junk, 1, size0 + BS_HDR + 40, 0, 0);
    tb_reopen();
    cut = cut + (bs_trunc == len2 && bs_n == TB_N && bs_size == size0 && bs_by_height(TB_N + 7) == U64_ALL);
    tb_word(bufaddr(tb_m_torn), cut);
    tb_check(cut == 3, 13);
    // appended again after the cut, then found after a reopen
    tb_check(bs_put(TB_N + 7, tb_dig + 32 * 1, tb_cert + TB_CCAP * 1 + 1, tb_clen[1] - 1, b2, tb_len[TB_N]), 14);
    tb_reopen();
    tb_check(bs_n == TB_N + 1 && bs_trunc == 0 && bs_by_height(TB_N + 7) != U64_ALL, 15);
    // bounded: room for 256
    sys_close(bs_fd);
    bs_fd = 0;
    bs_open(tb_full, 256);
    let bok = 0;
    let h = TB_N - 100;
    while h <= TB_N fuel 128 {
        if tb_ask(tb_req_block(7, h), 7) == 1 && tb_exact_block(h) == 1 {
            bok = bok + 1;
        }
        h = h + 1;
    }
    tb_word(bufaddr(tb_m_bnd), bs_n);
    tb_check(bs_n <= 256 && bs_n > 128 && bok == 101 && bs_by_height(1) == U64_ALL && bs_by_height(TB_N + 7) != U64_ALL, 16);
    tb_backfill(dir, dl);
    if argc() > 2 {
        tb_real(sys_argv(2));
    }
    put('n'); put('e'); put('t'); put('_'); put('b'); put('s'); put('t'); put('o'); put('r'); put('e'); put(' ');
    put_num(tb_pass);
    put('/');
    put_num(tb_pass + tb_fail);
    put(10);
    flush();
    syscall6(87, full, 0, 0, 0, 0, 0);
    return tb_fail != 0;
}
@legacy;
