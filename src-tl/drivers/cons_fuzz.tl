// Offline fuzz of the full-state validator's consensus inputs below the
// voter (the voter itself is simplex_dst's and simplex_long_dst's): the
// certificates and votes it BLS-checks (consensus/verify.tl, as
// sx_validator's vd_on_vote, vd_on_cert and vd_sync) and the resolver
// answers it catches up from (net/resolver.tl's Finalized{h} window with
// the by-digest gap fill, committed as vd_sync commits them).
//
//   cons_fuzz SEEDS DIR [BASE [N]] [< src-tl/consensus/fixtures/epoch_dkg.txt]
//
// The chain is N blocks (100; at most CF_MAXB - 1) in the shape the
// resolver reads (cf_chain), each with a finalization (view h, parent
// view h - 1) signed with a test key at threshold 1, as sync_bench does.
// DIR holds the block store (removed at the end).
//
// Part A, per seed: certificates and votes (notarize, nullify, finalize,
// random rounds) mutated (bit flips, byte overwrites, truncation,
// extension, insertion, deletion, a field's bytes from another message);
// a mutant that decodes and BLS-verifies (a vote against its signer's key:
// signer 0 only) must be the original byte for byte, every original must
// verify, and batches of up to 6 originals and mutants must agree with
// the one-by-one checks (cwv_batch_check accepts only when every member
// verifies alone, and accepts when they all do).
//
// Part B, per seed: a node anchored at genesis catches up to block N from
// 2 to 5 in-process peers (np_send is the harness's network: random delays
// up to 400 ms, 5% of messages dropped and 5% duplicated) that answer from
// a block store with no finalization for a random tenth of the heights
// (gap blocks, fetched by digest). Peer 0 is honest; each other peer has
// a random set of faults: Error for everything, a random byte flipped, a
// wrong request ID, the answer for another height, a truncated answer, no
// answer, a stale earlier answer, every answer twice, the block's
// transactions changed with its header (so its digest) kept. The node takes runs
// as vd_sync does (rv_sy_trim, the top finalization checked, one by one
// when it fails without a gap, rv_sy_fail_at with one). Checks: every
// committed block is the chain's at its height (its digest and the hash
// of its header) and has the chain block's bytes (the digest covers only
// the header: a block whose transactions a peer changed must be refused
// on arrival, rv_body_ok, never committed: body), and the node reaches N
// within 300 simulated seconds.
//
// Part C, per seed, when the epoch_dkg fixture is on stdin: the DKG
// messages of a live round (dealings, logs, acks) with mutants, duplicates,
// wrong keys and wrong rounds (cf_part_c below).
//
// Prints "cons_fuzz seeds S certs C cert_acc A votes V vote_acc W batches B
// gap G runs R commits K wrong 0 stalls 0 bad X err E tmo T body 0
// tampered M body_bad Z" (M answers with changed transactions sent, Z
// answers the resolver refused for their body), with the fixture
// " dkg_msgs D dkg_acc T dkg_refused R", and exits 1 on
// any check failure (the seed and part are printed).

const CF_MAXB = 160;
const CF_Q = 4096;
const CF_RQ = 96;
const CF_RESP = 140000;

var cf_rng: u64;
var cf_now: u64;
var cf_n: u64;
var cf_boff: [u64; CF_MAXB];
var cf_blen: [u64; CF_MAXB];
var cf_bdig: u64;
var cf_bbuf: u64;
var cf_cert: u64;
var cf_clen: [u64; CF_MAXB];
var cf_ident: u64;
var cf_fail: u64;
var cf_m: [u8; 200] = "cons_fuzz seeds certs cert_acc votes vote_acc batches gap runs commits wrong stalls bad err tmo body tampered body_bad dkg_msgs dkg_acc dkg_refused sync_cases sync_stalls ";
var cf_m_fail: [u8; 32] = "cons_fuzz: FAIL seed ";
var cf_m_what: [u8; 16] = " check ";
var cf_ns: [u8; 8] = "TEMPO";
var cf_ext: [u8; 32] = "/cons-fuzz.blocks";

fn cf_rnd() -> u64 {
    cf_rng = wadd(cf_rng, 0x9e3779b97f4a7c15);
    let z = cf_rng;
    z = wmul(z ^ (z >> 30), 0xbf58476d1ce4e5b9);
    z = wmul(z ^ (z >> 27), 0x94d049bb133111eb);
    return z ^ (z >> 31);
}

fn cf_below(n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    return cf_rnd() % n;
}

