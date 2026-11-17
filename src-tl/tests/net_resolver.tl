// net/resolver.tl: the marshal resolver's wire and fetching.
//
//   net_resolver codec FILE   decodes every message of a live capture of
//       channel 4 (tests/net/resolver_p2p.txt: "Q > PEER HEX" sent by the
//       tl validator, "Q < PEER HEX" received from the Rust validators),
//       re-encodes it byte for byte, pairs responses with requests by
//       (peer, id) and checks that each Block response hashes to its
//       requested digest and its body matches its header (rv_block_hash, rv_body_ok);
//       plus malformed messages that must not decode. Prints the counts.
//   net_resolver body FILE    real Tempo blocks (FILE: "HEIGHT 0xRLP" lines,
//       debug_getRawBlock) pass rv_body_ok, and mutants keeping each one's
//       header (a transaction's byte flipped, one dropped, two swapped, one
//       appended, the ommers or the withdrawals changed) are refused.
//   net_resolver loop         two forked tl peers dial a tl resolver over
//       loopback TCP (SAKE + CUPS, channel 4): peer 1 answers Error to one
//       digest and nothing to another, peer 2 answers one block to every
//       request; the resolver fetches the block (after peer 1's Error),
//       rejects peer 2's wrong block, times out on peer 1, and serves
//       peer 1's requests from its store (a block, then Error).

var tr_pass: u64;
var tr_fail: u64;
var tr_sa: [u8; 16];
var tr_len: [u8; 8];
var tr_ns: [u8; 8] = "tl-rv";

fn tr_check(ok: u64, id: u64) -> u64 {
    if ok != 0 {
        tr_pass = tr_pass + 1;
        return 0;
    }
    tr_fail = tr_fail + 1;
    put('F');
    put(' ');
    put_num(id);
    put(10);
    flush();
    return 0;
}

