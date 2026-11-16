// Wire decoder fuzz for the consensus network's messages: commonware
// simplex votes and certificates (consensus/codec.tl), the p2p lookup
// message and mux prefix (net/p2p.tl), fed on to a Simplex voter
// (consensus/simplex.tl) exactly as sx_validator does before any signature
// check. Build: rt.tl crypto/sha256.tl consensus/simplex.tl
// consensus/codec.tl net/p2p.tl drivers/wire_fuzz.tl.
//
// Each case starts from a valid encoding with random fields (views, epochs,
// parents and signers at the edges of their types included) and mutates it:
// bit flips, byte overwrites, truncation, extension, insertions and
// deletions, a whole random buffer one time in eight. Checks: nothing traps
// or hangs (the process survives every case); a buffer a decoder accepts
// re-encodes to the same bytes (the codecs are canonical, as commonware's,
// so a non-canonical form must be rejected); every unmutated encoding is
// accepted. argv: cases (100000), seed. Prints the counts; exits 1 on a
// check failure (the case number is printed).

const WF_CAP = 1024;

var wf_rng: u64;
var wf_buf: u64;
var wf_enc: u64;
var wf_tmp: u64;
var wf_sig: u64;
var wf_gen: u64;
var wf_bad: u64;
var wf_acc: [u64; 4];
var wf_rej: [u64; 4];
var wf_ab: [u8; 24];

fn node_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 { return 0; }
fn node_verify(parent: u64, digest: u64) -> u64 { return 1; }
fn node_certify(digest: u64) -> u64 { return 1; }
fn node_block(digest: u64, bytes: u64, len: u64) -> u64 { return 0; }
fn node_finalized(digest: u64, epoch: u64, view: u64, cert: u64, certlen: u64) -> u64 { return 0; }
fn journal_persist(addr: u64, len: u64) -> u64 { return 0; }

fn wf_rnd() -> u64 {
    wf_rng = wadd(wf_rng, 0x9e3779b97f4a7c15);
    let z = wf_rng;
    z = wmul(z ^ (z >> 30), 0xbf58476d1ce4e5b9);
    z = wmul(z ^ (z >> 27), 0x94d049bb133111eb);
    return z ^ (z >> 31);
}

fn wf_below(n: u64) -> u64 {
    return wf_rnd() % n;
}

// A field value: small, near a power of two, or near the top of bits bits.
fn wf_val(bits: u64) -> u64 {
    let r = wf_below(8);
    let top = 18446744073709551615;
    if bits < 64 {
        top = (1 << bits) - 1;
    }
    if r < 3 {
        return wf_below(300);
    }
    if r == 3 {
        return top - wf_below(70);
    }
    if r == 4 {
        let sh = wf_below(bits);
        return (1 << sh) - 1 + wf_below(3);
    }
    return wf_rnd() & top;
}

fn wf_fill(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4096 {
        store8(a + i, wf_below(256));
        i = i + 1;
    }
    return 0;
}

fn wf_mutate(n: u64) -> u64 {
    let len = n;
    let k = 1 + wf_below(4);
    let i = 0;
    while i < k fuel 8 {
        let op = wf_below(6);
        if op == 0 && len > 0 {
            let p = wf_below(len);
            store8(wf_buf + p, load8(wf_buf + p) ^ (1 << wf_below(8)));
        } else if op == 1 && len > 0 {
            store8(wf_buf + wf_below(len), wf_below(256));
        } else if op == 2 && len > 0 {
            len = wf_below(len);
        } else if op == 3 && len + 8 < WF_CAP {
            let e = 1 + wf_below(8);
            wf_fill(wf_buf + len, e);
            len = len + e;
        } else if op == 4 && len + 1 < WF_CAP {
            let p = wf_below(len + 1);
            let j = len;
            while j > p fuel WF_CAP {
                store8(wf_buf + j, load8(wf_buf + j - 1));
                j = j - 1;
            }
            store8(wf_buf + p, wf_below(256));
            len = len + 1;
        } else if op == 5 && len > 0 {
            let p = wf_below(len);
            let j = p;
            while j + 1 < len fuel WF_CAP {
                store8(wf_buf + j, load8(wf_buf + j + 1));
                j = j + 1;
            }
            len = len - 1;
        }
        i = i + 1;
    }
    return len;
}

