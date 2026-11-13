// Signing hashes of Tempo's transaction types (tempoxyz/tempo
// crates/primitives/src/transaction: envelope.rs, tempo_transaction.rs
// encode_for_signing and fee_payer_signature_hash) over decoded tx pool slots,
// and the sender recovery hook. Needs codec.tl, tempo.tl, sig.tl, keccak.tl.

const FEE_PAYER_MAGIC = 0x78;

var sh_recid: u64;    // y parity of the sender signature (secp256k1 types)
var sh_chain: u64;    // legacy: EIP-155 chain id (0 = pre-EIP-155)
var sh_r: u64;        // arena: r, s left-padded to 32 bytes
var sh_s: u64;
var sh_buf: u64;      // arena scratch (64 bytes)
var sh_h2: u64;       // arena: effective keychain hash

fn sh_init() -> u64 {
    if sh_r == 0 {
        sh_r = arena_alloc(32);
        sh_s = arena_alloc(32);
        sh_buf = arena_alloc(128);
        sh_h2 = arena_alloc(32);
    }
    return 0;
}

// Left-pads integer span slot f into dst (32 bytes).
fn pad32(f: u64, dst: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(dst + i, 0);
        i = i + 1;
    }
    mem_copy(dst + 32 - pl[f], po[f], pl[f]);
    return 0;
}

fn enc_range(s: u64, from: u64, to: u64) -> u64 {
    let k = from;
    while k < to fuel 64 {
        enc_field(fld(s, k));
        k = k + 1;
    }
    return 0;
}

// Fields before the signature in each typed tx's list.
fn unsigned_n(ty: u64) -> u64 {
    if ty == TX_2930 {
        return 8;
    }
    if ty == TX_1559 {
        return 9;
    }
    if ty == TX_7702 {
        return 10;
    }
    return 6;
}

// Tempo fields: [0, 10) as encoded, then fee_token (0x80 when skipped), the
// fee payer slot (fp_mode 0: 0x00 placeholder if present else 0x80;
// 1: the 20-byte sender at a), the authorization list and key_authorization.
fn enc_tempo_fields(s: u64, skip_fee_token: u64, fp_mode: u64, a: u64) -> u64 {
    let b = enc_list_begin();
    enc_range(s, 0, T_FEE_TOKEN);
    if skip_fee_token == 1 {
        enc_byte(0x80);
    } else {
        enc_field(fld(s, T_FEE_TOKEN));
    }
    if fp_mode == 1 {
        enc_str(a, 20);
    } else if pp[fld(s, T_FEE_PAYER)] == 1 {
        enc_byte(0);
    } else {
        enc_byte(0x80);
    }
    enc_field(fld(s, T_AUTHS));
    enc_field(fld(s, T_KEYAUTH));
    return enc_list_end(b);
}

// The hash the sender signs for tx slot t into out (32 bytes). Returns 0, or
// 2 for a legacy v the reference rejects. Sets sh_recid, sh_chain, sh_r, sh_s
// (secp256k1 types; for 0x76 r/s come from sig_parse).
fn tx_sighash(t: u64, out: u64) -> u64 {
    sh_init();
    let ty = po[t];
    let s = pv[t];
    enc_init();
    sh_chain = 0;
    if ty == TX_LEGACY {
        let v = pv[fld(s, 6)];
        let b = enc_list_begin();
        enc_range(s, 0, 6);
        if v >= 35 {
            sh_chain = (v - 35) / 2;
            sh_recid = (v - 35) % 2;
            enc_u64(sh_chain);
            enc_byte(0x80);
            enc_byte(0x80);
        } else if v == 27 || v == 28 {
            sh_recid = v - 27;
        } else {
            return 2;
        }
        enc_list_end(b);
        pad32(fld(s, 7), sh_r);
        pad32(fld(s, 8), sh_s);
    } else if ty == TX_TEMPO {
        enc_byte(TX_TEMPO);
        enc_tempo_fields(s, pp[fld(s, T_FEE_PAYER)], 0, 0);
    } else {
        let n = unsigned_n(ty);
        enc_byte(ty);
        let b = enc_list_begin();
        enc_range(s, 0, n);
        enc_list_end(b);
        sh_recid = pv[fld(s, n)];
        pad32(fld(s, n + 1), sh_r);
        pad32(fld(s, n + 2), sh_s);
    }
    keccak256(wb, wp, out);
    return 0;
}

