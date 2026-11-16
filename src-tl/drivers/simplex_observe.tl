// Simplex observer (passive): reads a capture of Tempo's consensus
// channels and prints every finalized payload digest, in view order.
//
// Input (stdin), one message per line, as a commonware p2p peer receives
// them (channel 0 = votes, VOTES_CHANNEL_IDENT; channel 1 = certificates,
// CERTIFICATES_CHANNEL_IDENT, in tempo crates/consensus/src/config.rs):
//   I <identity hex>          network identity (G2, 96 bytes) for certificates
//   P <i> <share pk hex>      participant i's share public key, for votes
//   E <epoch>                 the epoch to follow (default 0); resets the voter
//   0 <vote hex>              a Vote (Notarize / Nullify / Finalize)
//   1 <certificate hex>       a Certificate (Notarization / Nullification /
//                             Finalization)
// The fixture format of drivers/simplex_codec.tl (M = 0, K = 1) is accepted
// too. Messages that fail to decode, carry another epoch, or (with
// verification linked in, drivers/simplex_cwv_on.tl) fail BLS verification
// are counted and dropped; the rest drive a passive voter (observer index
// n = 4), whose finalized digests are printed as "fin <view> <digest>".
// Votes without a P line for their signer are skipped when verifying.
//
// Live mode needs src-tl/net/ (commonware-stream + p2p authenticated), not
// written yet; until then a capture comes from a Rust peer (see
// docs/ARCHITECTURE.md, Consensus).

var ob_buf: u64;
var ob_len: u64;
var ob_pos: u64;
var ob_tmp: u64;
var ob_ident: u64;
var ob_pks: u64;
var ob_haspk: [u64; 16];
var ob_hasid: u64;
var ob_epoch: u64;
var ob_n_in: u64;
var ob_n_dec: u64;
var ob_n_bad: u64;
var ob_n_ver: u64;
var ob_n_unver: u64;
var ob_n_epoch: u64;
var ob_n_fin: u64;
var ob_gen: u64;

fn ob_hexv(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    return 16;
}

fn ob_sp() -> u64 {
    while ob_pos < ob_len && load8(ob_buf + ob_pos) == 32 fuel 1048576 {
        ob_pos = ob_pos + 1;
    }
    return 0;
}

fn ob_num() -> u64 {
    ob_sp();
    let v = 0;
    while ob_pos < ob_len && ob_hexv(load8(ob_buf + ob_pos)) < 10 fuel 24 {
        v = v * 10 + load8(ob_buf + ob_pos) - '0';
        ob_pos = ob_pos + 1;
    }
    return v;
}

fn ob_hex(dst: u64) -> u64 {
    ob_sp();
    let n = 0;
    while ob_pos + 1 < ob_len && ob_hexv(load8(ob_buf + ob_pos)) < 16 fuel 1048576 {
        let lo = ob_hexv(load8(ob_buf + ob_pos + 1));
        if lo > 15 {
            return n;
        }
        store8(dst + n, ob_hexv(load8(ob_buf + ob_pos)) * 16 + lo);
        n = n + 1;
        ob_pos = ob_pos + 2;
    }
    return n;
}

fn ob_eol() -> u64 {
    while ob_pos < ob_len && load8(ob_buf + ob_pos) != 10 fuel 1048576 {
        ob_pos = ob_pos + 1;
    }
    if ob_pos < ob_len {
        ob_pos = ob_pos + 1;
    }
    return 0;
}

fn ob_puthex(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 64 {
        let b = load8(a + i);
        let h = b >> 4;
        let l = b & 15;
        if h < 10 { put('0' + h); } else { put('a' + h - 10); }
        if l < 10 { put('0' + l); } else { put('a' + l - 10); }
        i = i + 1;
    }
    return 0;
}

fn ob_reset() -> u64 {
    sxv_init(0, 4, 4, 1, ob_epoch, 0, 1000000, ob_gen);
    return 0;
}