fn tr_word(s: u64, v: u64) -> u64 {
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

// --- codec over the capture ------------------------------------------------------

const TR_MAXQ = 4096;
var tq_peer: [u64; TR_MAXQ];
var tq_dir: [u64; TR_MAXQ];
var tq_id: [u64; TR_MAXQ];
var tq_sub: [u64; TR_MAXQ];
var tq_dig: u64;
@capacity(TR_MAXQ, drop) var tq_n: u64;

var tr_m_req: [u8; 16] = "requests";
var tr_m_rq_in: [u8; 16] = "requests_in";
var tr_m_resp: [u8; 16] = "responses";
var tr_m_err: [u8; 16] = "errors";
var tr_m_hash: [u8; 16] = "hash_ok";
var tr_m_rt: [u8; 16] = "reencoded";
var tr_m_bad: [u8; 16] = "malformed";
var tr_m_unp: [u8; 16] = "unpaired";
var tr_m_fin: [u8; 16] = "finalized_in";

fn tr_hexval(c: u64) -> u64 {
    if c >= 48 && c <= 57 {
        return c - 48;
    }
    if c >= 97 && c <= 102 {
        return c - 87;
    }
    return 255;
}

fn tr_codec(path: u64) -> u64 {
    let cap = 67108864;
    let f = arena_alloc(cap);
    let fn_ = sys_read_file(path, f, cap);
    let m = arena_alloc(16777216);
    let enc = arena_alloc(16777216);
    let h = arena_alloc(32);
    tq_dig = arena_alloc(32 * TR_MAXQ);
    let nreq = 0;
    let nreq_in = 0;
    let nresp = 0;
    let nerr = 0;
    let hok = 0;
    let rt = 0;
    let bad = 0;
    let unp = 0;
    let nfin = 0;
    let p = 0;
    while p < fn_ fuel 1048576 {
        let e = p;
        while e < fn_ && load8(f + e) != 10 fuel 67108864 {
            e = e + 1;
        }
        if e - p > 6 && load8(f + p) == 'Q' {
            let dir = load8(f + p + 2);
            let q = p + 4;
            let peer = 0;
            while load8(f + q) != ' ' fuel 8 {
                peer = peer * 10 + load8(f + q) - 48;
                q = q + 1;
            }
            q = q + 1;
            let n = 0;
            while q + 1 < e fuel 16777216 {
                store8(m + n, tr_hexval(load8(f + q)) * 16 + tr_hexval(load8(f + q + 1)));
                n = n + 1;
                q = q + 2;
            }
            if rv_decode(m, n) == 0 {
                bad = bad + 1;
            } else {
                let k = 0;
                if rv_kind == 0 {
                    if rv_ksub == 0 {
                        k = rv_req_block(enc, rv_id, m + 10);
                    } else {
                        mem_put_be64(enc, rv_id);
                        store8(enc + 8, 0);
                        store8(enc + 9, rv_ksub);
                        if rv_ksub == 1 {
                            k = 10 + pp_put_varint(enc + 10, rv_kh);
                        } else {
                            k = 10 + pp_put_varint(enc + 10, rv_kep);
                            k = k + pp_put_varint(enc + k, rv_kview);
                        }
                    }
                    if rv_ksub == 1 {
                        nfin = nfin + 1;
                    }
                    if dir == '>' {
                        nreq = nreq + 1;
                    } else {
                        nreq_in = nreq_in + 1;
                    }
                    if tq_n < TR_MAXQ {
                        tq_sub[tq_n] = rv_ksub;
                        tq_peer[tq_n] = peer;
                        tq_dir[tq_n] = dir;
                        tq_id[tq_n] = rv_id;
                        rv_cpy(tq_dig + 32 * tq_n, m + 10, 32);
                        tq_n = tq_n + 1;
                    }
                } else {
                    if rv_kind == 1 {
                        k = rv_resp(enc, rv_id, m + rv_off, rv_len);
                        nresp = nresp + 1;
                    } else {
                        k = rv_err(enc, rv_id);
                        nerr = nerr + 1;
                    }
                    // the request this answers: same peer, opposite direction
                    let j = 0;
                    let found = U64_ALL;
                    while j < tq_n fuel TR_MAXQ {
                        if tq_peer[j] == peer && tq_id[j] == rv_id && tq_dir[j] != dir {
                            found = j;
                        }
                        j = j + 1;
                    }
                    if found == U64_ALL {
                        unp = unp + 1;
                    } else if rv_kind == 1 && tq_sub[found] == 0 {
                        if rv_block_hash(m + rv_off, rv_len, h) == 1 && rv_body_ok(m + rv_off, rv_len) == 1 && mem_eq(h, tq_dig + 32 * found, 32) == 1 {
                            hok = hok + 1;
                        }
                    }
                }
                if k == n && ns_eq(enc, m, n) == 1 {
                    rt = rt + 1;
                }
            }
        }
        p = e + 1;
    }
    tr_word(bufaddr(tr_m_req), nreq);
    tr_word(bufaddr(tr_m_rq_in), nreq_in);
    tr_word(bufaddr(tr_m_resp), nresp);
    tr_word(bufaddr(tr_m_err), nerr);
    tr_word(bufaddr(tr_m_hash), hok);
    tr_word(bufaddr(tr_m_rt), rt);
    tr_word(bufaddr(tr_m_bad), bad);
    tr_word(bufaddr(tr_m_unp), unp);
    tr_word(bufaddr(tr_m_fin), nfin);
    // malformed: each must be rejected
    let x = arena_alloc(64);
    let d = arena_alloc(32);
    let i = 0;
    while i < 32 fuel 32 {
        store8(d + i, i);
        i = i + 1;
    }
    let k = rv_req_block(x, 7, d);
    tr_check(rv_decode(x, k) == 1 && rv_id == 7 && rv_kind == 0 && rv_ksub == 0, 1);
    tr_check(rv_decode(x, k - 1) == 0, 2);
    tr_check(rv_decode(x, k + 1) == 0, 3);
    store8(x + 9, 3);
    tr_check(rv_decode(x, k) == 0, 4);
    store8(x + 8, 3);
    tr_check(rv_decode(x, 9) == 0, 5);
    k = rv_err(x, 9);
    tr_check(rv_decode(x, k) == 1 && rv_kind == 2 && rv_id == 9, 6);
    tr_check(rv_decode(x, k + 1) == 0, 7);
    k = rv_resp(x, 258, d, 32);
    tr_check(k == 42 && rv_decode(x, k) == 1 && rv_kind == 1 && rv_off == 10 && rv_len == 32, 8);
    tr_check(rv_decode(x, k - 1) == 0, 9);
    // a non-canonical length varint (0xa0 0x00 for 32)
    store8(x + 9, 160);
    store8(x + 10, 0);
    tr_check(rv_decode(x, k + 1) == 0, 10);
    // Finalized(300) and Notarized(epoch 2, view 129)
    mem_put_be64(x, 1);
    store8(x + 8, 0);
    store8(x + 9, 1);
    store8(x + 10, 172);
    store8(x + 11, 2);
    tr_check(rv_decode(x, 12) == 1 && rv_ksub == 1 && rv_kh == 300, 11);
    store8(x + 9, 2);
    store8(x + 10, 2);
    store8(x + 11, 129);
    store8(x + 12, 1);
    tr_check(rv_decode(x, 13) == 1 && rv_ksub == 2 && rv_kep == 2 && rv_kview == 129, 12);
    tr_check(bad == 0 && unp == 0 && rt == nreq + nreq_in + nresp + nerr && hok == nresp && nresp > 0, 13);
    return 0;
}

// --- loopback ---------------------------------------------------------------------

var tr_blk: u64;
var tr_blen: [u64; 4];
var tr_bdig: u64;

fn tr_key(dst: u64, seed: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(dst + i, (seed * 53 + i * 7 + 3) & 255);
        i = i + 1;
    }
    return 0;
}

