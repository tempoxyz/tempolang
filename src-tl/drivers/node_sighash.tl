// Sighash driver (built from rt.tl node/hex.tl node/keccak.tl node/rlp.tl
// node/codec.tl node/tempo.tl node/sig.tl node/sighash.tl
// node/vectors.tl drivers/node_sighash.tl). Reads the replay vectors on stdin (B / T / R
// lines, see node_replay.tl), optionally with "F <sender address>" after a T
// line, and prints per transaction:
//
//   sighash <tx hash> <type> <signing hash> <sig type> <v> <r> <s>
//   feepay <tx hash> <fee payer hash> <v> <r> <s>     (0x76 with a fee payer
//                                                      and a known sender)
//
// sig type: 0 secp256k1, 1 P256, 2 WebAuthn, 3/4 keychain V1/V2 (followed by
// ':' and the inner type), 5 configurable account. v is the y parity. For
// each 0x76 signature it re-encodes the typed fields and compares bytes.

var frm: u64;
var has_from: [u64; MAX_TX];

var n_blocks: u64;
var n_bad_blocks: u64;
var n_txs: u64;
var n_sig_reenc: u64;
var n_sig_reenc_bad: u64;
var n_keyauth: u64;
var n_auths: u64;
var n_feepay: u64;
var cnt_ty: [u64; 256];
var cnt_sig: [u64; 8];
var snd_ok: [u64; 256];
var snd_bad: [u64; 256];
var snd_unav: [u64; 256];
var snd: u64;
var snd2: u64;
var n_ka_ok: u64;
var n_ka_bad: u64;
var n_ka_unav: u64;
var n_a7702: u64;
var n_auth_ok: u64;
var n_auth_bad: u64;

// One authorization's authority: prints 'auth|tauth <tx hash> <index>
// <authority>' (or the error code) and counts it.
fn put_auth(w: u64, k: u64, i: u64, e: u64) -> u64 {
    put_slbl(w);
    put_h(txh + k * 32, 32);
    put(' ');
    put_num(i);
    if e == 0 {
        n_auth_ok = n_auth_ok + 1;
        put_h(snd2, 20);
    } else {
        n_auth_bad = n_auth_bad + 1;
        put(' ');
        put('e');
        put_num(e);
    }
    put('\n');
    return 0;
}

// Authorizations of tx t (k-th in its block): EIP-7702 authority recovery,
// Tempo authorization authorities, and the key authorization's signer, which
// must be the tx's account (the root key authorizes the access key).
fn do_auths(t: u64, k: u64) -> u64 {
    let s = pv[t];
    if TxType(po[t]) == TxType.Eip7702 {
        let l = fld(s, 9);
        let i = 0;
        while i < pl[l] fuel 65536 {
            n_a7702 = n_a7702 + 1;
            put_auth(15, k, i, auth7702_authority(pv[l] + i, snd2));
            i = i + 1;
        }
    }
    if TxType(po[t]) != TxType.Tempo {
        return 0;
    }
    let l2 = fld(s, T_AUTHS);
    let j = 0;
    while j < pl[l2] fuel 65536 {
        put_auth(16, k, j, tauth_authority(pv[l2] + j, snd2));
        j = j + 1;
    }
    let ka = fld(s, T_KEYAUTH);
    if pp[ka] == 1 && has_from[k] == 1 {
        let e = keyauth_signer(ka, snd2);
        if e == 1 {
            n_ka_unav = n_ka_unav + 1;
        } else if e == 0 && mem_eq(snd2, frm + k * 20, 20) == 1 {
            n_ka_ok = n_ka_ok + 1;
        } else {
            n_ka_bad = n_ka_bad + 1;
            put_slbl(13);
            put(' ');
            put_slbl(7);
            put_h(txh + k * 32, 32);
            put(' ');
            put_num(e);
            put('\n');
        }
    }
    return 0;
}

var slbl: [u8; 256] = "sighash feepay blocks bad txs sig_reenc_ok sig_reenc_bad keyauth auths feepayers type sig fail sender_bad senders auth tauth keyauth_ok keyauth_bad keyauth_unavail auths7702 authority_ok authority_bad ";