fn wf_same(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel WF_CAP {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn wf_fail(c: u64, what: u64) -> u64 {
    wf_bad = wf_bad + 1;
    put('F');
    put(' ');
    put_num(c);
    put(' ');
    put_num(what);
    put(10);
    flush();
    return 0;
}

// The voter takes whatever decoded (sx_validator hands votes to it before
// their BLS check).
fn wf_voter(cert: u64, n: u64) -> u64 {
    sx_select(0);
    if cert == 0 {
        sx_on_vote(1, cw_kind, cw_signer, cw_epoch, cw_view, cw_parent, cw_payload);
    } else {
        sx_on_cert(1, cw_kind, cw_epoch, cw_view, cw_parent, cw_payload, wf_buf, n);
    }
    return 0;
}

// One consensus message case (cert 0 vote, 1 certificate).
fn wf_consensus(c: u64, cert: u64) -> u64 {
    let kind = VoteKind(wf_below(3));
    let epoch = wf_val(64);
    let view = wf_val(64);
    let parent = wf_val(64);
    let signer = wf_val(32);
    wf_fill(wf_tmp, 32);
    wf_fill(wf_sig, 96);
    let n = 0;
    if cert == 0 {
        n = cw_encode_vote(wf_enc, kind, epoch, view, parent, wf_tmp, signer, wf_sig, wf_sig + 48);
    } else {
        n = cw_encode_cert(wf_enc, kind, epoch, view, parent, wf_tmp, wf_sig, wf_sig + 48);
    }
    sx_copy(wf_buf, wf_enc, n);
    let len = n;
    let mut = 1;
    if wf_below(8) == 0 {
        mut = 0;
    } else if wf_below(8) == 0 {
        len = wf_below(200);
        wf_fill(wf_buf, len);
    } else {
        len = wf_mutate(n);
    }
    let ok = 0;
    if cert == 0 {
        ok = cw_decode_vote(wf_buf, len);
    } else {
        ok = cw_decode_cert(wf_buf, len);
    }
    if ok == 0 {
        wf_rej[cert] = wf_rej[cert] + 1;
        if mut == 0 {
            wf_fail(c, 1);
        }
        return 0;
    }
    wf_acc[cert] = wf_acc[cert] + 1;
    let m = 0;
    if cert == 0 {
        m = cw_encode_vote(wf_tmp + 64, cw_kind, cw_epoch, cw_view, cw_parent, cw_payload, cw_signer, cw_vsig, cw_ssig);
    } else {
        m = cw_encode_cert(wf_tmp + 64, cw_kind, cw_epoch, cw_view, cw_parent, cw_payload, cw_vsig, cw_ssig);
    }
    if m != len || wf_same(wf_tmp + 64, wf_buf, len) == 0 {
        wf_fail(c, 2);
    }
    wf_voter(cert, len);
    return 0;
}

// One p2p case: Data(channel, payload) or Ping, then the mux prefix.
fn wf_p2p(c: u64) -> u64 {
    let n = 0;
    let ch = wf_val(64);
    let pl = wf_below(64);
    if wf_below(6) == 0 {
        n = pp_ping(wf_enc);
    } else {
        // payload: varint(epoch) || bytes
        let k = pp_put_varint(wf_tmp, wf_val(64));
        wf_fill(wf_tmp + k, pl);
        n = pp_data_s(wf_enc, WF_CAP, ch, wf_tmp, k + pl);
    }
    sx_copy(wf_buf, wf_enc, n);
    let len = n;
    let mut = 1;
    if wf_below(8) == 0 {
        mut = 0;
    } else {
        len = wf_mutate(n);
    }
    if pp_decode(wf_buf, len, WF_CAP) == 0 {
        wf_rej[2] = wf_rej[2] + 1;
        if mut == 0 {
            wf_fail(c, 3);
        }
        return 0;
    }
    wf_acc[2] = wf_acc[2] + 1;
    let m = 0;
    if pp_kind == 1 {
        m = pp_ping(wf_tmp + 512);
    } else {
        m = pp_data_s(wf_tmp + 512, WF_CAP + 512, pp_ch, wf_buf + pp_off, pp_len);
    }
    if m != len || wf_same(wf_tmp + 512, wf_buf, len) == 0 {
        wf_fail(c, 4);
    }
    if pp_kind == 0 {
        let off = pp_off;
        let pn = pp_len;
        if pp_mux(wf_buf + off, pn) == 1 {
            wf_acc[3] = wf_acc[3] + 1;
            let k = pp_put_varint(wf_tmp + 512, pp_sub);
            if k != pp_off || wf_same(wf_tmp + 512, wf_buf + off, k) == 0 {
                wf_fail(c, 5);
            }
            // The rest goes to the consensus decoders.
            if cw_decode_vote(wf_buf + off + k, pn - k) == 1 {
                wf_voter(0, pn - k);
            }
        } else {
            wf_rej[3] = wf_rej[3] + 1;
        }
    }
    return 0;
}

fn wf_arg(i: u64, dflt: u64) -> u64 {
    if argc() <= i {
        return dflt;
    }
    let n = argv(i, wf_ab, 0, 24);
    let v = 0;
    let k = 0;
    while k < n fuel 24 {
        v = v * 10 + wf_ab[k] - '0';
        k = k + 1;
    }
    return v;
}

fn wf_count(tag: u64, i: u64) -> u64 {
    put(' ');
    put(tag);
    put('=');
    put_num(wf_acc[i]);
    put('/');
    put_num(wf_acc[i] + wf_rej[i]);
    return 0;
}

// A length field (kind byte, LEB128 n, then four bytes) read the way the
// length-prefixed decoders read one: cw_uint, then cw_take(n). Returns
// cw_take's result; cw_err and cw_finish say whether it was rejected.
fn wf_len_case(n: u64) -> u64 {
    store8(wf_tmp, 0);
    let p = cw_put_uint_s(wf_tmp, WF_CAP, 1, n);
    let k = 0;
    while k < 4 fuel 4 {
        store8(wf_tmp + p + k, 7);
        k = k + 1;
    }
    cw_begin(wf_tmp, p + 4);
    let m = cw_uint_s(wf_tmp, p + 4, 64);
    if m != n || cw_err != 0 {
        return 2;
    }
    return cw_take(m);
}

// Fixed cases before the random ones: a length that makes cw_pos + n wrap
// past 2^64 (to below cw_pos, and to inside the buffer) and one a byte past
// the buffer's end are rejected; the exact length is accepted; a valid vote
// still decodes afterwards.
fn wf_lenfields() -> u64 {
    let wrap1 = 18446744073709551615;
    let wrap2 = 18446744073709551608;
    if wf_len_case(wrap1) != 0 || cw_err == 0 || cw_finish() != 0 {
        wf_fail(0, 101);
    }
    if wf_len_case(wrap2) != 0 || cw_err == 0 || cw_finish() != 0 {
        wf_fail(0, 102);
    }
    if wf_len_case(5) != 0 || cw_err == 0 || cw_finish() != 0 {
        wf_fail(0, 103);
    }
    if wf_len_case(4) != 1 || cw_err != 0 || cw_finish() != 1 {
        wf_fail(0, 104);
    }
    let n = cw_encode_vote(wf_enc, VoteKind.Notarize, 1, 2, 1, wf_gen, 1, wf_sig, wf_sig);
    if cw_decode_vote(wf_enc, n) != 1 || cw_view != 2 || cw_signer != 1 {
        wf_fail(0, 105);
    }
    return 0;
}

fn main() -> u64 {
    let cases = wf_arg(1, 100000);
    wf_rng = wf_arg(2, 1592590336);
    wf_buf = arena_alloc(WF_CAP + 64);
    wf_enc = arena_alloc(WF_CAP);
    wf_tmp = arena_alloc(WF_CAP + 1024);
    wf_sig = arena_alloc(128);
    wf_gen = arena_alloc(64);
    sxv_init(0, 4, 0, 0, 0, 0, 100, wf_gen);
    wf_lenfields();
    let c = 0;
    while c < cases fuel 4294967296 {
        let w = wf_below(3);
        if w == 2 {
            wf_p2p(c);
        } else {
            wf_consensus(c, w);
        }
        if c % 4096 == 0 {
            // A fresh voter now and then (its window moves with the views).
            sxv_init(0, 4, 0, 0, wf_below(3), 0, 100, wf_gen);
        }
        c = c + 1;
    }
    put('w'); put('i'); put('r'); put('e'); put(' '); put_num(cases);
    wf_count('v', 0);
    wf_count('c', 1);
    wf_count('p', 2);
    wf_count('m', 3);
    put(' '); put('b'); put('a'); put('d'); put('='); put_num(wf_bad);
    put(10);
    flush();
    if wf_bad != 0 {
        return 1;
    }
    return 0;
}
@legacy;