fn cf_eqn(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// A check failed: seed s, check c.
fn cf_bad(s: u64, c: u64) -> u64 {
    cf_fail = cf_fail + 1;
    na_eputs(bufaddr(cf_m_fail), 32);
    na_enum(s);
    na_eputs(bufaddr(cf_m_what), 16);
    na_enum(c);
    na_eput(10);
    na_eflush();
    return 0;
}

// " word v": word k of cf_m and v.
fn cf_kv(k: u64, v: u64) -> u64 {
    let i = 0;
    while k > 0 fuel 200 {
        if cf_m[i] == ' ' {
            k = k - 1;
        }
        i = i + 1;
    }
    put(' ');
    while cf_m[i] != ' ' fuel 200 {
        put(cf_m[i]);
        i = i + 1;
    }
    put(' ');
    put_num(v);
    return 0;
}

// --- the chain ----------------------------------------------------------------------

// An RLP header for a string (list 0) or list (list 1) of n bytes at out;
// its length.
fn cf_rlp(out: u64, list: u64, n: u64) -> u64 {
    let b = 128;
    if list == 1 {
        b = 192;
    }
    if n < 56 {
        store8(out, b + n);
        return 1;
    }
    if n < 256 {
        store8(out, b + 56);
        store8(out + 1, n);
        return 2;
    }
    store8(out, b + 57);
    store8(out + 1, n >> 8);
    store8(out + 2, n & 255);
    return 3;
}

// Blocks 1..n in the shape resolver.tl reads: [[0, 0, 0, [parent, ommers
// hash, "", "", transactions root, "", "", "", number, padding]], txs, []],
// each on its parent, with 0 to 2000 bytes of padding and a body that
// matches its header (rv_body_ok): 0 to 5 transactions (typed: a string
// of a type byte and 19 to 199 bytes; legacy: a list of one string), or
// in one block of 8, 128 to 327 three-byte typed ones (index keys of one,
// two and three bytes). cf_toff[h] is where the transactions list starts
// in block h, cf_tlen[h] its length. Block 0's digest is a fixed value.
const CF_BL = 4608;
var cf_toff: [u64; CF_MAXB];
var cf_tlen: [u64; CF_MAXB];
fn cf_chain(n: u64) -> u64 {
    cf_bdig = arena_alloc(32 * CF_MAXB);
    cf_bbuf = arena_alloc(CF_MAXB * CF_BL);
    let e = arena_alloc(2200);
    let t = arena_alloc(2200);
    let x = arena_alloc(64);
    let i = 0;
    while i < 32 fuel 32 {
        store8(cf_bdig + i, 7 * i + 1);
        i = i + 1;
    }
    let off = 0;
    let h = 1;
    while h <= n && h < CF_MAXB fuel CF_MAXB {
        // the transactions list at t (its payload from t + 3)
        let tp = 3;
        let nt = cf_below(6);
        let tiny = 0;
        if cf_below(8) == 0 {
            nt = 128 + cf_below(200);
            tiny = 1;
        }
        i = 0;
        while i < nt fuel 400 {
            let l = 20 + cf_below(180);
            if tiny == 1 {
                store8(t + tp, 0x82);
                store8(t + tp + 1, 1 + cf_below(4));
                store8(t + tp + 2, cf_below(256));
                tp = tp + 3;
                l = 0;
            } else if cf_below(2) == 0 {
                tp = tp + cf_rlp(t + tp, 0, l);
                store8(t + tp, 1 + cf_below(4));
                tp = tp + 1;
                l = l - 1;
            } else {
                tp = tp + cf_rlp(t + tp, 1, cf_rlp(x, 0, l) + l);
                tp = tp + cf_rlp(t + tp, 0, l);
            }
            let j = 0;
            while j < l fuel 200 {
                store8(t + tp + j, cf_below(256));
                j = j + 1;
            }
            tp = tp + l;
            i = i + 1;
        }
        let th = cf_rlp(x, 1, tp - 3);
        let tl0 = t + 3 - th;
        rv_cpy(tl0, x, th);
        let txl = tp - 3 + th;
        // the inner header's items
        let p = 0;
        store8(e + p, 160);
        rv_cpy(e + p + 1, cf_bdig + 32 * (h - 1), 32);
        store8(e + 33, 160);
        store8(x, 192);
        keccak256(x, 1, e + 34);
        store8(e + 66, 128);
        store8(e + 67, 128);
        store8(e + 68, 160);
        if rv_list_root(tl0, txl, tl0, tl0 + txl, 1, e + 69) != 1 {
            return 0;
        }
        p = 101;
        i = 0;
        while i < 3 fuel 3 {
            store8(e + p, 128);
            p = p + 1;
            i = i + 1;
        }
        if h < 128 {
            store8(e + p, h);
            p = p + 1;
        } else {
            store8(e + p, 129);
            store8(e + p + 1, h);
            p = p + 2;
        }
        let pad = cf_below(2000);
        p = p + cf_rlp(e + p, 0, pad);
        i = 0;
        while i < pad fuel 2000 {
            store8(e + p + i, cf_below(256));
            i = i + 1;
        }
        // one byte below 0x80 is its own encoding: as 0x81 b it is not
        // canonical and rv_body_ok refuses the block (the same draws, so
        // every other chain stays as it was)
        if pad == 1 {
            store8(e + p, load8(e + p) | 128);
        }
        p = p + pad;
        // [0, 0, 0, [inner]] then the block [that, txs, []]
        let b = cf_bbuf + off;
        let hl = cf_rlp(x, 1, p);
        let wl = 3 + hl + p;
        let ol = cf_rlp(x + 8, 1, wl);
        let bl = cf_rlp(x + 16, 1, ol + wl + txl + 1);
        let q = 0;
        rv_cpy(b + q, x + 16, bl);
        q = q + bl;
        let hs = b + q;
        rv_cpy(b + q, x + 8, ol);
        q = q + ol;
        store8(b + q, 128);
        store8(b + q + 1, 128);
        store8(b + q + 2, 128);
        q = q + 3;
        rv_cpy(b + q, x, hl);
        q = q + hl;
        rv_cpy(b + q, e, p);
        q = q + p;
        cf_toff[h] = q;
        cf_tlen[h] = txl;
        rv_cpy(b + q, tl0, txl);
        q = q + txl;
        store8(b + q, 192);
        q = q + 1;
        keccak256(hs, ol + wl, cf_bdig + 32 * h);
        cf_boff[h] = off;
        cf_blen[h] = q;
        if q > CF_BL || rv_binfo(b, q) != 1 || rv_bh != h || mem_eq(rv_bpar, cf_bdig + 32 * (h - 1), 32) != 1 || rv_body_ok(b, q) != 1 {
            return 0;
        }
        off = off + q;
        cf_n = h;
        h = h + 1;
    }
    return 1;
}

// Finalizations of blocks 1..N under the test key; 1 when the first checks.
var cf_sk: u64;
fn cf_sign() -> u64 {
    cw_init();
    cwv_init(bufaddr(cf_ns), 5);
    cf_sk = arena_alloc(32);
    let i = 0;
    while i < 32 fuel 32 {
        store8(cf_sk + i, i + 1);
        i = i + 1;
    }
    cws_set_share(cf_sk);
    cf_ident = arena_alloc(96);
    cws_my_pk(cf_ident);
    cf_cert = arena_alloc(256 * CF_MAXB);
    let v = arena_alloc(512);
    let h = 1;
    while h <= cf_n fuel CF_MAXB {
        let vl = cws_vote(v, VoteKind.Finalize, 0, h, h - 1, cf_bdig + 32 * h, 0);
        if vl == 0 || cw_decode_vote(v, vl) != 1 {
            return 0;
        }
        cf_clen[h] = cw_encode_cert(cf_cert + 256 * h, VoteKind.Finalize, 0, h, h - 1, cf_bdig + 32 * h, cw_vsig, cw_ssig);
        h = h + 1;
    }
    if cw_decode_cert(cf_cert + 256, cf_clen[1]) != 1 {
        return 0;
    }
    return cwv_cert(cf_ident);
}

// --- part A: certificates and votes ---------------------------------------------------

// Mutates the n bytes at b (room for n + 64) once or more, other from a
// second message of on bytes: its new length.
fn cf_mutate(b: u64, n: u64, other: u64, on: u64) -> u64 {
    let k = 1 + cf_below(3);
    while k > 0 fuel 8 {
        k = k - 1;
        let op = cf_below(8);
        if n == 0 {
            op = 4;
        }
        let i = cf_below(n);
        if op == 0 || op == 1 {
            store8(b + i, load8(b + i) ^ (1 << cf_below(8)));
        } else if op == 2 {
            store8(b + i, cf_below(256));
        } else if op == 3 {
            n = i;
        } else if op == 4 {
            if n < 4000 {
                store8(b + n, cf_below(256));
                n = n + 1;
            }
        } else if op == 5 {
            if n < 4000 {
                let j = n;
                while j > i fuel 4096 {
                    store8(b + j, load8(b + j - 1));
                    j = j - 1;
                }
                store8(b + i, cf_below(256));
                n = n + 1;
            }
        } else if op == 6 {
            let j = i;
            while j + 1 < n fuel 4096 {
                store8(b + j, load8(b + j + 1));
                j = j + 1;
            }
            n = n - 1;
        } else {
            // a run of the other message's bytes at the same offset
            let l = 1 + cf_below(48);
            let j = 0;
            while j < l && i + j < n && i + j < on fuel 64 {
                store8(b + i + j, load8(other + i + j));
                j = j + 1;
            }
        }
    }
    return n;
}

var cf_certs: u64;
var cf_cert_acc: u64;
var cf_votes: u64;
var cf_vote_acc: u64;
var cf_batches: u64;
var cf_mb: u64;
var cf_ob: u64;

// A certificate (tag and body): 1 when it decodes as a finalization and
// verifies.
fn cf_cert_ok(c: u64, n: u64) -> u64 {
    return cw_decode_cert(c, n) == 1 && cw_kind == VoteKind.Finalize && cwv_cert(cf_ident) == 1;
}

fn cf_part_a(seed: u64) -> u64 {
    if cf_mb == 0 {
        cf_mb = arena_alloc(4096);
        cf_ob = arena_alloc(1024);
    }
    // certificates
    let c = 0;
    while c < 6 fuel 6 {
        let h = 1 + cf_below(cf_n);
        let h2 = 1 + cf_below(cf_n);
        let o = cf_cert + 256 * h;
        let on = cf_clen[h];
        rv_cpy(cf_mb, o, on);
        let n = cf_mutate(cf_mb, on, cf_cert + 256 * h2, cf_clen[h2]);
        cf_certs = cf_certs + 1;
        if cf_cert_ok(cf_mb, n) == 1 {
            cf_cert_acc = cf_cert_acc + 1;
            if n != on || cf_eqn(cf_mb, o, on) == 0 {
                cf_bad(seed, 1);
            }
        }
        if cf_below(4) == 0 && cf_cert_ok(o, on) == 0 {
            cf_bad(seed, 2);
        }
        c = c + 1;
    }
    // votes (signer 0, our key: a vote naming another signer is checked
    // against that signer's key, which this harness does not have)
    let v = 0;
    while v < 6 fuel 6 {
        let kind = VoteKind(cf_below(3));
        let ep = cf_below(4);
        let view = cf_below(1000);
        if cf_below(8) == 0 {
            view = 18446744073709551615 - cf_below(4);
        }
        let par = 0;
        if view > 0 {
            par = cf_below(view);
        }
        let h = 1 + cf_below(cf_n);
        let on = cws_vote(cf_ob, kind, ep, view, par, cf_bdig + 32 * h, 0);
        let ol = cws_vote(cf_ob + 512, VoteKind(cf_below(3)), cf_below(4), cf_below(1000), 0, cf_bdig + 32 * (1 + cf_below(cf_n)), 0);
        rv_cpy(cf_mb, cf_ob, on);
        let n = cf_mutate(cf_mb, on, cf_ob + 512, ol);
        cf_votes = cf_votes + 1;
        if cw_decode_vote(cf_mb, n) == 1 && cw_signer == 0 && cwv_vote(cf_ident) == 1 {
            cf_vote_acc = cf_vote_acc + 1;
            if n != on || cf_eqn(cf_mb, cf_ob, on) == 0 {
                cf_bad(seed, 3);
            }
        }
        if cf_below(4) == 0 && (cw_decode_vote(cf_ob, on) != 1 || cwv_vote(cf_ident) != 1) {
            cf_bad(seed, 4);
        }
        v = v + 1;
    }
    // a batch of up to 6, originals and mutants, against the one-by-one checks
    let k = 1 + cf_below(6);
    let all = 1;
    let added = 0;
    let lens = arena_alloc(128);
    cwv_batch_reset();
    let i = 0;
    while i < k fuel 6 {
        let h = 1 + cf_below(cf_n);
        let b = cf_mb + 512 * i;
        let n = cf_clen[h];
        rv_cpy(b, cf_cert + 256 * h, n);
        if cf_below(3) == 0 {
            let h2 = 1 + cf_below(cf_n);
            n = cf_mutate(b, n, cf_cert + 256 * h2, cf_clen[h2]);
        }
        store64(lens + 8 * i, n);
        store64(lens + 8 * i + 48, 0);
        if cw_decode_cert(b, n) == 1 && cw_kind == VoteKind.Finalize && cwv_batch_add() == 1 {
            added = added + 1;
            store64(lens + 8 * i + 48, 1);
        } else {
            all = 0;
        }
        i = i + 1;
    }
    let batch = 0;
    if added > 0 && cwv_batch_check(cf_ident) == 1 {
        batch = 1;
    }
    i = 0;
    while i < k fuel 6 {
        if cf_cert_ok(cf_mb + 512 * i, load64(lens + 8 * i)) == 0 {
            all = 0;
            if batch == 1 && load64(lens + 8 * i + 48) == 1 {
                // the batch took a member that fails alone
                cf_bad(seed, 5);
            }
        }
        i = i + 1;
    }
    if all == 1 && batch == 0 {
        cf_bad(seed, 6);
    }
    cf_batches = cf_batches + 1;
    cf_vote_batch(seed);
    return 0;
}

// A vote batch (cwv_vb_*, as sx_validator's vq_check) of up to 3 votes,
// originals and mutants, against the one-by-one checks: it accepts only
// when every member verifies alone, and accepts when they all do.
fn cf_vote_batch(seed: u64) -> u64 {
    let k = 1 + cf_below(3);
    let all = 1;
    let added = 0;
    let lens = arena_alloc(64);
    cwv_vb_reset();
    let i = 0;
    while i < k fuel 3 {
        let b = cf_mb + 512 * i;
        let n = cws_vote(b, VoteKind(cf_below(3)), cf_below(4), cf_below(1000), 0, cf_bdig + 32 * (1 + cf_below(cf_n)), 0);
        if cf_below(3) == 0 {
            let ol = cws_vote(cf_ob, VoteKind(cf_below(3)), cf_below(4), cf_below(1000), 0, cf_bdig + 32 * (1 + cf_below(cf_n)), 0);
            n = cf_mutate(b, n, cf_ob, ol);
        }
        store64(lens + 8 * i, n);
        store64(lens + 8 * i + 32, 0);
        if cw_decode_vote(b, n) == 1 && cw_signer == 0 && cwv_vb_add(cf_ident) == 1 {
            added = added + 1;
            store64(lens + 8 * i + 32, 1);
        } else {
            all = 0;
        }
        i = i + 1;
    }
    let batch = 0;
    if added > 0 && cwv_vb_check() == 1 {
        batch = 1;
    }
    i = 0;
    while i < k fuel 3 {
        let b = cf_mb + 512 * i;
        if cw_decode_vote(b, load64(lens + 8 * i)) != 1 || cw_signer != 0 || cwv_vote(cf_ident) != 1 {
            all = 0;
            if batch == 1 && load64(lens + 8 * i + 32) == 1 {
                cf_bad(seed, 7);
            }
        }
        i = i + 1;
    }
    if all == 1 && batch == 0 {
        cf_bad(seed, 8);
    }
    cf_batches = cf_batches + 1;
    return 0;
}

// --- part B: the catch-up window over faulty peers -----------------------------------

// np_* as net/peers.tl names them, for the resolver: the harness is its
// network.
const NP_MAX = 16;
var np_fd: [u64; NP_MAX];
var np_n: u64;
var np_me: u64;

var cf_qpeer: [u64; CF_Q];
var cf_qdue: [u64; CF_Q];
var cf_qlen: [u64; CF_Q];
var cf_qon: [u64; CF_Q];
var cf_qbuf: u64;
var cf_role: [u64; NP_MAX];
var cf_last: u64;              // per peer: its previous answer (role 64)
var cf_lastn: [u64; NP_MAX];
var cf_resp: u64;
var cf_req: u64;

fn cf_enq(peer: u64, m: u64, n: u64, delay: u64) -> u64 {
    if n > CF_RQ {
        return 0;
    }
    let i = 0;
    while i < CF_Q fuel CF_Q {
        if cf_qon[i] == 0 {
            cf_qon[i] = 1;
            cf_qpeer[i] = peer;
            cf_qdue[i] = cf_now + delay;
            cf_qlen[i] = n;
            rv_cpy(cf_qbuf + CF_RQ * i, m, n);
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

fn np_send(peer: u64, ch: u64, ep: u64, m: u64, n: u64) -> u64 {
    if peer >= np_n || peer == np_me {
        return 0;
    }
    if cf_ex == 1 {
        // part D: every request answered at once, in order
        cf_enq(peer, m, n, 0);
        return 1;
    }
    // the network: 5% lost, 5% twice, up to 400 ms
    if cf_below(20) == 0 {
        return 1;
    }
    cf_enq(peer, m, n, cf_below(400));
    if cf_below(20) == 0 {
        cf_enq(peer, m, n, cf_below(400));
    }
    return 1;
}

// Peer p answers request m (n bytes) as its role says.
fn cf_answer(p: u64, m: u64, n: u64) -> u64 {
    let role = cf_role[p];
    if rv_decode(m, n) != 1 || rv_kind != 0 {
        return 0;
    }
    if (role & 32) != 0 && cf_below(2) == 0 {
        return 0;
    }
    if (role & 8) != 0 && rv_ksub == 1 && cf_below(2) == 0 {
        // the answer for another height
        let h = rv_kh + 1 + cf_below(3);
        rv_kh = h;
    }
    // the height of the block the answer carries
    let bh = 0;
    if rv_ksub == 1 {
        bh = rv_kh;
    } else if rv_ksub == 0 {
        let j = 1;
        while j <= cf_n fuel CF_MAXB {
            if mem_eq(m + rv_kdig, cf_bdig + 32 * j, 32) == 1 {
                bh = j;
                break;
            }
            j = j + 1;
        }
    }
    let k = 0;
    if (role & 1) != 0 && cf_below(2) == 0 {
        k = rv_err(rv_tx, rv_id);
    } else {
        k = rv_answer(m);
    }
    if k == 0 || k > CF_RESP {
        return 0;
    }
    rv_cpy(cf_resp, rv_tx, k);
    if (role & 64) != 0 && cf_lastn[p] != 0 && cf_below(3) == 0 {
        // a stale earlier answer
        let t = cf_lastn[p];
        rv_cpy(cf_resp, cf_last + CF_RESP * p, t);
        cf_lastn[p] = 0;
        k = t;
    } else if (role & 64) != 0 {
        rv_cpy(cf_last + CF_RESP * p, cf_resp, k);
        cf_lastn[p] = k;
    }
    if (role & 256) != 0 && cf_below(2) == 0 && bh >= 1 && bh <= cf_n && load8(cf_resp + 8) == 1 && k >= cf_blen[bh] && cf_tlen[bh] > 1 {
        // the block's transactions changed, its header kept (its digest
        // still matches)
        let b0 = cf_resp + k - cf_blen[bh];
        if cf_eqn(b0, cf_bbuf + cf_boff[bh], cf_blen[bh]) == 1 {
            let i = cf_toff[bh] + cf_below(cf_tlen[bh]);
            store8(b0 + i, load8(b0 + i) ^ (1 + cf_below(255)));
            cf_tamper = cf_tamper + 1;
        }
    }
    if (role & 2) != 0 && cf_below(2) == 0 && k > 9 {
        let i = 9 + cf_below(k - 9);
        store8(cf_resp + i, load8(cf_resp + i) ^ (1 << cf_below(8)));
    }
    if (role & 4) != 0 && cf_below(3) == 0 {
        store8(cf_resp + 7, load8(cf_resp + 7) ^ (1 + cf_below(255)));
    }
    if (role & 16) != 0 && cf_below(3) == 0 && k > 1 {
        k = 1 + cf_below(k - 1);
    }
    if (role & 1024) != 0 && rv_ksub == 1 && bh >= 1 && bh <= cf_n && ((cf_exbad >> bh) & 1) == 1 && ((cf_exused >> bh) & 1) == 0 {
        cf_exused = cf_exused | (1 << bh);
        cf_sigflip(k, bh);
    }
    rv_on_msg(p, cf_resp, k, cf_now);
    if (role & 128) != 0 {
        rv_on_msg(p, cf_resp, k, cf_now);
    }
    return 1;
}

// Every queued request due now, answered.
fn cf_deliver() -> u64 {
    let i = 0;
    while i < CF_Q fuel CF_Q {
        if cf_qon[i] == 1 && cf_qdue[i] <= cf_now {
            cf_qon[i] = 0;
            let m = cf_qbuf + CF_RQ * i;
            // the request may be overwritten by requests sent meanwhile
            rv_cpy(cf_req, m, cf_qlen[i]);
            cf_answer(cf_qpeer[i], cf_req, cf_qlen[i]);
        }
        i = i + 1;
    }
    return 0;
}

var cf_gaps: u64;
var cf_runs: u64;
var cf_commits: u64;
var cf_wrong: u64;
var cf_body: u64;
var cf_tamper: u64;
var cf_stop: u64;
var cf_stalls: u64;
var cf_cb: u64;
var cf_cl: [u64; 32];
var cf_hb: u64;

// The block at base (rv_sy_pick_at(0)) is the chain's: its digest and the
// hash of its header; 1 when it is.
fn cf_right() -> u64 {
    let h = rv_sy_base;
    if h == 0 || h > cf_n {
        return 0;
    }
    if mem_eq(rv_sy_d, cf_bdig + 32 * h, 32) == 0 {
        return 0;
    }
    if rv_block_hash(rv_sy_b, rv_sy_bl, cf_hb) == 0 || mem_eq(cf_hb, cf_bdig + 32 * h, 32) == 0 {
        return 0;
    }
    return 1;
}

// Its bytes are the chain block's: the digest covers only the header, so a
// peer can change the rest (the transactions) and keep it; the resolver
// refuses such an answer when it arrives (rv_body_ok), so none is ever
// committed.
fn cf_body_ok() -> u64 {
    let h = rv_sy_base;
    return rv_sy_bl == cf_blen[h] && cf_eqn(rv_sy_b, cf_bbuf + cf_boff[h], rv_sy_bl) == 1;
}

// One run as vd_sync takes it; the blocks committed.
fn cf_take(seed: u64) -> u64 {
    let k = rv_sy_run(cf_now, 32);
    if k == 0 {
        return 0;
    }
    let run = rv_sy_cut(k);
    if run == 0 {
        return 0;
    }
    k = rv_sy_len(run);
    cf_runs = cf_runs + 1;
    let gap = rv_sy_rgap;
    let good = 1;
    let bad = rv_sy_fin(mem_sub(k, 1));
    let i = 0;
    while i < k fuel 32 {
        rv_sy_pick_at(i);
        let c = cf_cb + 256 * i;
        cf_cl[i] = 0;
        if rv_sy_cl != 0 {
            if rv_sy_cl + 1 > 256 {
                k = i;
                break;
            }
            cf_cl[i] = rv_sy_cl + 1;
            store8(c, VoteKind.Finalize);
            rv_cpy(c + 1, rv_sy_c, rv_sy_cl);
            if cw_decode_cert(c, rv_sy_cl + 1) == 0 || cw_kind != VoteKind.Finalize || mem_eq(cw_payload, rv_sy_d, 32) == 0 {
                if good == 1 {
                    bad = rv_sy_fin(i);
                }
                good = 0;
            }
        }
        i = i + 1;
    }
    if k == 0 {
        let f0 = rv_sy_fin(0);
        if f0 == 0 {
            rt_fatal(70);
            return 0;
        }
        rv_sy_refuse(run, f0, cf_now);
        return 0;
    }
    let ok = 0;
    let top = 0;
    if good == 1 && cf_cl[k - 1] != 0 && cw_decode_cert(cf_cb + 256 * (k - 1), cf_cl[k - 1]) == 1 && cwv_cert(cf_ident) == 1 {
        ok = k;
        top = 1;
    }
    if ok == 0 && gap == 1 {
        if bad == 0 {
            rt_fatal(70);
            return 0;
        }
        rv_sy_refuse(run, bad, cf_now);
        return 0;
    }
    if ok == 0 {
        while ok < k fuel 32 {
            let c = cf_cb + 256 * ok;
            rv_sy_pick_at(ok);
            if cf_cl[ok] == 0 || cw_decode_cert(c, cf_cl[ok]) == 0 || cw_kind != VoteKind.Finalize || mem_eq(cw_payload, rv_sy_d, 32) == 0 || cwv_cert(cf_ident) != 1 {
                break;
            }
            ok = ok + 1;
        }
        if ok == 0 {
            let f0 = rv_sy_fin(0);
            if f0 == 0 {
                rt_fatal(70);
                return 0;
            }
            rv_sy_refuse(run, f0, cf_now);
            return 0;
        }
    }
    let rok = rv_sy_accept(run, ok);
    if rok == 0 {
        return 0;
    }
    i = 0;
    while i < ok fuel 32 {
        rv_sy_pick_at(0);
        if cf_right() == 0 {
            cf_wrong = cf_wrong + 1;
            cf_bad(seed, 7);
            cf_stop = 1;
            return i;
        }
        if cf_body_ok() == 0 {
            cf_body = cf_body + 1;
            cf_bad(seed, 10);
            cf_stop = 1;
            return i;
        }
        cf_commits = cf_commits + 1;
        if top == 1 && i + 1 < ok {
            rv_sy_apply(rok, 1, cf_now);
        } else {
            rv_sy_apply(rok, 0, cf_now);
        }
        i = i + 1;
    }
    return ok;
}

var cf_path: u64;
fn cf_part_b(seed: u64) -> u64 {
    // a fresh store: every block, no finalization at the gap heights
    sys_close(bs_fd);
    syscall6(87, cf_path, 0, 0, 0, 0, 0);
    if bs_open(cf_path, 4096) != 1 {
        cf_bad(seed, 8);
        return 0;
    }
    let gaps = 0;
    let h = 1;
    while h <= cf_n fuel CF_MAXB {
        let c = cf_cert + 256 * h;
        let cl = cf_clen[h] - 1;
        if h < cf_n && cf_below(10) == 0 {
            cl = 0;
            gaps = gaps + 1;
        }
        bs_put(h, cf_bdig + 32 * h, c + 1, cl, cf_bbuf + cf_boff[h], cf_blen[h]);
        h = h + 1;
    }
    // the peers and their faults; the node is the last member
    let np = 2 + cf_below(4);
    let i = 0;
    while i < NP_MAX fuel NP_MAX {
        np_fd[i] = U64_ALL;
        cf_role[i] = 0;
        cf_lastn[i] = 0;
        rv_sy_pin[i] = 0;
        rv_sy_shun[i] = 0;
        rv_sy_lim[i] = 0;
        rv_sy_rate[i] = 0;
        rv_sy_tok[i] = 0;
        rv_sy_tt[i] = 0;
        i = i + 1;
    }
    i = 0;
    while i < np fuel NP_MAX {
        np_fd[i] = 1;
        if i > 0 {
            cf_role[i] = cf_below(512);
        }
        i = i + 1;
    }
    np_n = np + 1;
    np_me = np;
    i = 0;
    while i < CF_Q fuel CF_Q {
        cf_qon[i] = 0;
        i = i + 1;
    }
    let g0 = rv_sy_gap;
    let tip = arena_alloc(32);
    rv_cpy(tip, cf_bdig, 32);
    rv_sy_set(0, 0);
    rv_sy_set(1, tip);
    let t0 = cf_now;
    let done = 0;
    while cf_now < t0 + 300000 fuel 100000000 {
        rv_sy_tick(cf_now);
        cf_deliver();
        cf_take(seed);
        if cf_stop == 1 {
            cf_stop = 0;
            break;
        }
        if rv_sy_base > cf_n {
            done = 1;
            break;
        }
        cf_now = cf_now + 5;
    }
    if done == 0 {
        cf_stalls = cf_stalls + 1;
        cf_bad(seed, 9);
    }
    cf_gaps = cf_gaps + rv_sy_gap - g0;
    rv_dv_pop(rv_dv_count());
    rv_sy_set(0, 0);
    return 0;
}

// --- part D: catch-up, every fault pattern -------------------------------------------
// Bounded exhaustive check of the resolver's catch-up (net/resolver.tl's
// rv_sy_tick, rv_sy_resp, rv_sy_run, rv_sy_trim, rv_sy_fail_at, rv_sy_done,
// the real code) under cf_take, the node's take loop: for a chain of
// CF_DN blocks, every set of gap heights (no finalization: 1 .. CF_DN - 1)
// crossed with every set of heights whose first finalization answer fails
// its check (a flipped byte in its signature; the next answer is honest),
// 2^(CF_DN - 1) * 2^CF_DN cases, two peers, a network that answers at
// once. Each case must commit the chain's blocks up to CF_DN within
// CF_DT simulated ms (the first case that does not ends the part, its
// seed gaps * 128 + bad): failing the base instead of the failing top
// (rv_sy_done(0) above a gap) holds the bad top forever and stalls.
const CF_DN = 6;
const CF_DT = 60000;
const CF_DG = 64;
const CF_DB = 128;
var cf_ex: u64;
var cf_exbad: u64;
var cf_exused: u64;
var cf_dcases: u64;
var cf_dstall: u64;

// The finalization for height bh inside the answer (k bytes in cf_resp):
// its last byte flipped, so it decodes as before but fails its check.
fn cf_sigflip(k: u64, bh: u64) -> u64 {
    let c = cf_cert + 256 * bh + 1;
    let cl = cf_clen[bh] - 1;
    if cl == 0 || k < cl {
        return 0;
    }
    let i = 0;
    while i + cl <= k fuel CF_RESP {
        if cf_eqn(cf_resp + i, c, cl) == 1 {
            store8(cf_resp + i + cl - 1, load8(cf_resp + i + cl - 1) ^ 1);
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

fn cf_dcase(gmask: u64, bmask: u64) -> u64 {
    sys_close(bs_fd);
    syscall6(87, cf_path, 0, 0, 0, 0, 0);
    if bs_open(cf_path, 4096) != 1 {
        cf_bad(0, 11);
        return 0;
    }
    let h = 1;
    while h <= cf_n fuel CF_MAXB {
        let cl = cf_clen[h] - 1;
        if ((gmask >> h) & 1) == 1 {
            cl = 0;
        }
        bs_put(h, cf_bdig + 32 * h, cf_cert + 256 * h + 1, cl, cf_bbuf + cf_boff[h], cf_blen[h]);
        h = h + 1;
    }
    let i = 0;
    while i < NP_MAX fuel NP_MAX {
        np_fd[i] = U64_ALL;
        cf_role[i] = 0;
        cf_lastn[i] = 0;
        rv_sy_pin[i] = 0;
        rv_sy_shun[i] = 0;
        rv_sy_lim[i] = 0;
        rv_sy_rate[i] = 0;
        rv_sy_tok[i] = 0;
        rv_sy_tt[i] = 0;
        i = i + 1;
    }
    np_fd[0] = 1;
    np_fd[1] = 1;
    cf_role[0] = 1024;
    cf_role[1] = 1024;
    np_n = 3;
    np_me = 2;
    i = 0;
    while i < CF_Q fuel CF_Q {
        cf_qon[i] = 0;
        i = i + 1;
    }
    cf_exbad = bmask;
    cf_exused = 0;
    let tip = cf_hb;
    rv_cpy(tip, cf_bdig, 32);
    rv_sy_set(0, 0);
    rv_sy_set(1, tip);
    let t0 = cf_now;
    let done = 0;
    while cf_now < t0 + CF_DT fuel 100000000 {
        rv_sy_tick(cf_now);
        cf_deliver();
        cf_take(gmask * 128 + bmask);
        if cf_stop == 1 {
            cf_stop = 0;
            break;
        }
        if rv_sy_base > cf_n {
            done = 1;
            break;
        }
        cf_now = cf_now + 5;
    }
    cf_dcases = cf_dcases + 1;
    if done == 0 {
        cf_dstall = cf_dstall + 1;
        cf_bad(gmask * 128 + bmask, 12);
    }
    rv_dv_pop(rv_dv_count());
    rv_sy_set(0, 0);
    return done;
}

fn cf_part_d() -> u64 {
    let n0 = cf_n;
    cf_n = CF_DN;
    cf_ex = 1;
    let g = 0;
    while g < CF_DG fuel CF_DG {
        let b = 0;
        while (g & 1) == 0 && b < CF_DB fuel CF_DB {
            if (b & 1) == 0 && cf_dstall == 0 {
                cf_dcase(g, b);
            }
            b = b + 1;
        }
        g = g + 1;
    }
    cf_ex = 0;
    cf_n = n0;
    return 0;
}

// --- part C: DKG messages ------------------------------------------------------------
// With the epoch_dkg fixture on stdin (src-tl/consensus/fixtures/
// epoch_dkg.txt: a live devnet round as the tl player in slot 4 saw it),
// per seed: the round's 5 dealings and 4 dealer logs, each sent once or
// twice, mixed in random order with mutants of them (cf_mutate), a
// dealing sent under another dealer's key or a stranger's, and Ack-tagged
// junk, into consensus/dkg.tl's player (dk_on_msg, dk_on_log). Checks: a
// dealing taken (a new ack) or a log taken is the original from that
// dealer byte for byte; every ack sent for a dealer is the same bytes; the
// boundary's share (dk_finish) is the clean run's. Then the original logs
// and mutants under another round's summary (epochs e - 1, e + 1, e + 2)
// are all refused, and as the dealer of the next round (dk_deal_start with
// that share) acks mutated or from the wrong player, or of the wrong
// length, are all refused: only our own player's ack counts.

const CF_DKM = 16;
var cf_dk: u64;
var cf_dsk: u64;
var cf_dpk: u64;
var cf_do: u64;
var cf_don: u64;
var cf_dnb: u64;
var cf_dnbn: u64;
var cf_kd: u64;
var cf_km: u64;
var cf_kn: [u64; CF_DKM];
@capacity(CF_DKM, drop) var cf_kc: u64;
var cf_xb: u64;
var cf_xn: [u64; CF_DKM];
@capacity(CF_DKM, drop) var cf_xc: u64;
var cf_e0: u64;
var cf_dref: u64;
var cf_dacks: u64;
var cf_dackn: [u64; 64];
var cf_dmb: u64;
var cf_dko: u64;
var cf_evk: [u64; 128];
var cf_evi: [u64; 128];
var cf_dkg_msgs: u64;
var cf_dkg_acc: u64;
var cf_dkg_ref: u64;

fn cf_nib(c: u64) -> u64 {
    if c >= 48 && c <= 57 {
        return c - 48;
    }
    if c >= 97 && c <= 102 {
        return c - 87;
    }
    return 16;
}

fn cf_hex(p: u64, end: u64, dst: u64) -> u64 {
    let n = 0;
    while p + 2 * n + 1 < end && cf_nib(load8(p + 2 * n)) < 16 && cf_nib(load8(p + 2 * n + 1)) < 16 fuel 1048576 {
        store8(dst + n, cf_nib(load8(p + 2 * n)) * 16 + cf_nib(load8(p + 2 * n + 1)));
        n = n + 1;
    }
    return n;
}

fn cf_skip(p: u64, end: u64) -> u64 {
    let q = p;
    while q < end && load8(q) != 32 && load8(q) != 10 fuel 1048576 {
        q = q + 1;
    }
    while q < end && load8(q) == 32 fuel 16 {
        q = q + 1;
    }
    return q;
}

// The round of epoch e over the fixture's outcome (O).
fn cf_dk_round(e: u64) -> u64 {
    ep_outcome(cf_do, cf_don);
    let ocn = ep_o_cn;
    let opn1125 = ep_o_playersn;
    let onn1125 = ep_o_nextn;
    return dk_round(e, ep_o_full, ep_o_out, ep_o_outn, ep_coef(ocn), ocn, ep_o_t, ep_oplayersw(opn1125), opn1125, ep_o_nplayers, ep_onextw(onn1125), onn1125, ep_o_nnext, 1);
}

fn cf_dk_finish() -> u64 {
    ep_outcome(cf_dnb, cf_dnbn);
    let ocn = ep_o_cn;
    let opn1131 = ep_o_playersn;
    return dk_finish(ep_coef(ocn), ocn, ep_o_t, ep_odealersw(ep_o_dealersn), ep_o_dealersn, ep_o_ndealers, ep_oplayersw(opn1131), opn1131, ep_o_nplayers);
}

// Reads the fixture from stdin; 1 when the clean round gives a share.
fn cf_dk_load() -> u64 {
    let cap = 1048576;
    let in = arena_alloc(cap);
    let inn = 0;
    while inn < cap fuel 1048576 {
        let r = syscall6(SYS_READ, 0, in + inn, cap - inn, 0, 0, 0);
        if slt(r, 0) == 1 || r == 0 {
            break;
        }
        inn = inn + r;
    }
    if inn == 0 {
        return 0;
    }
    cf_dsk = arena_alloc(32);
    cf_dpk = arena_alloc(32);
    cf_do = arena_alloc(32768);
    cf_dnb = arena_alloc(32768);
    cf_kd = arena_alloc(32 * CF_DKM);
    cf_km = arena_alloc(1024 * CF_DKM);
    cf_xb = arena_alloc(4096 * CF_DKM);
    cf_dref = arena_alloc(32);
    cf_dacks = arena_alloc(65 * 64);
    cf_dmb = arena_alloc(8192);
    cf_dko = arena_alloc(64);
    let tmp = arena_alloc(32768);
    let end = in + inn;
    let p = in;
    while p < end fuel 4096 {
        let c = load8(p);
        let a = cf_skip(p, end);
        if c == 'S' {
            cf_hex(a, end, cf_dsk);
        } else if c == 'O' {
            cf_don = cf_hex(a, end, cf_do);
        } else if c == 'K' && cf_kc < CF_DKM {
            cf_hex(a, end, cf_kd + 32 * cf_kc);
            cf_kn[cf_kc] = cf_hex(cf_skip(a, end), end, cf_km + 1024 * cf_kc);
            cf_kc = cf_kc + 1;
        } else if c == 'X' {
            let n = cf_hex(cf_skip(a, end), end, tmp);
            if ep_outcome(tmp, n) == 1 {
                ep_cpy(cf_dnb, tmp, n);
                cf_dnbn = n;
            } else if cf_xc < CF_DKM && n <= 4096 {
                ep_cpy(cf_xb + 4096 * cf_xc, tmp, n);
                cf_xn[cf_xc] = n;
                cf_xc = cf_xc + 1;
            }
        }
        while p < end && load8(p) != 10 fuel 1048576 {
            p = p + 1;
        }
        p = p + 1;
    }
    fr_init();
    ed25519_pubkey(cf_dsk, cf_dpk);
    dk_init(cf_dsk, cf_dpk);
    if cf_kc == 0 || cf_xc == 0 || cf_dnbn == 0 || ep_outcome(cf_do, cf_don) != 1 {
        return 0;
    }
    cf_e0 = ep_o_epoch;
    // the clean round
    cf_dk_round(cf_e0);
    let k = 0;
    while k < cf_kc fuel CF_DKM {
        dk_on_msg(cf_kd + 32 * k, cf_km + 1024 * k, cf_kn[k]);
        k = k + 1;
    }
    k = 0;
    while k < cf_xc fuel CF_DKM {
        dk_on_log(cf_xb + 4096 * k, cf_xn[k]);
        k = k + 1;
    }
    if cf_dk_finish() != 1 {
        return 0;
    }
    ep_cpy(cf_dref, dk_share, 32);
    return 1;
}

// A dealing (n bytes at m) from key: taken only as the original of that
// key, the same ack each time.
fn cf_dk_deal(seed: u64, from: u64, m: u64, n: u64) -> u64 {
    cf_dkg_msgs = cf_dkg_msgs + 1;
    let r = dk_on_msg(from, m, n);
    let d = dk_dfind(from);
    if dk_new == 1 {
        cf_dkg_acc = cf_dkg_acc + 1;
        let ok = 0;
        let k = 0;
        while k < cf_kc fuel CF_DKM {
            if ep_eq(cf_kd + 32 * k, from, 32) == 1 && cf_kn[k] == n && cf_eqn(cf_km + 1024 * k, m, n) == 1 {
                ok = 1;
            }
            k = k + 1;
        }
        if ok == 0 {
            cf_bad(seed, 11);
        }
    } else if r == 0 {
        cf_dkg_ref = cf_dkg_ref + 1;
    }
    if r == 65 && d != U64_ALL && d < 64 {
        if cf_dackn[d] == 0 {
            ep_cpy(cf_dacks + 65 * d, dk_reply, 65);
            cf_dackn[d] = 1;
        } else if cf_eqn(cf_dacks + 65 * d, dk_reply, 65) == 0 {
            cf_bad(seed, 12);
        }
    }
    return 0;
}

// A log (n bytes at x): taken only as an original.
fn cf_dk_log(seed: u64, x: u64, n: u64, want: u64) -> u64 {
    cf_dkg_msgs = cf_dkg_msgs + 1;
    if dk_on_log(x, n) == 1 {
        cf_dkg_acc = cf_dkg_acc + 1;
        let ok = 0;
        let k = 0;
        while k < cf_xc fuel CF_DKM {
            if cf_xn[k] == n && cf_eqn(cf_xb + 4096 * k, x, n) == 1 {
                ok = 1;
            }
            k = k + 1;
        }
        if ok == 0 || want == 0 {
            cf_bad(seed, 13);
        }
    } else {
        cf_dkg_ref = cf_dkg_ref + 1;
    }
    return 0;
}

fn cf_part_c(seed: u64) -> u64 {
    if cf_dk == 0 {
        return 0;
    }
    cf_dk_round(cf_e0);
    let i = 0;
    while i < 64 fuel 64 {
        cf_dackn[i] = 0;
        i = i + 1;
    }
    // events: kind 0 dealing k, 1 a mutant of it, 2 it under another
    // dealer's key, 3 under a stranger's key, 4 Ack-tagged junk; 5 log k,
    // 6 a mutant of it
    let ne = 0;
    let k = 0;
    while k < cf_kc fuel CF_DKM {
        let c = 1 + cf_below(2);
        while c > 0 fuel 2 {
            cf_evk[ne] = 0;
            cf_evi[ne] = k;
            ne = ne + 1;
            c = c - 1;
        }
        c = cf_below(4);
        while c > 0 fuel 4 {
            cf_evk[ne] = 1 + cf_below(4);
            cf_evi[ne] = k;
            ne = ne + 1;
            c = c - 1;
        }
        k = k + 1;
    }
    k = 0;
    while k < cf_xc fuel CF_DKM {
        let c = 1 + cf_below(2);
        while c > 0 fuel 2 {
            cf_evk[ne] = 5;
            cf_evi[ne] = k;
            ne = ne + 1;
            c = c - 1;
        }
        c = cf_below(3);
        while c > 0 fuel 3 {
            cf_evk[ne] = 6;
            cf_evi[ne] = k;
            ne = ne + 1;
            c = c - 1;
        }
        k = k + 1;
    }
    // shuffled
    i = ne;
    while i > 1 fuel 128 {
        let j = cf_below(i);
        i = i - 1;
        let tk = cf_evk[i];
        let ti = cf_evi[i];
        cf_evk[i] = cf_evk[j];
        cf_evi[i] = cf_evi[j];
        cf_evk[j] = tk;
        cf_evi[j] = ti;
    }
    i = 0;
    while i < ne fuel 128 {
        let kind = cf_evk[i];
        k = cf_evi[i];
        if kind <= 4 {
            let m = cf_km + 1024 * k;
            let n = cf_kn[k];
            let from = cf_kd + 32 * k;
            rv_cpy(cf_dmb, m, n);
            if kind == 1 {
                let o = cf_below(cf_kc);
                n = cf_mutate(cf_dmb, n, cf_km + 1024 * o, cf_kn[o]);
            } else if kind == 2 {
                from = cf_kd + 32 * ((k + 1 + cf_below(cf_kc - 1)) % cf_kc);
                if cf_kc == 1 {
                    from = cf_kd;
                }
            } else if kind == 3 {
                from = cf_dko;
                let b = 0;
                while b < 32 fuel 32 {
                    store8(cf_dko + b, cf_below(256));
                    b = b + 1;
                }
            } else if kind == 4 {
                store8(cf_dmb, 1);
                n = cf_below(80);
            }
            cf_dk_deal(seed, from, cf_dmb, n);
        } else {
            let x = cf_xb + 4096 * k;
            let n = cf_xn[k];
            rv_cpy(cf_dmb, x, n);
            if kind == 6 {
                let o = cf_below(cf_xc);
                n = cf_mutate(cf_dmb, n, cf_xb + 4096 * o, cf_xn[o]);
            }
            cf_dk_log(seed, cf_dmb, n, 1);
        }
        i = i + 1;
    }
    // the boundary's share
    if cf_dk_finish() != 1 || ep_eq(dk_share, cf_dref, 32) == 0 {
        cf_bad(seed, 14);
    }
    // another round's summary: no log of this one
    let e = cf_e0 + 1 + cf_below(2);
    if cf_below(3) == 0 {
        e = cf_e0 - 1;
    }
    cf_dk_round(e);
    k = 0;
    while k < cf_xc fuel CF_DKM {
        let x = cf_xb + 4096 * k;
        let n = cf_xn[k];
        rv_cpy(cf_dmb, x, n);
        if cf_below(2) == 0 {
            n = cf_mutate(cf_dmb, n, x, cf_xn[k]);
        }
        cf_dk_log(seed, cf_dmb, n, 0);
        k = k + 1;
    }
    // the dealer of the next round: only our own player's ack counts
    ep_outcome(cf_dnb, cf_dnbn);
    let ocn = ep_o_cn;
    let opn1398 = ep_o_playersn;
    let onn1398 = ep_o_nextn;
    dk_round(cf_e0 + 1, ep_o_full, ep_o_out, ep_o_outn, ep_coef(ocn), ocn, ep_o_t, ep_oplayersw(opn1398), opn1398, ep_o_nplayers, ep_onextw(onn1398), onn1398, ep_o_nnext, 1);
    if dk_deal_start(1, cf_dref) != 1 || dk_n_dacks != 1 {
        cf_bad(seed, 15);
        return 0;
    }
    let a = 0;
    while a < 6 fuel 6 {
        let j = cf_below(dk_np);
        store8(cf_dmb, 1);
        rv_cpy(cf_dmb + 1, dk_dack + 64 * dk_me, 64);
        let n = 65;
        let kind = cf_below(3);
        if kind == 0 {
            n = cf_mutate(cf_dmb, 65, cf_dmb, 65);
        } else if kind == 1 {
            j = (dk_me + 1 + cf_below(dk_np - 1)) % dk_np;
        }
        cf_dkg_msgs = cf_dkg_msgs + 1;
        let from = dk_pkey(j);
        let r = dk_on_msg(from, cf_dmb, n);
        if dk_n_dacks != 1 || r != 0 {
            cf_bad(seed, 16);
        }
        cf_dkg_ref = cf_dkg_ref + 1;
        a = a + 1;
    }
    return 0;
}

fn main() -> u64 {
    if argc() < 3 {
        return 2;
    }
    let seeds = na_num(1);
    let dir = sys_argv(2);
    let dl = sys_n;
    let base = 1;
    if argc() > 3 {
        base = na_num(3);
    }
    let n = 100;
    if argc() > 4 {
        n = na_num(4);
    }
    keccak_init();
    rv_init(0);
    cf_rng = base;
    if n < CF_DN || n >= CF_MAXB || cf_chain(n) == 0 {
        return 3;
    }
    if cf_sign() != 1 {
        return 4;
    }
    cf_path = arena_alloc(dl + 32);
    rv_cpy(cf_path, dir, dl);
    rv_cpy(cf_path + dl, bufaddr(cf_ext), 17);
    store8(cf_path + dl + 17, 0);
    syscall6(87, cf_path, 0, 0, 0, 0, 0);
    if bs_open(cf_path, 4096) != 1 {
        return 5;
    }
    cf_qbuf = arena_alloc(CF_RQ * CF_Q);
    cf_resp = arena_alloc(CF_RESP);
    cf_req = arena_alloc(CF_RQ);
    cf_last = arena_alloc(CF_RESP * NP_MAX);
    cf_cb = arena_alloc(256 * 32);
    cf_hb = arena_alloc(32);
    cf_now = 1000;
    cf_dk = cf_dk_load();
    let s = 0;
    while s < seeds fuel 1000000 {
        cf_rng = base + s;
        cf_part_a(base + s);
        cf_part_b(base + s);
        cf_part_c(base + s);
        s = s + 1;
    }
    cf_part_d();
    syscall6(87, cf_path, 0, 0, 0, 0, 0);
    put('c'); put('o'); put('n'); put('s'); put('_'); put('f'); put('u'); put('z'); put('z');
    cf_kv(1, seeds);
    cf_kv(2, cf_certs);
    cf_kv(3, cf_cert_acc);
    cf_kv(4, cf_votes);
    cf_kv(5, cf_vote_acc);
    cf_kv(6, cf_batches);
    cf_kv(7, cf_gaps);
    cf_kv(8, cf_runs);
    cf_kv(9, cf_commits);
    cf_kv(10, cf_wrong);
    cf_kv(11, cf_stalls);
    cf_kv(12, rv_sy_bad);
    cf_kv(13, rv_sy_err);
    cf_kv(14, rv_sy_tmo);
    cf_kv(15, cf_body);
    cf_kv(16, cf_tamper);
    cf_kv(17, rv_body_bad);
    if cf_dk == 1 {
        cf_kv(18, cf_dkg_msgs);
        cf_kv(19, cf_dkg_acc);
        cf_kv(20, cf_dkg_ref);
    }
    cf_kv(21, cf_dcases);
    cf_kv(22, cf_dstall);
    put(10);
    flush();
    if cf_fail != 0 {
        return 1;
    }
    return 0;
}
@legacy;