// Synthetic block j: rlp([[0, 0, 0, ["", ommers hash, "", "", transactions
// root, j + 1]], [], []]): an empty body that matches its header
// (rv_body_ok), and its hash.
fn tr_mkblock(j: u64) -> u64 {
    let b = tr_blk + 128 * j;
    let t = b + 96;
    store8(b, 0xf8);
    store8(b + 1, 79);
    store8(b + 2, 0xf8);
    store8(b + 3, 75);
    store8(b + 4, 0x80);
    store8(b + 5, 0x80);
    store8(b + 6, 0x80);
    store8(b + 7, 0xf8);
    store8(b + 8, 70);
    store8(b + 9, 0x80);
    store8(b + 10, 0xa0);
    store8(t, 0xc0);
    keccak256(t, 1, b + 11);
    store8(b + 43, 0x80);
    store8(b + 44, 0x80);
    store8(b + 45, 0xa0);
    store8(t, 0x80);
    keccak256(t, 1, b + 46);
    store8(b + 78, j + 1);
    store8(b + 79, 0xc0);
    store8(b + 80, 0xc0);
    tr_blen[j] = 81;
    if rv_body_ok(b, 81) != 1 {
        return 0;
    }
    return rv_block_hash(b, 81, tr_bdig + 32 * j);
}

var tc_c: u64;
var tc_fd: u64;
var tc_buf: u64;
var tc_tx: u64;

fn tc_send(m: u64, n: u64) -> u64 {
    let k = pp_data_s(tc_tx, 1048576, RV_CH, m, n);
    return nc_send(tc_c, tc_fd, tc_tx, k);
}

// The next channel-4 message within ms into tc_buf (pp_off, pp_len); 0 none.
fn tc_recv(ms: u64) -> u64 {
    let t0 = sk_now_ms();
    while sk_now_ms() < t0 + ms fuel 1000 {
        let n = nc_recv(tc_c, tc_fd, tc_buf, 1048576, 200);
        if n == NS_FAIL {
            return 0;
        }
        if n != NC_TIMEOUT && pp_decode(tc_buf, n, 1048576) == 1 && pp_kind == 0 && pp_ch == RV_CH {
            return 1;
        }
    }
    return 0;
}