fn put_slbl(k: u64) -> u64 {
    let i = 0;
    while k > 0 fuel 256 {
        if slbl[i] == ' ' {
            k = k - 1;
        }
        i = i + 1;
    }
    while slbl[i] != ' ' fuel 256 {
        put(slbl[i]);
        i = i + 1;
    }
    return 0;
}

fn put_h(a: u64, n: u64) -> u64 {
    put(' ');
    put('0');
    put('x');
    return put_hex(a, n);
}

fn kv(w: u64, v: u64) -> u64 {
    put(' ');
    put_slbl(w);
    put('=');
    put_num(v);
    return 0;
}

@grant(decode) fn do_tx(t: u64, k: u64) -> u64 {
    let ty = TxType(po[t]);
    let s = pv[t];
    cnt_ty[ty] = cnt_ty[ty] + 1;
    n_txs = n_txs + 1;
    let e = tx_sighash(t, tmp);
    if e != 0 {
        put_slbl(12);
        put(' ');
        put_num(e);
        put('\n');
        return 0;
    }
    let st = 0;
    let par = sh_recid;
    let r = sh_r;
    let ss = sh_s;
    if ty == TxType.Tempo {
        let f = fld(s, T_SIG);
        e = sig_parse(DEC_DEP, po[f], pl[f], SIGM_TEMPO);
        if e != 0 {
            put_slbl(12);
            put(' ');
            put_num(e);
            put('\n');
            return 0;
        }
        st = sg_type;
        cnt_sig[st] = cnt_sig[st] + 1;
        par = 0;
        if sg_prim == SG_SECP {
            par = sg_par;
        }
        r = sg_r;
        ss = sg_s;
        let save = wp;
        enc_init();
        sig_encode(po[f], pl[f]);
        if wp == pl[f] && mem_eq(wb, po[f], wp) == 1 {
            n_sig_reenc = n_sig_reenc + 1;
        } else {
            n_sig_reenc_bad = n_sig_reenc_bad + 1;
        }
        if pp[fld(s, T_KEYAUTH)] == 1 {
            n_keyauth = n_keyauth + 1;
        }
        n_auths = n_auths + pl[fld(s, T_AUTHS)];
    }
    put_slbl(0);
    put_h(txh + k * 32, 32);
    put(' ');
    put_num(ty);
    put_h(tmp, 32);
    put(' ');
    put_num(st);
    if st == SG_KEYCHAIN || st == SG_KEYCHAIN2 {
        put(':');
        put_num(sg_prim);
    }
    put(' ');
    put_num(par);
    if st == SG_CONFIG {
        put(' ');
        put('-');
        put(' ');
        put('-');
    } else {
        put_h(r, 32);
        put_h(ss, 32);
    }
    put('\n');
    if ty == TxType.Tempo && pp[fld(s, T_FEE_PAYER)] == 1 {
        n_feepay = n_feepay + 1;
        if has_from[k] == 1 {
            tx_fee_payer_hash(t, frm + k * 20, tmp);
            put_slbl(1);
            put_h(txh + k * 32, 32);
            put_h(tmp, 32);
            put(' ');
            put_num(sh_recid);
            put_h(sh_r, 32);
            put_h(sh_s, 32);
            put('\n');
        }
    }
    // Sender recovery against the RPC's from (F lines).
    if has_from[k] == 1 {
        let rs = recover_sender(t, snd);
        if rs == 1 {
            snd_unav[ty] = snd_unav[ty] + 1;
        } else if rs == 0 && mem_eq(snd, frm + k * 20, 20) == 1 {
            snd_ok[ty] = snd_ok[ty] + 1;
        } else {
            snd_bad[ty] = snd_bad[ty] + 1;
            put_slbl(13);
            put_h(txh + k * 32, 32);
            put(' ');
            put_num(ty);
            put(' ');
            put_num(rs);
            put('\n');
        }
    }
    do_auths(t, k);
    return 0;
}