// fee_payer_signature_hash(sender): 0x78 || rlp(fields with fee_token and the
// sender in the fee payer slot). Returns 1 when the tx has no fee payer
// signature. Sets sh_recid, sh_r, sh_s to the fee payer signature.
fn tx_fee_payer_hash(t: u64, sender: u64, out: u64) -> u64 {
    sh_init();
    let s = pv[t];
    if po[t] != TX_TEMPO || pp[fld(s, T_FEE_PAYER)] == 0 {
        return 1;
    }
    enc_init();
    enc_byte(FEE_PAYER_MAGIC);
    enc_tempo_fields(s, 0, 1, sender);
    keccak256(wb, wp, out);
    let fp = fld(s, T_FEE_PAYER);
    sh_recid = pv[fld(fp, 0)];
    pad32(fld(fp, 1), sh_r);
    pad32(fld(fp, 2), sh_s);
    return 0;
}

// Recovery hooks (secp256k1_recover, sha256, config_verify, p256_verify,
// webauthn_verify; 0 ok, 1 unavailable, 2 invalid) come from the crypto
// lane's src-tl/crypto/hooks.tl, or from node/crypto_stub.tl and
// node/crypto_stub_p256.tl while a primitive is missing.

// derive_p256_address: keccak256(x || y)[12..].
fn p256_address(x32: u64, y32: u64, out20: u64) -> u64 {
    sh_init();
    mem_copy(sh_buf, x32, 32);
    mem_copy(sh_buf + 32, y32, 32);
    keccak256(sh_buf, 64, sh_buf + 64);
    mem_copy(out20, sh_buf + 76, 20);
    return 0;
}

// Account that approved hash with the primitive or configurable approval in
// sg_* (PrimitiveSignature::recover_signer / AccountSignature::recover_account).
fn approval_recover(hash: u64, out20: u64) -> u64 {
    if sg_prim == SG_SECP {
        return secp256k1_recover(hash, sg_par, sg_r, sg_s, out20);
    }
    if sg_prim == SG_P256 {
        let h = hash;
        if sg_pre != 0 {
            let e = sha256(hash, 32, sh_h2);
            if e != 0 {
                return e;
            }
            h = sh_h2;
        }
        let e2 = p256_verify(h, sg_r, sg_s, sg_x, sg_y);
        p256_address(sg_x, sg_y, out20);
        return e2;
    }
    if sg_prim == SG_WEBAUTHN {
        let e3 = webauthn_verify(sg_wa, sg_wa_len, hash, sg_r, sg_s, sg_x, sg_y);
        p256_address(sg_x, sg_y, out20);
        return e3;
    }
    mem_copy(out20, po[fld(sg_ca, 0)], 20);
    return config_verify(sg_ca, hash);
}

var sh_hash: u64;

// Sender of tx slot t into out20. For a keychain signature the sender is its
// user_address (written even while verification is unavailable); the access
// key signs the hash itself (V1) or keccak256(0x04 || hash || user) (V2).
fn recover_sender(t: u64, out20: u64) -> u64 {
    sh_init();
    if sh_hash == 0 {
        sh_hash = arena_alloc(32);
    }
    let e = tx_sighash(t, sh_hash);
    if e != 0 {
        return e;
    }
    if po[t] == TX_LEGACY && pl[fld(pv[t], 7)] == 0 && pl[fld(pv[t], 8)] == 0 && sh_recid == 0 {
        // envelope.rs: TEMPO_SYSTEM_TX_SIGNATURE (r = s = 0, even parity)
        // recovers to TEMPO_SYSTEM_TX_SENDER, the zero address.
        let i = 0;
        while i < 20 fuel 20 {
            store8(out20 + i, 0);
            i = i + 1;
        }
        return 0;
    }
    if po[t] != TX_TEMPO {
        return secp256k1_recover(sh_hash, sh_recid, sh_r, sh_s, out20);
    }
    let f = fld(pv[t], T_SIG);
    e = sig_parse(po[f], pl[f], SIGM_TEMPO);
    if e != 0 {
        return 2;
    }
    if sg_user == 0 {
        return approval_recover(sh_hash, out20);
    }
    let h = sh_hash;
    if sg_type == SG_KEYCHAIN2 {
        store8(sh_buf, SG_KEYCHAIN2);
        mem_copy(sh_buf + 1, sh_hash, 32);
        mem_copy(sh_buf + 33, sg_user, 20);
        keccak256(sh_buf, 53, sh_h2);
        h = sh_h2;
    }
    let user = sg_user;
    e = approval_recover(h, sh_buf + 64);   // the access key id
    mem_copy(out20, user, 20);
    return e;
}