// Child peer who (1 or 2): dial the resolver, answer for ms milliseconds.
fn tr_child(who: u64, port: u64, sk: u64, lpk: u64) -> u64 {
    tc_c = arena_alloc(NS_BYTES);
    tc_buf = arena_alloc(1048576);
    tc_tx = arena_alloc(1048576);
    tc_fd = sk_connect(2130706433, port);
    if nc_dial(tc_c, tc_fd, 0, 0, sk, bufaddr(tr_ns), 5, lpk) != 0 {
        exit(20);
    }
    let out = arena_alloc(4096);
    let rc = 0;
    if who == 1 {
        // ask for block 0 (held) and block 3 (not held)
        sk_sleep_ms(200);
        tc_send(out, rv_req_block(out, 500, tr_bdig));
        tc_send(out, rv_req_block(out, 501, tr_bdig + 96));
    }
    let got0 = 0;
    let got3 = 0;
    let t0 = sk_now_ms();
    while sk_now_ms() < t0 + 4500 fuel 100000 {
        if tc_recv(300) == 1 {
            let m = tc_buf + pp_off;
            let n = pp_len;
            if rv_decode(m, n) == 1 {
                if rv_kind == 0 && rv_ksub == 0 {
                    if who == 2 {
                        tc_send(out, rv_resp(out, rv_id, tr_blk + 128, tr_blen[1]));
                    } else if mem_eq(m + 10, tr_bdig + 32, 32) == 1 {
                        tc_send(out, rv_err(out, rv_id));
                    }
                } else if rv_id == 500 && rv_kind == 1 && rv_len == tr_blen[0] && ns_eq(m + rv_off, tr_blk, rv_len) == 1 {
                    got0 = 1;
                } else if rv_id == 501 && rv_kind == 2 {
                    got3 = 1;
                }
            }
        }
    }
    if who == 1 && (got0 == 0 || got3 == 0) {
        rc = 30 + got0 + 2 * got3;
    }
    exit(rc);
    return 0;
}

fn tr_loop() -> u64 {
    tr_blk = arena_alloc(512);
    tr_bdig = arena_alloc(128);
    let j = 0;
    while j < 4 fuel 4 {
        tr_check(tr_mkblock(j), 100 + j);
        j = j + 1;
    }
    let sks = arena_alloc(96);
    let keys = arena_alloc(32 * NP_MAX);
    j = 0;
    while j < 3 fuel 3 {
        tr_key(sks + 32 * j, j + 1);
        ed25519_pubkey(sks + 32 * j, keys + 32 * j);
        j = j + 1;
    }
    npv_init(sks, bufaddr(tr_ns), 5, keys, 3, 0);
    np_lfd = sk_listen(2130706433, 0);
    store64(bufaddr(tr_len), 16);
    syscall6(51, np_lfd, bufaddr(tr_sa), bufaddr(tr_len), 0, 0, 0);
    let port = tr_sa[2] * 256 + tr_sa[3];
    flush();
    let pid1 = syscall6(SYS_FORK, 0, 0, 0, 0, 0, 0);
    if pid1 == 0 {
        tr_child(1, port, sks + 32, keys);
    }
    let pid2 = syscall6(SYS_FORK, 0, 0, 0, 0, 0, 0);
    if pid2 == 0 {
        tr_child(2, port, sks + 64, keys);
    }
    let now = sk_now_ms();
    rv_init(now);
    rv_store(tr_bdig, tr_blk, tr_blen[0]);
    let t0 = now;
    while np_connected() < 2 && now < t0 + 3000 fuel 100000 {
        np_poll(50);
        now = sk_now_ms();
    }
    tr_check(np_connected() == 2, 110);
    // want block 1 (peer 1 says Error, peer 2 has it) and block 2 (peer 2
    // sends block 1 instead, peer 1 stays silent)
    rv_want(tr_bdig + 32, now);
    rv_want(tr_bdig + 64, now);
    let fetched = 0;
    t0 = now;
    while now < t0 + 4000 fuel 1000000 {
        rv_tick(now);
        if np_poll(20) == 1 && np_ch == RV_CH {
            if rv_on_msg(np_from, np_msg, np_len, sk_now_ms()) == 2 {
                if rv_len == tr_blen[1] && ns_eq(np_msg + rv_off, tr_blk + 128, rv_len) == 1 && mem_eq(rv_got_dig, tr_bdig + 32, 32) == 1 {
                    fetched = fetched + 1;
                }
            }
        }
        now = sk_now_ms();
    }
    tr_check(fetched == 1 && rv_got == 1, 111);
    tr_check(rv_errs >= 1, 112);
    tr_check(rv_bad >= 1, 113);
    tr_check(rv_tmos >= 1, 114);
    tr_check(rv_served == 1 && rv_serr == 1 && rv_inreq == 2, 115);
    tr_check(sys_wait(pid1) == 0, 116);
    tr_check(sys_wait(pid2) == 0, 117);
    return 0;
}