fn do_block(num: u64, ntx: u64, rawlen: u64) -> u64 {
    n_blocks = n_blocks + 1;
    pn = 1;
    codec_err = 0;
    cap_full = 0;
    let e = dec_field(DEC_DEP, K_STRUCT, S_BLOCK, 0, raw, rawlen);
    if e != 0 || rd_end != raw + rawlen {
        n_bad_blocks = n_bad_blocks + 1;
        put_slbl(12);
        put(' ');
        put_num(num);
        put(' ');
        put_num(codec_err);
        put(' ');
        put_num(codec_err_at - raw);
        put('\n');
        return 0;
    }
    let txs = fld(0, 1);
    let k = 0;
    while k < pl[txs] && k < ntx fuel MAX_TX {
        do_tx(pv[txs] + k, k);
        flush();
        k = k + 1;
    }
    return 0;
}

fn main() -> u64 {
    hash_use_jit();                  // crypto/hash_jit.tl: generated keccak and sha256
    tempo_schemas();
    raw = arena_alloc(IN_CAP / 2);
    tmp = arena_alloc(64);
    bh = arena_alloc(64);
    txh = arena_alloc(MAX_TX * 32);
    frm = arena_alloc(MAX_TX * 20);
    snd = arena_alloc(32);
    snd2 = arena_alloc(32);
    read_in();
    let num = 0;
    let ntx = 0;
    let nt = 0;
    while 1 fuel 100000000 {
        let tag = get_tag();
        if tag == 0 {
            break;
        }
        if tag == 'C' || tag == 'G' {
            skip_line();
        } else if tag == 'B' {
            num = get_dec();
            get_hex(bh, 64);
            ntx = get_dec();
            nt = 0;
        } else if tag == 'T' {
            if nt >= MAX_TX {
                exit(6);
            }
            get_hex(txh + nt * 32, 32);
            has_from[nt] = 0;
            nt = nt + 1;
        } else if tag == 'F' {
            if nt > 0 {
                get_hex(frm + (nt - 1) * 20, 20);
                has_from[nt - 1] = 1;
            }
        } else if tag == 'A' || tag == 'S' || tag == 'W' || tag == 'H' || tag == 'X' || tag == 'Y' || tag == 'Z' {
            skip_line();
        } else if tag == 'R' {
            let n = get_hex(raw, IN_CAP / 2);
            do_block(num, ntx, n);
            flush();
        } else {
            exit(4);
        }
    }
    put_slbl(2);
    put('=');
    put_num(n_blocks);
    kv(3, n_bad_blocks);
    kv(4, n_txs);
    kv(5, n_sig_reenc);
    kv(6, n_sig_reenc_bad);
    kv(7, n_keyauth);
    kv(8, n_auths);
    kv(9, n_feepay);
    kv(20, n_a7702);
    kv(21, n_auth_ok);
    kv(22, n_auth_bad);
    kv(17, n_ka_ok);
    kv(18, n_ka_bad);
    kv(19, n_ka_unav);
    put('\n');
    let t = 0;
    while t < 256 fuel 256 {
        if cnt_ty[t] != 0 {
            put_slbl(10);
            put(' ');
            put_num(t);
            put(' ');
            put_num(cnt_ty[t]);
            put('\n');
        }
        t = t + 1;
    }
    t = 0;
    while t < 256 fuel 256 {
        if snd_ok[t] + snd_bad[t] + snd_unav[t] != 0 {
            put_slbl(14);
            put(' ');
            put_num(t);
            put(' ');
            put_num(snd_ok[t]);
            put(' ');
            put_num(snd_bad[t]);
            put(' ');
            put_num(snd_unav[t]);
            put('\n');
        }
        t = t + 1;
    }
    t = 0;
    while t < 8 fuel 8 {
        if cnt_sig[t] != 0 {
            put_slbl(11);
            put(' ');
            put_num(t);
            put(' ');
            put_num(cnt_sig[t]);
            put('\n');
        }
        t = t + 1;
    }
    flush();
    return 0;
}
@legacy;