fn ob_msg(cert: u64) -> u64 {
    let n = ob_hex(ob_tmp);
    ob_n_in = ob_n_in + 1;
    let ok = 0;
    if cert == 1 {
        ok = cw_decode_cert(ob_tmp, n);
    } else {
        ok = cw_decode_vote(ob_tmp, n);
    }
    if ok != 1 {
        ob_n_bad = ob_n_bad + 1;
        return 0;
    }
    ob_n_dec = ob_n_dec + 1;
    if cw_epoch != ob_epoch {
        ob_n_epoch = ob_n_epoch + 1;
        return 0;
    }
    if cwt_verify_on() == 1 {
        if cert == 1 {
            if ob_hasid == 0 {
                ob_n_unver = ob_n_unver + 1;
                return 0;
            }
            if cwt_verify_cert(ob_ident) != 1 {
                ob_n_bad = ob_n_bad + 1;
                return 0;
            }
        } else {
            if cw_signer >= 16 || ob_haspk[cw_signer] == 0 {
                ob_n_unver = ob_n_unver + 1;
                return 0;
            }
            if cwt_verify_vote(ob_pks + 96 * cw_signer) != 1 {
                ob_n_bad = ob_n_bad + 1;
                return 0;
            }
        }
        ob_n_ver = ob_n_ver + 1;
    }
    sx_select(0);
    if cert == 1 {
        sx_on_cert(ob_n_in, cw_kind, cw_epoch, cw_view, cw_parent, cw_payload, ob_tmp, n);
    } else {
        sx_on_vote(ob_n_in, cw_kind, cw_signer, cw_epoch, cw_view, cw_parent, cw_payload);
    }
    return 0;
}

fn node_block(digest: u64, bytes: u64, len: u64) -> u64 {
    return 0;
}

fn node_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 {
    return 0;
}

fn node_verify(parent: u64, digest: u64) -> u64 {
    return 1;
}

fn node_certify(digest: u64) -> u64 {
    return 1;
}

fn node_finalized(digest: u64, epoch: u64, view: u64, cert: u64, certlen: u64) -> u64 {
    ob_n_fin = ob_n_fin + 1;
    put('f'); put('i'); put('n'); put(' ');
    put_num(view); put(' ');
    ob_puthex(digest, 32);
    put(10);
    return 0;
}

fn journal_persist(addr: u64, len: u64) -> u64 {
    return 0;
}

fn ob_kv(c1: u64, c2: u64, v: u64) -> u64 {
    put(' '); put(c1); put(c2); put('='); put_num(v);
    return 0;
}

fn main() -> u64 {
    ob_tmp = arena_alloc(65536);
    ob_ident = arena_alloc(128);
    ob_pks = arena_alloc(96 * 16);
    ob_gen = arena_alloc(32);
    read_all();
    ob_buf = arena_alloc(len + 8);
    let i = 0;
    while i < len fuel 1048576 {
        store8(ob_buf + i, src[i]);
        i = i + 1;
    }
    ob_len = len;
    cwt_verify_init();
    ob_reset();
    while ob_pos < ob_len fuel 1048576 {
        let op = load8(ob_buf + ob_pos);
        ob_pos = ob_pos + 1;
        if op == 'I' {
            ob_hex(ob_ident);
            ob_hasid = 1;
        } else if op == 'P' {
            let k = ob_num();
            if k < 16 {
                ob_hex(ob_pks + 96 * k);
                ob_haspk[k] = 1;
            }
        } else if op == 'E' {
            ob_epoch = ob_num();
            ob_reset();
        } else if op == '0' || op == 'M' {
            ob_msg(0);
        } else if op == '1' || op == 'K' {
            ob_msg(1);
        }
        ob_eol();
    }
    put('m'); put('s'); put('g'); put('s'); put('='); put_num(ob_n_in);
    ob_kv('d', 'e', ob_n_dec);
    ob_kv('v', 'f', ob_n_ver);
    ob_kv('u', 'v', ob_n_unver);
    ob_kv('b', 'd', ob_n_bad);
    ob_kv('e', 'p', ob_n_epoch);
    ob_kv('f', 'n', ob_n_fin);
    put(10);
    flush();
    return 0;
}
@legacy;