// --- body: real blocks against their headers ---------------------------------------

var tr_m_body: [u8; 8] = "body";
var tr_m_bblk: [u8; 16] = "blocks";
var tr_m_btx: [u8; 16] = "transactions";
var tr_m_bmut: [u8; 16] = "mutants";
var tr_m_bref: [u8; 16] = "refused";
var tr_bh: u64;
var tr_bh2: u64;
var tr_mb: u64;
var tr_ap: u64;
var tr_rr: u64;

// Block b (n bytes) rebuilt into tr_mb from its header [h0, he), a
// transactions payload of the pieces [p1, e1) and [p2, e2), and the bytes
// [r0, r1) after the list: its length.
fn tr_rebuild(h0: u64, he: u64, p1: u64, e1: u64, p2: u64, e2: u64, r0: u64, r1: u64) -> u64 {
    let tl = (e1 - p1) + (e2 - p2);
    let bl = (he - h0) + rlp_put_hdr_len(tl) + tl + (r1 - r0);
    let p = rlp_put_hdr_s(tr_mb, 9, 0, 0xc0, bl);
    rv_cpy(tr_mb + p, h0, he - h0);
    p = p + he - h0;
    p = p + rlp_put_hdr_s(tr_mb + p, 9, 0, 0xc0, tl);
    rv_cpy(tr_mb + p, p1, e1 - p1);
    p = p + e1 - p1;
    rv_cpy(tr_mb + p, p2, e2 - p2);
    p = p + e2 - p2;
    rv_cpy(tr_mb + p, r0, r1 - r0);
    return p + r1 - r0;
}

// A mutant of k bytes at tr_mb: same header hash, refused by rv_body_ok.
var tr_nmut: u64;
var tr_nref: u64;
fn tr_mut(k: u64) -> u64 {
    tr_nmut = tr_nmut + 1;
    if rv_block_hash(tr_mb, k, tr_bh2) == 1 && mem_eq(tr_bh, tr_bh2, 32) == 1 && rv_body_ok(tr_mb, k) == 0 {
        tr_nref = tr_nref + 1;
    }
    return 0;
}

// FILE: lines "HEIGHT 0xRLP" of real blocks (debug_getRawBlock). Each must
// hash and pass rv_body_ok; mutants that keep the header (the last
// transaction's last byte flipped, the last transaction dropped, the first
// two swapped, a transaction appended, the ommers or the withdrawals
// changed) must each be refused.
fn tr_body(path: u64) -> u64 {
    let cap = 16777216;
    let f = arena_alloc(cap);
    let fn_ = sys_read_file(path, f, cap);
    let b = arena_alloc(1048576);
    tr_mb = arena_alloc(1048576 + 64);
    tr_bh = arena_alloc(32);
    tr_bh2 = arena_alloc(32);
    tr_ap = arena_alloc(8);
    tr_rr = arena_alloc(1048576);
    let nblk = 0;
    let ntx = 0;
    let p = 0;
    while p < fn_ fuel 1048576 {
        let e = p;
        while e < fn_ && load8(f + e) != 10 fuel 16777216 {
            e = e + 1;
        }
        let q = p;
        while q < e && load8(f + q) != 'x' fuel 64 {
            q = q + 1;
        }
        q = q + 1;
        let n = 0;
        while q + 1 < e fuel 16777216 {
            store8(b + n, tr_hexval(load8(f + q)) * 16 + tr_hexval(load8(f + q + 1)));
            n = n + 1;
            q = q + 2;
        }
        p = e + 1;
        if n == 0 {
            continue;
        }
        nblk = nblk + 1;
        tr_check(rv_block_hash(b, n, tr_bh) == 1 && rv_body_ok(b, n) == 1, 300 + nblk);
        let be = b + n;
        rlp_list(b, be);
        let h0 = rd_off;
        rlp_list(h0, be);
        let he = rd_end;
        rlp_list(he, be);
        let tp = rd_off;
        let te = rd_end;
        rlp_list(te, be);
        let oe = rd_end;
        // the transactions: the first two and the last one
        let t1 = 0;
        let t2 = 0;
        let tl = 0;
        let x = tp;
        while x < te fuel 65536 {
            rlp_hdr(x, te);
            if t1 == 0 {
                t1 = rd_end;
            } else if t2 == 0 {
                t2 = rd_end;
            }
            tl = x;
            x = rd_end;
            ntx = ntx + 1;
        }
        // a transaction appended
        store8(tr_ap, 0x83);
        store8(tr_ap + 1, 2);
        store8(tr_ap + 2, 0xab);
        store8(tr_ap + 3, 0xcd);
        tr_mut(tr_rebuild(h0, he, tp, te, tr_ap, tr_ap + 4, te, be));
        // the ommers [[]] (then the withdrawals)
        store8(tr_rr, 0xc1);
        store8(tr_rr + 1, 0xc0);
        rv_cpy(tr_rr + 2, oe, be - oe);
        tr_mut(tr_rebuild(h0, he, tp, te, be, be, tr_rr, tr_rr + 2 + (be - oe)));
        if oe < be {
            // the withdrawals left out
            tr_mut(tr_rebuild(h0, he, tp, te, be, be, te, oe));
        }
        if t1 != 0 {
            // the last transaction's last byte flipped
            let k = tr_rebuild(h0, he, tp, te, be, be, te, be);
            let at = tr_mb + (k - (be - te)) - 1;
            store8(at, load8(at) ^ 1);
            tr_mut(k);
            // the last one dropped
            tr_mut(tr_rebuild(h0, he, tp, tl, be, be, te, be));
        }
        if t2 != 0 {
            // the first two swapped, when they differ
            if t2 - t1 != t1 - tp || tr_eqn(tp, t1, t1 - tp) == 0 {
                rv_cpy(tr_rr, t1, t2 - t1);
                rv_cpy(tr_rr + (t2 - t1), tp, t1 - tp);
                tr_mut(tr_rebuild(h0, he, tr_rr, tr_rr + (t2 - tp), t2, te, te, be));
            }
        }
    }
    tr_word(bufaddr(tr_m_bblk), nblk);
    tr_word(bufaddr(tr_m_btx), ntx);
    tr_word(bufaddr(tr_m_bmut), tr_nmut);
    tr_word(bufaddr(tr_m_bref), tr_nref);
    tr_check(nblk > 0 && tr_nref == tr_nmut, 399);
    // rlp([[0, 0, 0, [65 empty strings]], [], []]): an inner header of more
    // fields than rv_body_ok reads (RV_HFIELDS) is refused, not a halt
    let w = tr_mb;
    store8(w, 0xf8);
    store8(w + 1, 74);
    store8(w + 2, 0xf8);
    store8(w + 3, 70);
    store8(w + 4, 0x80);
    store8(w + 5, 0x80);
    store8(w + 6, 0x80);
    store8(w + 7, 0xf8);
    store8(w + 8, 65);
    let i = 0;
    while i < 65 fuel 65 {
        store8(w + 9 + i, 0x80);
        i = i + 1;
    }
    store8(w + 74, 0xc0);
    store8(w + 75, 0xc0);
    tr_check(rv_body_ok(w, 76) == 0, 398);
    return 0;
}

fn tr_eqn(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

var tr_m_codec: [u8; 8] = "codec";

fn main() -> u64 {

    keccak_init();
    // the trie the body check builds into is made once, at init (rv_init)
    mpt_init();
    if argc() > 2 && ns_eq(sys_argv(1), bufaddr(tr_m_codec), 6) == 1 {
        tr_codec(sys_argv(2));
    } else if argc() > 2 && ns_eq(sys_argv(1), bufaddr(tr_m_body), 5) == 1 {
        tr_body(sys_argv(2));
    } else {
        tr_loop();
    }
    put('n'); put('e'); put('t'); put('_'); put('r'); put('e'); put('s'); put('o'); put('l'); put('v'); put('e'); put('r'); put(' ');
    put_num(tr_pass);
    put('/');
    put_num(tr_pass + tr_fail);
    put(10);
    flush();
    return tr_fail != 0;
}
@legacy;
